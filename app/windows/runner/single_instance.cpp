#include "single_instance.h"

#include "win32_window.h"

namespace {

constexpr const wchar_t kMutexName[] = L"Local\\com.tildeck.app";
constexpr int kAttempts = 50;
constexpr DWORD kAttemptDelayMs = 100;
constexpr UINT kLinkTimeoutMs = 3000;

void SendLink(HWND window, const std::string& link) {
  if (link.empty() || link.size() > kMaxLinkLength) {
    return;
  }
  COPYDATASTRUCT data = {};
  data.dwData = kOpenLinkMessage;
  data.cbData = static_cast<DWORD>(link.size());
  data.lpData = const_cast<char*>(link.data());
  ::SendMessageTimeoutW(window, WM_COPYDATA, 0,
                        reinterpret_cast<LPARAM>(&data), SMTO_ABORTIFHUNG,
                        kLinkTimeoutMs, nullptr);
}

bool ShowRunningWindow(const std::string& link) {
  HWND window = ::FindWindowW(kWindowClassName, nullptr);
  if (window == nullptr || !::IsWindowVisible(window)) {
    return false;
  }
  if (::IsIconic(window)) {
    ::ShowWindowAsync(window, SW_RESTORE);
  }
  ::SetForegroundWindow(window);
  SendLink(window, link);
  return true;
}

}  // namespace

bool ClaimSingleInstance(const std::string& link) {
  for (int attempt = 0; attempt < kAttempts; ++attempt) {
    HANDLE mutex = ::CreateMutexW(nullptr, FALSE, kMutexName);
    if (mutex == nullptr || ::GetLastError() != ERROR_ALREADY_EXISTS) {
      return true;
    }
    ::CloseHandle(mutex);
    if (ShowRunningWindow(link)) {
      return false;
    }
    ::Sleep(kAttemptDelayMs);
  }
  return true;
}
