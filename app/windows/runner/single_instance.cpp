#include "single_instance.h"

#include <windows.h>

#include "win32_window.h"

namespace {

constexpr const wchar_t kMutexName[] = L"Local\\com.tildeck.app";
constexpr int kAttempts = 50;
constexpr DWORD kAttemptDelayMs = 100;

bool ShowRunningWindow() {
  HWND window = ::FindWindowW(kWindowClassName, nullptr);
  if (window == nullptr || !::IsWindowVisible(window)) {
    return false;
  }
  if (::IsIconic(window)) {
    ::ShowWindowAsync(window, SW_RESTORE);
  }
  ::SetForegroundWindow(window);
  return true;
}

}  // namespace

bool ClaimSingleInstance() {
  for (int attempt = 0; attempt < kAttempts; ++attempt) {
    HANDLE mutex = ::CreateMutexW(nullptr, FALSE, kMutexName);
    if (mutex == nullptr || ::GetLastError() != ERROR_ALREADY_EXISTS) {
      return true;
    }
    ::CloseHandle(mutex);
    if (ShowRunningWindow()) {
      return false;
    }
    ::Sleep(kAttemptDelayMs);
  }
  return true;
}
