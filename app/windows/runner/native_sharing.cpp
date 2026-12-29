#include "native_sharing.h"
#include <flutter/standard_method_codec.h>
#include <flutter/method_result_functions.h>
#include <shellapi.h>
#include <mmsystem.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <wincodec.h>
#include <wrl/client.h>
#include <vector>
#include <string>
#include <stdexcept>
#include <atomic>
#include "utils.h"
#include "expression_frames.h"
using Microsoft::WRL::ComPtr;
static constexpr UINT kImageReady = WM_APP + 0x4c;
static constexpr UINT kTray = WM_APP + 0x4d;
struct NativeSharing::ImageJob {
  std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result;
  std::vector<uint8_t> bytes;
  flutter::EncodableMap output;
  bool video = false;
  std::string error;
  std::atomic<bool> done{false};
};
namespace {
bool AlertSound(const wchar_t* name, bool loop) {
  std::vector<wchar_t> path(32768);
  const auto size = GetModuleFileNameW(nullptr, path.data(), static_cast<DWORD>(path.size()));
  if (!size || size >= path.size()) return false;
  const auto executable = std::wstring(path.data(), size);
  const auto separator = executable.find_last_of(L"\\/");
  if (separator == std::wstring::npos) return false;
  const auto file = executable.substr(0, separator) + L"\\data\\flutter_assets\\assets\\audio\\" + name;
  return PlaySoundW(file.c_str(), nullptr,
      SND_FILENAME | SND_ASYNC | SND_NODEFAULT | (loop ? SND_LOOP : 0)) != FALSE;
}
constexpr wchar_t kStartupKey[]=L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
std::wstring StartupCommand() {
  std::vector<wchar_t> buffer(32768);
  const DWORD size=GetModuleFileNameW(nullptr,buffer.data(),static_cast<DWORD>(buffer.size()));
  if(size==0||size>=buffer.size())return {};
  return L"\""+std::wstring(buffer.data(),size)+L"\" --background";
}
bool StartupEnabled() {
  std::vector<wchar_t> value(32768);DWORD bytes=static_cast<DWORD>(value.size()*sizeof(wchar_t));
  if(RegGetValueW(HKEY_CURRENT_USER,kStartupKey,L"LoopChat",RRF_RT_REG_SZ,nullptr,value.data(),&bytes)!=ERROR_SUCCESS)return false;
  const auto expected=StartupCommand();
  return !expected.empty() && expected==value.data();
}
bool ConfigureStartup(bool enabled) {
  HKEY key=nullptr;
  if(RegCreateKeyExW(HKEY_CURRENT_USER,kStartupKey,0,nullptr,0,KEY_SET_VALUE,nullptr,&key,nullptr)!=ERROR_SUCCESS)return false;
  LSTATUS result;
  if(enabled){
    const auto command=StartupCommand();
    if(command.empty()){RegCloseKey(key);return false;}
    result=RegSetValueExW(key,L"LoopChat",0,REG_SZ,reinterpret_cast<const BYTE*>(command.c_str()),static_cast<DWORD>((command.size()+1)*sizeof(wchar_t)));
  }else result=RegDeleteValueW(key,L"LoopChat");
  RegCloseKey(key);
  return result==ERROR_SUCCESS || (!enabled && result==ERROR_FILE_NOT_FOUND);
}
bool EnsureDesktopShortcut(bool existing_only = false) {
  PWSTR desktop=nullptr;
  if(FAILED(SHGetKnownFolderPath(FOLDERID_Desktop,KF_FLAG_DEFAULT,nullptr,&desktop)))return false;
  const std::wstring link=std::wstring(desktop)+L"\\LoopChat.lnk";
  CoTaskMemFree(desktop);
  const bool exists=GetFileAttributesW(link.c_str())!=INVALID_FILE_ATTRIBUTES;
  if(existing_only && !exists)return true;
  std::vector<wchar_t> buffer(32768);
  const DWORD size=GetModuleFileNameW(nullptr,buffer.data(),static_cast<DWORD>(buffer.size()));
  if(size==0||size>=buffer.size())return false;
  const std::wstring executable(buffer.data(),size);
  const auto separator=executable.find_last_of(L"\\/");
  if(separator==std::wstring::npos)return false;
  ComPtr<IShellLinkW> shortcut;
  ComPtr<IPersistFile> saved;
  if(FAILED(CoCreateInstance(CLSID_ShellLink,nullptr,CLSCTX_INPROC_SERVER,IID_PPV_ARGS(&shortcut))) ||
     FAILED(shortcut.As(&saved)))return false;
  if(exists) {
    if(FAILED(saved->Load(link.c_str(),STGM_READ)))return false;
    std::vector<wchar_t> previous(32768);
    if(FAILED(shortcut->GetPath(previous.data(),static_cast<int>(previous.size()),nullptr,SLGP_RAWPATH)))return false;
    const std::wstring target(previous.data());
    if(_wcsicmp(target.c_str(),executable.c_str())==0)return true;
    const auto leaf=target.find_last_of(L"\\/");
    // Leave unrelated, deliberately customized shortcuts alone.
    if(leaf==std::wstring::npos || _wcsicmp(target.substr(leaf+1).c_str(),L"loopchat.exe")!=0)return true;
  }
  if(FAILED(shortcut->SetPath(executable.c_str())) ||
     FAILED(shortcut->SetWorkingDirectory(executable.substr(0,separator).c_str())) ||
     FAILED(shortcut->SetIconLocation(executable.c_str(),0)) ||
     FAILED(shortcut->SetDescription(L"Open LoopChat")))return false;
  return SUCCEEDED(saved->Save(link.c_str(),FALSE));
}
std::string Utf8(const std::wstring& input) {
  const int n=WideCharToMultiByte(CP_UTF8,0,input.data(),static_cast<int>(input.size()),nullptr,0,nullptr,nullptr);
  std::string value(n,'\0');
  WideCharToMultiByte(CP_UTF8,0,input.data(),static_cast<int>(input.size()),value.data(),n,nullptr,nullptr);
  return value;
}
flutter::EncodableList Files(HDROP drop) {
  flutter::EncodableList output;
  const UINT count=DragQueryFileW(drop,0xffffffff,nullptr,0);
  if(count>32) throw std::runtime_error("Paste at most 32 files at once.");
  for(UINT i=0;i<count;i++) {
    const UINT size=DragQueryFileW(drop,i,nullptr,0);
    if(size==0 || size>32767) continue;
    std::vector<wchar_t> path(size+1);
    DragQueryFileW(drop,i,path.data(),size+1);
    output.emplace_back(Utf8(path.data()));
  }
  return output;
}
void Check(HRESULT status) {if(FAILED(status)) throw std::runtime_error("Could not read the clipboard image.");}
std::vector<uint8_t> BitmapPng(HBITMAP bitmap) {
  BITMAP info{};
  if(!GetObjectW(bitmap,sizeof(info),&info) || info.bmWidth<1 || info.bmHeight<1 ||
    static_cast<uint64_t>(info.bmWidth)*info.bmHeight>16000000) throw std::runtime_error("Clipboard image exceeds the safe decoded size.");
  ComPtr<IWICImagingFactory> factory;
  Check(CoCreateInstance(CLSID_WICImagingFactory,nullptr,CLSCTX_INPROC_SERVER,IID_PPV_ARGS(&factory)));
  ComPtr<IWICBitmap> source;
  Check(factory->CreateBitmapFromHBITMAP(bitmap,nullptr,WICBitmapIgnoreAlpha,&source));
  ComPtr<IStream> stream;
  Check(CreateStreamOnHGlobal(nullptr,TRUE,&stream));
  ComPtr<IWICBitmapEncoder> encoder;
  Check(factory->CreateEncoder(GUID_ContainerFormatPng,nullptr,&encoder));
  Check(encoder->Initialize(stream.Get(),WICBitmapEncoderNoCache));
  ComPtr<IWICBitmapFrameEncode> frame;
  ComPtr<IPropertyBag2> properties;
  Check(encoder->CreateNewFrame(&frame,&properties));
  Check(frame->Initialize(properties.Get()));
  Check(frame->SetSize(info.bmWidth,info.bmHeight));
  WICPixelFormatGUID format=GUID_WICPixelFormat24bppBGR;
  Check(frame->SetPixelFormat(&format));
  Check(frame->WriteSource(source.Get(),nullptr));
  Check(frame->Commit()); Check(encoder->Commit());
  STATSTG stat{}; Check(stream->Stat(&stat,STATFLAG_NONAME));
  if(stat.cbSize.QuadPart>64*1024*1024) throw std::runtime_error("Clipboard image is too large to prepare safely.");
  HGLOBAL global=nullptr; Check(GetHGlobalFromStream(stream.Get(),&global));
  const auto memory=static_cast<const uint8_t*>(GlobalLock(global));
  if(!memory) throw std::runtime_error("Clipboard image is unavailable.");
  std::vector<uint8_t> bytes(memory,memory+static_cast<size_t>(stat.cbSize.QuadPart));
  GlobalUnlock(global); return bytes;
}
}

