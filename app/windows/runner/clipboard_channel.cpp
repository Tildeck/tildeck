#include "clipboard_channel.h"

#include <flutter/standard_method_codec.h>
#include <shellapi.h>

#include <cstdint>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "utils.h"

namespace {

using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;

constexpr int kOpenAttempts = 5;
constexpr DWORD kOpenRetryMilliseconds = 10;

bool OpenClipboardWithRetries(HWND window) {
  for (int attempt = 0; attempt < kOpenAttempts; ++attempt) {
    if (OpenClipboard(window)) {
      return true;
    }
    Sleep(kOpenRetryMilliseconds);
  }
  return false;
}

std::optional<EncodableValue> CopiedPaths() {
  HANDLE handle = GetClipboardData(CF_HDROP);
  if (handle == nullptr) {
    return std::nullopt;
  }
  HDROP drop = static_cast<HDROP>(handle);
  EncodableList paths;
  const UINT count = DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
  for (UINT index = 0; index < count; ++index) {
    std::wstring path(DragQueryFileW(drop, index, nullptr, 0) + 1, L'\0');
    DragQueryFileW(drop, index, path.data(), static_cast<UINT>(path.size()));
    paths.push_back(EncodableValue(Utf8FromUtf16(path.c_str())));
  }
  return EncodableValue(std::move(paths));
}

std::optional<EncodableValue> CopiedBytes(UINT format) {
  HANDLE handle = GetClipboardData(format);
  if (handle == nullptr) {
    return std::nullopt;
  }
  const auto* data = static_cast<const uint8_t*>(GlobalLock(handle));
  if (data == nullptr) {
    return std::nullopt;
  }
  std::vector<uint8_t> bytes(data, data + GlobalSize(handle));
  GlobalUnlock(handle);
  return EncodableValue(std::move(bytes));
}

EncodableValue Named(const char* name, std::optional<EncodableValue> value) {
  if (!value) {
    return EncodableValue();
  }
  return EncodableValue(EncodableMap{{EncodableValue(name), *std::move(value)}});
}

EncodableValue CopiedFiles(HWND window) {
  const UINT png = RegisterClipboardFormatW(L"PNG");
  UINT formats[] = {CF_UNICODETEXT, CF_HDROP, png, CF_DIB};
  const int format = GetPriorityClipboardFormat(formats, 4);
  if (format <= 0 || format == CF_UNICODETEXT ||
      !OpenClipboardWithRetries(window)) {
    return EncodableValue();
  }
  EncodableValue copied =
      format == CF_HDROP ? Named("paths", CopiedPaths())
      : format == CF_DIB ? Named("bitmap", CopiedBytes(CF_DIB))
                         : Named("png", CopiedBytes(png));
  CloseClipboard();
  return copied;
}

}  // namespace

ClipboardChannel::ClipboardChannel(flutter::BinaryMessenger* messenger,
                                   HWND window)
    : channel_(std::make_unique<flutter::MethodChannel<EncodableValue>>(
          messenger, "tildeck/clipboard",
          &flutter::StandardMethodCodec::GetInstance())) {
  channel_->SetMethodCallHandler([window](const auto& call, auto result) {
    if (call.method_name() == "files") {
      result->Success(CopiedFiles(window));
    } else {
      result->NotImplemented();
    }
  });
}
