import Foundation
import AVFoundation
import CoreBluetooth
#if os(macOS)
import Cocoa
import FlutterMacOS
#else
import UIKit
import Flutter
#endif

/// Native operations used by the shared, encrypted Flutter client. No shell
/// commands, profile data or account keys cross these method channels.
final class LoopPlatformBridge: NSObject, CBCentralManagerDelegate {
  private let sharing: FlutterMethodChannel
  private let capabilities: FlutterMethodChannel
  private var bluetooth: CBCentralManager?
  private var pendingBluetooth: [FlutterResult] = []
  private var renderingFrames = false
  #if os(iOS)
  private var documentExport: LoopDocumentExport?
  #endif

  init(messenger: FlutterBinaryMessenger) {
    sharing = FlutterMethodChannel(name: "dev.loopchat/sharing", binaryMessenger: messenger)
    capabilities = FlutterMethodChannel(name: "dev.loopchat/capabilities", binaryMessenger: messenger)
    super.init()
    #if os(iOS)
    documentExport = LoopDocumentExport(messenger: messenger)
    #endif
    sharing.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    capabilities.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { return }
      if call.method == "inspect" {
        self.inspectBluetooth(result)
      } else if call.method == "activate" {
        #if os(macOS)
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first?.deminiaturize(nil)
        NSApp.windows.first?.makeKeyAndOrderFront(nil)
        #endif
        result(nil)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "openSideStoreSource":
      #if os(iOS)
      var source = URLComponents()
      source.scheme = "sidestore"
      source.host = "source"
      source.queryItems = [URLQueryItem(name: "url", value: "https://raw.githubusercontent.com/definatlynotrayyan-byte/loopchat-releases/main/apple-source.json")]
      guard let url = source.url, UIApplication.shared.canOpenURL(url) else {
        result(FlutterError(code: "sidestore_missing", message: "Install SideStore once, then try again.", details: nil))
        return
      }
      UIApplication.shared.open(url, options: [:]) { opened in
        result(opened ? nil : FlutterError(code: "open_update", message: "Could not open SideStore.", details: nil))
      }
      #else
      result(FlutterError(code: "unsupported_update", message: "SideStore updates are available on iPhone and iPad.", details: nil))
      #endif
    case "openLink":
      guard let text = args["url"] as? String, text.count <= 8192,
        let url = URL(string: text), ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
        url.host != nil, url.user == nil, url.password == nil else {
        result(FlutterError(code: "invalid_link", message: "This link cannot be opened safely.", details: nil))
        return
      }
      #if os(macOS)
      if NSWorkspace.shared.open(url) { result(nil) }
      else { result(FlutterError(code: "open_link", message: "No browser could open this link.", details: nil)) }
      #else
      UIApplication.shared.open(url, options: [:]) { opened in
        result(opened ? nil : FlutterError(code: "open_link", message: "No browser could open this link.", details: nil))
      }
      #endif
    case "appVersion":
      let info = Bundle.main.infoDictionary ?? [:]
      result("\(info["CFBundleShortVersionString"] as? String ?? "0.0.0")+\(info["CFBundleVersion"] as? String ?? "0")")
    case "appleUpdateInfo":
      let info = Bundle.main.infoDictionary ?? [:]
      let receipt = Bundle.main.appStoreReceiptURL
      var distribution = "development"
      #if !DEBUG && !targetEnvironment(simulator)
      if let receipt = receipt, FileManager.default.fileExists(atPath: receipt.path) {
        distribution = receipt.lastPathComponent == "sandboxReceipt" ? "testflight" : "app-store"
      }
      #endif
      result(["distribution": distribution,
        "version": "\(info["CFBundleShortVersionString"] as? String ?? "0.0.0")+\(info["CFBundleVersion"] as? String ?? "0")"])
    case "availableStorage":
      let home = URL(fileURLWithPath: NSHomeDirectory())
      let values = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
      result(values?.volumeAvailableCapacityForImportantUsage)
    case "readAttachments":
      result(readClipboard())
    case "videoFrames":
      extractFrames(args, result: result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func readClipboard() -> [String: Any] {
    let limit = 64 * 1024 * 1024
    #if os(macOS)
    let board = NSPasteboard.general
    let urls = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [])
      .filter { $0.isFileURL && $0.path.count <= 32767 }
    if !urls.isEmpty { return ["files": Array(urls.prefix(32)).map { $0.path }] }
    var data = board.data(forType: .png)
    if data == nil, let tiff = board.data(forType: .tiff), tiff.count <= limit,
      let bitmap = NSBitmapImageRep(data: tiff), bitmap.pixelsWide <= 8192,
      bitmap.pixelsHigh <= 8192, bitmap.pixelsWide * bitmap.pixelsHigh <= 16777216 {
      data = bitmap.representation(using: .png, properties: [:])
    }
    #else
    // Access only on an explicit Paste action. iOS owns the paste permission UI.
    let board = UIPasteboard.general
    // Never return a provider-owned temporary file URL: its access may expire
    // before Flutter encrypts it. Files should be attached with the document picker.
    var data = board.data(forPasteboardType: "public.png")
    if data == nil, let image = board.image,
      image.size.width * image.scale <= 8192, image.size.height * image.scale <= 8192,
      image.size.width * image.size.height * image.scale * image.scale <= 16777216 {
      data = image.pngData()
    }
    #endif
    if let png = data, png.count <= limit { return ["png": FlutterStandardTypedData(bytes: png)] }
    return [:]
  }

  private func inspectBluetooth(_ result: @escaping FlutterResult) {
    if let manager = bluetooth, manager.state != .unknown && manager.state != .resetting {
      result(bluetoothInfo(manager.state))
      return
    }
    pendingBluetooth.append(result)
    if bluetooth == nil {
      bluetooth = CBCentralManager(delegate: self, queue: .main,
        options: [CBCentralManagerOptionShowPowerAlertKey: false])
      DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
        self?.finishBluetooth()
      }
    }
  }

  func centralManagerDidUpdateState(_ central: CBCentralManager) {
    if central.state != .unknown && central.state != .resetting { finishBluetooth() }
  }

  private func bluetoothInfo(_ state: CBManagerState) -> [String: Any] {
    let available = state == .poweredOn || state == .poweredOff
    return ["central": available, "peripheral": available,
      "detail": state == .poweredOn ? "Bluetooth ready" : state == .poweredOff
        ? "Turn on Bluetooth for nearby discovery. Online messaging still works."
        : "Bluetooth is unavailable or permission was denied. Online messaging still works."]
  }

  private func finishBluetooth() {
    let callbacks = pendingBluetooth
    pendingBluetooth.removeAll()
    let info = bluetoothInfo(bluetooth?.state ?? .unknown)
    for callback in callbacks { callback(info) }
  }

  private func extractFrames(_ args: [String: Any], result: @escaping FlutterResult) {
    guard !renderingFrames, let path = args["path"] as? String,
      path.hasPrefix("/"), path.count <= 32767,
      let start = args["startMs"] as? Int, let end = args["endMs"] as? Int,
      let count = args["count"] as? Int, let size = args["size"] as? Int,
      start >= 0, end > start, end - start <= 8000,
      (1...48).contains(count), (32...256).contains(size) else {
      result(FlutterError(code: "invalid_frames", message: "Choose a clip of up to eight seconds.", details: nil))
      return
    }
    renderingFrames = true
    DispatchQueue.global(qos: .userInitiated).async {
      let generator = AVAssetImageGenerator(asset: AVURLAsset(url: URL(fileURLWithPath: path)))
      generator.appliesPreferredTrackTransform = true
      generator.maximumSize = CGSize(width: size, height: size)
      var frames: [FlutterStandardTypedData] = []
      do {
        for index in 0..<count {
          try autoreleasepool {
            let ms = start + (end - start) * index / count
            let image = try generator.copyCGImage(at: CMTime(value: Int64(ms), timescale: 1000), actualTime: nil)
            #if os(macOS)
            let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            #else
            let data = UIImage(cgImage: image).pngData()
            #endif
            if let png = data { frames.append(FlutterStandardTypedData(bytes: png)) }
          }
        }
        DispatchQueue.main.async { [weak self] in
          self?.renderingFrames = false
          result(["frames": frames])
        }
      } catch {
        DispatchQueue.main.async { [weak self] in
          self?.renderingFrames = false
          result(FlutterError(code: "frames_failed", message: "This clip could not be converted. Try a different video.", details: nil))
        }
      }
    }
  }
}

#if os(iOS)
/// UIKit's document picker exports a verified, app-owned staging file. Provider
/// URLs are never handed to Dart or reopened after their scoped access ends.
final class LoopDocumentExport: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
  private let channel: FlutterMethodChannel
  private var pending: FlutterResult?

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "dev.loopchat/documents", binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { return }
      guard call.method == "export" else { result(FlutterMethodNotImplemented); return }
      self.export(call.arguments as? [String: Any] ?? [:], result: result)
    }
  }

  private func export(_ args: [String: Any], result: @escaping FlutterResult) {
    guard pending == nil else {
      result(FlutterError(code: "export_busy", message: "Finish saving the current attachment first.", details: nil))
      return
    }
    guard let path = args["path"] as? String, path.count <= 32767 else {
      result(FlutterError(code: "invalid_export", message: "This attachment cannot be saved.", details: nil))
      return
    }
    let temporary = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().standardizedFileURL
    var source = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
    let directory = source.deletingLastPathComponent()
    guard directory.deletingLastPathComponent() == temporary,
      directory.lastPathComponent.hasPrefix("loopchat-export-"),
      let values = try? source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
      values.isRegularFile == true, (values.fileSize ?? 0) > 0 else {
      result(FlutterError(code: "invalid_export", message: "This attachment cannot be saved.", details: nil))
      return
    }
    guard let scene = UIApplication.shared.connectedScenes
      .compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive }),
      let root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else {
      result(FlutterError(code: "export_unavailable", message: "Return to LoopChat and try saving again.", details: nil))
      return
    }
    var presenter = root
    while let shown = presenter.presentedViewController { presenter = shown }
    guard !presenter.isBeingDismissed else {
      result(FlutterError(code: "export_unavailable", message: "Close the current dialog and try again.", details: nil))
      return
    }
    do {
      var protection = URLResourceValues()
      protection.isExcludedFromBackup = true
      try source.setResourceValues(protection)
      try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: source.path)
    } catch {
      result(FlutterError(code: "export_protection", message: "Couldn’t prepare this attachment safely. Try again.", details: nil))
      return
    }
    let picker = UIDocumentPickerViewController(forExporting: [source], asCopy: true)
    picker.delegate = self
    picker.modalPresentationStyle = .formSheet
    pending = result
    presenter.present(picker, animated: true)
    picker.presentationController?.delegate = self
  }

  private func finish(_ saved: Bool) {
    let result = pending
    pending = nil
    result?(saved)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    finish(!urls.isEmpty)
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish(false) }
  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { finish(false) }
}
#endif