class NativeSharing::DropTarget : public IDropTarget {
 public:
  explicit DropTarget(flutter::MethodChannel<flutter::EncodableValue>* channel):channel_(channel){}
  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid,void** out) override {
    if(iid==IID_IUnknown || iid==IID_IDropTarget) {*out=static_cast<IDropTarget*>(this);AddRef();return S_OK;} *out=nullptr;return E_NOINTERFACE;
  }
  ULONG STDMETHODCALLTYPE AddRef() override {return InterlockedIncrement(&refs_);}
  ULONG STDMETHODCALLTYPE Release() override {const ULONG left=InterlockedDecrement(&refs_);if(!left)delete this;return left;}
  HRESULT STDMETHODCALLTYPE DragEnter(IDataObject* data,DWORD,POINTL,DWORD* effect) override {
    FORMATETC format{CF_HDROP,nullptr,DVASPECT_CONTENT,-1,TYMED_HGLOBAL};
    supported_=SUCCEEDED(data->QueryGetData(&format));
    *effect=supported_?DROPEFFECT_COPY:DROPEFFECT_NONE;
    channel_->InvokeMethod("dragActive",std::make_unique<flutter::EncodableValue>(supported_));return S_OK;
  }
  HRESULT STDMETHODCALLTYPE DragOver(DWORD,POINTL,DWORD* effect) override {*effect=supported_?DROPEFFECT_COPY:DROPEFFECT_NONE;return S_OK;}
  HRESULT STDMETHODCALLTYPE DragLeave() override {channel_->InvokeMethod("dragActive",std::make_unique<flutter::EncodableValue>(false));return S_OK;}
  HRESULT STDMETHODCALLTYPE Drop(IDataObject* data,DWORD,POINTL,DWORD* effect) override {
    DragLeave(); *effect=DROPEFFECT_NONE;
    FORMATETC format{CF_HDROP,nullptr,DVASPECT_CONTENT,-1,TYMED_HGLOBAL}; STGMEDIUM medium{};
    if(SUCCEEDED(data->GetData(&format,&medium))) {
      try {auto files=Files(static_cast<HDROP>(medium.hGlobal));channel_->InvokeMethod("droppedFiles",std::make_unique<flutter::EncodableValue>(files));*effect=DROPEFFECT_COPY;}catch(...){ }
      ReleaseStgMedium(&medium);
    }
    return S_OK;
  }
 private:
  LONG refs_=1; bool supported_=false;
  flutter::MethodChannel<flutter::EncodableValue>* channel_;
};

