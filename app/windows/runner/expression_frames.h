#pragma once
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Storage.h>
#include <winrt/Windows.Storage.Streams.h>
#include <winrt/Windows.Media.Editing.h>
#include <winrt/Windows.Media.MediaProperties.h>
#include <flutter/encodable_value.h>
#include <filesystem>

// Runs on an MTA worker, with bounded output and no persistent plaintext copies.
inline flutter::EncodableMap ExpressionFrames(const std::wstring& path,
    int start, int end, int count, int size) {
  using namespace winrt::Windows;
  if (start < 0 || end <= start || end - start > 8000 || count < 1 || count > 48 ||
      size != 256 || !std::filesystem::is_regular_file(path) ||
      std::filesystem::file_size(path) > 64 * 1024 * 1024) {
    throw std::runtime_error("Choose a local video up to 64 MB and an eight-second segment");
  }
  const auto file = Storage::StorageFile::GetFileFromPathAsync(path).get();
  const auto clip = Media::Editing::MediaClip::CreateFromFileAsync(file).get();
  const auto duration = clip.OriginalDuration().count() / 10000;
  if (duration <= 0 || duration > 300000 || end > duration + 50)
    throw std::runtime_error("Choose a video up to five minutes long");
  Media::Editing::MediaComposition composition;
  composition.Clips().Append(clip);
  const auto properties=clip.GetVideoEncodingProperties();
  const auto width=properties.Width(),height=properties.Height();
  if(!width||!height)throw std::runtime_error("Invalid video dimensions");
  const double scale=static_cast<double>(size)/((width>height)?width:height);
  const int preview_width=(std::max)(1,static_cast<int>(width*scale));
  const int preview_height=(std::max)(1,static_cast<int>(height*scale));
  flutter::EncodableList frames;
  for (int i = 0; i < count; ++i) {
    const int64_t milliseconds = start + static_cast<int64_t>(end - start) * i / count;
    const auto stream = composition.GetThumbnailAsync(Foundation::TimeSpan(milliseconds * 10000),
        preview_width, preview_height, Media::Editing::VideoFramePrecision::NearestFrame).get();
    if (stream.Size() > 1024 * 1024) throw std::runtime_error("Video frame exceeds preview budget");
    Storage::Streams::DataReader reader(stream.GetInputStreamAt(0));
    const auto length = static_cast<uint32_t>(stream.Size());
    reader.LoadAsync(length).get();
    std::vector<uint8_t> bytes(length);
    reader.ReadBytes(bytes);
    frames.emplace_back(bytes);
    reader.Close(); stream.Close();
  }
  return {{flutter::EncodableValue("frames"), flutter::EncodableValue(frames)}};
}