NativeSharing::NativeSharing(HWND owner,HWND view,flutter::BinaryMessenger* messenger):owner_(owner),view_(view) {
  call_popup_=std::make_unique<IncomingCallPopup>(owner);
  background_channel_=std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(messenger,"dev.loopchat/background",&flutter::StandardMethodCodec::GetInstance());
  background_channel_->SetMethodCallHandler([this](const auto& call,auto result){
    if(call.method_name()=="messageSound") {
      if (!ringing_ && !AlertSound(L"mention.wav", false)) {
        result->Error("audio", "Could not play the LoopChat notification sound");return;
      }
      result->Success();return;
    }
    if(call.method_name()=="ringCall") {
      const auto* args=std::get_if<flutter::EncodableMap>(call.arguments());
      const auto found=args?args->find(flutter::EncodableValue("sound")):flutter::EncodableMap::const_iterator{};
      const auto* sound=args && found!=args->end()?std::get_if<bool>(&found->second):nullptr;
      const auto getText=[&](const char* key) -> std::string {
        if (!args) return {};
        const auto it=args->find(flutter::EncodableValue(key));
        if(it==args->end())return {};
        const auto* value=std::get_if<std::string>(&it->second);
        return value?*value:std::string{};
      };
      const auto account=getText("account"),chat=getText("chat"),callId=getText("call"),name=getText("caller");
      const auto durationIt=args?args->find(flutter::EncodableValue("durationMs")):flutter::EncodableMap::const_iterator{};
      const auto* duration=args && durationIt!=args->end()?std::get_if<int32_t>(&durationIt->second):nullptr;
      const auto popupIt=args?args->find(flutter::EncodableValue("popup")):flutter::EncodableMap::const_iterator{};
      const auto* popup=args && popupIt!=args->end()?std::get_if<bool>(&popupIt->second):nullptr;
      if(!callId.empty() && !(account.size()==64 && (chat.size()==64||chat.size()==24) && callId.size()==24 &&
          duration && *duration>0 && *duration<=60000 && name.size()<=512)) {
        result->Error("callPopup", "Invalid incoming call hint");return;
      }
      ClearIncomingCall();
      if(!callId.empty()) {
        const int size=MultiByteToWideChar(CP_UTF8,MB_ERR_INVALID_CHARS,name.data(),static_cast<int>(name.size()),nullptr,0);
        std::wstring title(size>0?size:0,L'\0');
        if(size>0)MultiByteToWideChar(CP_UTF8,MB_ERR_INVALID_CHARS,name.data(),static_cast<int>(name.size()),title.data(),size);
        if(title.empty())title=L"LoopChat caller";
        incoming_call_=IncomingCall{account,chat,callId,title,GetTickCount64()+static_cast<ULONGLONG>(*duration)};
        if(!PresentIncomingCall(popup && *popup)) {
          ClearIncomingCall();
          result->Error("callPopup", "Windows could not show the incoming call popup");return;
        }
      }
      PlaySoundW(nullptr,nullptr,0);ringing_=false;
      if(sound && *sound) {
        ringing_=AlertSound(L"ring.wav",true);
        if(!ringing_ && callId.empty()){result->Error("audio","Could not play the LoopChat ringtone");return;}
      }
      result->Success();return;
    }
    if(call.method_name()=="cancelCall") {
      ClearIncomingCall();result->Success();return;
    }
    if(call.method_name()=="startup") {result->Success(flutter::EncodableValue(StartupEnabled()));return;}
    if(call.method_name()=="setStartup") {
      const auto* enabled=std::get_if<bool>(call.arguments());
      if(!enabled){result->Error("startup","Invalid startup preference");return;}
      if(!ConfigureStartup(*enabled)){result->Error("startup","Windows could not save the startup preference");return;}
      result->Success();return;
    }
    if(call.method_name()=="inspect"){
      flutter::EncodableMap state;
      state[flutter::EncodableValue("enabled")]=flutter::EncodableValue(background_);
      state[flutter::EncodableValue("tray")]=flutter::EncodableValue(tray_);
      state[flutter::EncodableValue("visible")]=flutter::EncodableValue(IsWindowVisible(owner_)!=FALSE);
      state[flutter::EncodableValue("foreground")]=flutter::EncodableValue(IsWindowVisible(owner_) && !IsIconic(owner_) && GetForegroundWindow()==owner_);
      state[flutter::EncodableValue("callPopup")]=flutter::EncodableValue(call_popup_ && call_popup_->visible());
      result->Success(flutter::EncodableValue(state));return;
    }
    if(call.method_name()!="configure"){result->NotImplemented();return;}
    const auto* args=std::get_if<flutter::EncodableMap>(call.arguments());
    if(!args){result->Error("background","Missing background preferences");return;}
    const auto found=args->find(flutter::EncodableValue("enabled"));
    const auto* enabled=found==args->end()?nullptr:std::get_if<bool>(&found->second);
    if(!enabled){result->Error("background","Invalid background preferences");return;}
    configured_=true; background_=*enabled;
    if(!background_){RemoveTray();if(startup_tray_){startup_tray_=false;ShowWindow(owner_,SW_SHOWNORMAL);}}
    result->Success();
  });
  channel_=std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(messenger,"dev.loopchat/sharing",&flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler([this](const auto& call,auto result){
    if(call.method_name()=="ensureDesktopShortcut" || call.method_name()=="repairDesktopShortcut") {
      if(EnsureDesktopShortcut(call.method_name()=="repairDesktopShortcut"))result->Success(flutter::EncodableValue(true));
      else result->Error("shortcut","Could not create the desktop shortcut");
      return;
    }
    if(call.method_name()=="availableStorage") {
      ULARGE_INTEGER available{};
      if(GetDiskFreeSpaceExW(nullptr,&available,nullptr,nullptr)) result->Success(flutter::EncodableValue(static_cast<int64_t>(available.QuadPart)));
      else result->Error("storage","Could not check available storage");
      return;
    }
    if(call.method_name()=="videoFrames") {
      if(!image_jobs_.empty()){result->Error("expression","Media is already processing");return;}
      for(auto& worker:workers_)if(worker.joinable())worker.join();workers_.clear();
      const auto* args=std::get_if<flutter::EncodableMap>(call.arguments());
      if(!args){result->Error("expression","Missing video parameters");return;}
      try {
        const auto path=winrt::to_hstring(std::get<std::string>(args->at(flutter::EncodableValue("path"))));
        const int start=std::get<int32_t>(args->at(flutter::EncodableValue("startMs")));
        const int end=std::get<int32_t>(args->at(flutter::EncodableValue("endMs")));
        const int count=std::get<int32_t>(args->at(flutter::EncodableValue("count")));
        const int size=std::get<int32_t>(args->at(flutter::EncodableValue("size")));
        auto job=std::make_shared<ImageJob>();job->result=std::move(result);job->video=true;
        const auto id=next_job_++;image_jobs_[id]=job;const HWND target=owner_;
        workers_.emplace_back([job,id,target,path,start,end,count,size](){
          const HRESULT apartment=CoInitializeEx(nullptr,COINIT_MULTITHREADED);
          try {job->output=ExpressionFrames(std::wstring(path.c_str(),path.size()),start,end,count,size);}
          catch(...) {job->error="Could not extract this video within the preview budget";}
          if(SUCCEEDED(apartment))CoUninitialize();
          job->done.store(true,std::memory_order_release);PostMessageW(target,kImageReady,id,0);
        });
      }catch(...){result->Error("expression","Invalid video parameters");}
      return;
    }
    if(call.method_name()=="openLink") {
      const auto* arguments=std::get_if<flutter::EncodableMap>(call.arguments());
      const auto it=arguments?arguments->find(flutter::EncodableValue("url")):flutter::EncodableMap::const_iterator{};
      const auto* url=arguments && it!=arguments->end()?std::get_if<std::string>(&it->second):nullptr;
      if(!url || url->size()>4096 || !(url->rfind("https://",0)==0 || url->rfind("http://",0)==0)) {result->Error("link","Unsupported link");return;}
      const int n=MultiByteToWideChar(CP_UTF8,MB_ERR_INVALID_CHARS,url->data(),static_cast<int>(url->size()),nullptr,0);
      if(n<=0){result->Error("link","Invalid link");return;}
      std::wstring wide(n,L'\0');MultiByteToWideChar(CP_UTF8,MB_ERR_INVALID_CHARS,url->data(),static_cast<int>(url->size()),wide.data(),n);
      const auto status=reinterpret_cast<INT_PTR>(ShellExecuteW(owner_,L"open",wide.c_str(),nullptr,nullptr,SW_SHOWNORMAL));
      if(status<=32)result->Error("link","Could not open this link");else result->Success();return;
    }
    if(call.method_name()!="readAttachments"){result->NotImplemented();return;}
    if(!image_jobs_.empty()){result->Error("clipboard","Media is already processing; try again shortly");return;}
    for(auto& worker:workers_)if(worker.joinable())worker.join();workers_.clear();
    if(!OpenClipboard(owner_)){result->Error("clipboard","Clipboard is busy; try again.");return;}
    try {
      flutter::EncodableMap output;
      if(IsClipboardFormatAvailable(CF_HDROP)) output[flutter::EncodableValue("files")]=flutter::EncodableValue(Files(static_cast<HDROP>(GetClipboardData(CF_HDROP))));
      else if(IsClipboardFormatAvailable(CF_BITMAP)) {
        const auto bitmap=static_cast<HBITMAP>(GetClipboardData(CF_BITMAP));
        const auto owned=static_cast<HBITMAP>(CopyImage(bitmap,IMAGE_BITMAP,0,0,LR_CREATEDIBSECTION));
        if(!owned) throw std::runtime_error("Could not copy the clipboard image.");
        CloseClipboard();
        auto job=std::make_shared<ImageJob>();job->result=std::move(result);
        const auto id=next_job_++;image_jobs_[id]=job;
        const HWND target=owner_;
        workers_.emplace_back([owned,job,id,target](){
          const HRESULT apartment=CoInitializeEx(nullptr,COINIT_MULTITHREADED);
          try{job->bytes=BitmapPng(owned);}catch(const std::exception& error){job->error=error.what();}
          DeleteObject(owned);if(SUCCEEDED(apartment))CoUninitialize();
          job->done.store(true,std::memory_order_release);PostMessageW(target,kImageReady,id,0);
        });
        return;
      }
      CloseClipboard();result->Success(flutter::EncodableValue(output));
    }catch(const std::exception& error){CloseClipboard();result->Error("clipboard",error.what());}
  });
  ole_=SUCCEEDED(OleInitialize(nullptr));
  if(ole_) {drop_=new DropTarget(channel_.get());if(FAILED(RegisterDragDrop(view_,drop_))){drop_->Release();drop_=nullptr;}}
}
bool NativeSharing::ShowTray(){
  if(tray_)return true;
  NOTIFYICONDATAW data{};data.cbSize=sizeof(data);data.hWnd=owner_;data.uID=1;
  data.uFlags=NIF_MESSAGE|NIF_ICON|NIF_TIP;data.uCallbackMessage=kTray;
  data.hIcon=reinterpret_cast<HICON>(GetClassLongPtrW(owner_,GCLP_HICON));
  if(!data.hIcon)data.hIcon=LoadIconW(nullptr,IDI_APPLICATION);
  wcscpy_s(data.szTip,L"LoopChat - receiving messages");
  tray_=Shell_NotifyIconW(NIM_ADD,&data)!=FALSE;return tray_;
}
void NativeSharing::RemoveTray(){
  if(!tray_)return;
  NOTIFYICONDATAW data{};data.cbSize=sizeof(data);data.hWnd=owner_;data.uID=1;
  Shell_NotifyIconW(NIM_DELETE,&data);tray_=false;
}
bool NativeSharing::StartInTray(){
  if(configured_ && !background_)return false;
  if(!ShowTray())return false;
  background_=true;startup_tray_=true;
  ShowWindow(owner_,SW_HIDE);
  background_channel_->InvokeMethod("visibility",std::make_unique<flutter::EncodableValue>(false));
  return true;
}
void NativeSharing::ClearIncomingCall(){
  incoming_call_.reset();
  if(call_popup_)call_popup_->Hide();
  if(ringing_)PlaySoundW(nullptr,nullptr,0);
  ringing_=false;
}
bool NativeSharing::PresentIncomingCall(bool force){
  if(!incoming_call_)return true;
  const auto now=GetTickCount64();
  if(now>=incoming_call_->until){ClearIncomingCall();return true;}
  const bool background=!IsWindowVisible(owner_) || IsIconic(owner_) || GetForegroundWindow()!=owner_;
  if(!force && !background){if(call_popup_)call_popup_->Hide();return true;}
  if(call_popup_->visible())return true;
  const auto call=*incoming_call_;
  return call_popup_->Show(call.caller,static_cast<unsigned int>(call.until-now),[this,call](bool answer){
    if(!incoming_call_ || incoming_call_->call!=call.call || GetTickCount64()>=call.until){ClearIncomingCall();return;}
    ClearIncomingCall();
    if(answer){RemoveTray();ShowWindow(owner_,SW_RESTORE);SetForegroundWindow(owner_);}
    flutter::EncodableMap payload;
    payload[flutter::EncodableValue("account")]=flutter::EncodableValue(call.account);
    payload[flutter::EncodableValue("chat")]=flutter::EncodableValue(call.chat);
    payload[flutter::EncodableValue("call")]=flutter::EncodableValue(call.call);
    payload[flutter::EncodableValue("callAction")]=flutter::EncodableValue(answer?"answer":"decline");
    background_channel_->InvokeMethod("callAction",std::make_unique<flutter::EncodableValue>(payload));
  },[this,call](){if(incoming_call_ && incoming_call_->call==call.call)ClearIncomingCall();});
}
void NativeSharing::RequestQuit(){
  if(quitting_)return;
  quitting_=true;
  background_channel_->InvokeMethod("quit",nullptr,
    std::make_unique<flutter::MethodResultFunctions<flutter::EncodableValue>>(
      [this](const flutter::EncodableValue*){RemoveTray();DestroyWindow(owner_);},
      [this](const std::string&,const std::string&,const flutter::EncodableValue*){
        quitting_=false;RemoveTray();ShowWindow(owner_,SW_RESTORE);
      },
      [this](){RemoveTray();DestroyWindow(owner_);}
    ));
}
bool NativeSharing::HandleMessage(UINT message,WPARAM wparam,LPARAM lparam){
  if(message==WM_CLOSE){
    if(background_ && ShowTray()){ShowWindow(owner_,SW_HIDE);PresentIncomingCall();}
    else RequestQuit();
    return true;
  }
  if(message==WM_SHOWWINDOW){
    if(wparam){startup_tray_=false;RemoveTray();}
    PresentIncomingCall();
    background_channel_->InvokeMethod("visibility",std::make_unique<flutter::EncodableValue>(wparam!=0));
  }
  // Windows can hide/minimize the Flutter surface before Dart gets a frame.
  // Re-present the existing authenticated hint directly in the native loop.
  if(message==WM_SIZE)PresentIncomingCall(wparam==SIZE_MINIMIZED);
  if(message==WM_ACTIVATE)PresentIncomingCall(LOWORD(wparam)==WA_INACTIVE);
  if(message==kTray){
    UINT command=0;
    if(lparam==WM_LBUTTONDBLCLK||lparam==WM_LBUTTONUP)command=1;
    if(lparam==WM_RBUTTONUP){
      HMENU menu=CreatePopupMenu();AppendMenuW(menu,MF_STRING,1,L"Open LoopChat");AppendMenuW(menu,MF_STRING,2,L"Quit LoopChat");
      POINT point{};GetCursorPos(&point);SetForegroundWindow(owner_);
      command=TrackPopupMenu(menu,TPM_RETURNCMD|TPM_RIGHTBUTTON,point.x,point.y,0,owner_,nullptr);DestroyMenu(menu);
    }
    if(command==1){RemoveTray();ShowWindow(owner_,SW_RESTORE);SetForegroundWindow(owner_);}
    if(command==2)RequestQuit();
    return true;
  }
  if(message!=kImageReady)return false;
  const auto found=image_jobs_.find(static_cast<unsigned long>(wparam));
  if(found==image_jobs_.end() || !found->second->done.load(std::memory_order_acquire))return true;
  auto job=found->second;image_jobs_.erase(found);
  if(!job->error.empty())job->result->Error("clipboard",job->error);
  else if(job->video)job->result->Success(flutter::EncodableValue(job->output));
  else {flutter::EncodableMap output;output[flutter::EncodableValue("png")]=flutter::EncodableValue(job->bytes);job->result->Success(flutter::EncodableValue(output));}
  return true;
}
NativeSharing::~NativeSharing(){ClearIncomingCall();RemoveTray();background_channel_=nullptr;for(auto& worker:workers_)if(worker.joinable())worker.join();image_jobs_.clear();if(drop_){RevokeDragDrop(view_);drop_->Release();}channel_=nullptr;if(ole_)OleUninitialize();}
