#include "window_placement.h"

namespace {

constexpr const wchar_t kKey[] = L"Software\\Tildeck";
constexpr const wchar_t kValue[] = L"WindowPlacement";
constexpr LONG kTitleBarHeight = 32;

bool TitleBarIsOnAScreen(const RECT& window) {
  const RECT title_bar = {window.left, window.top, window.right,
                          window.top + kTitleBarHeight};
  return ::MonitorFromRect(&title_bar, MONITOR_DEFAULTTONULL) != nullptr;
}

}  // namespace

void SaveWindowPlacement(HWND window) {
  WINDOWPLACEMENT placement = {};
  placement.length = sizeof(placement);
  if (!::GetWindowPlacement(window, &placement)) {
    return;
  }
  if (placement.showCmd == SW_SHOWMINIMIZED) {
    placement.showCmd = (placement.flags & WPF_RESTORETOMAXIMIZED) != 0
                            ? SW_SHOWMAXIMIZED
                            : SW_SHOWNORMAL;
  }
  ::RegSetKeyValueW(HKEY_CURRENT_USER, kKey, kValue, REG_BINARY, &placement,
                    sizeof(placement));
}

int RestoreWindowPlacement(HWND window) {
  WINDOWPLACEMENT placement = {};
  DWORD size = sizeof(placement);
  const LSTATUS result =
      ::RegGetValueW(HKEY_CURRENT_USER, kKey, kValue, RRF_RT_REG_BINARY,
                     nullptr, &placement, &size);
  if (result != ERROR_SUCCESS || size != sizeof(placement) ||
      placement.length != sizeof(placement) ||
      ::IsRectEmpty(&placement.rcNormalPosition)) {
    return SW_SHOWNORMAL;
  }
  const int show_command = placement.showCmd == SW_SHOWMAXIMIZED
                               ? SW_SHOWMAXIMIZED
                               : SW_SHOWNORMAL;
  if (!TitleBarIsOnAScreen(placement.rcNormalPosition)) {
    return show_command;
  }
  placement.showCmd = SW_HIDE;
  placement.flags = 0;
  // Once alone, a screen with another scale leaves the window resized for it.
  ::SetWindowPlacement(window, &placement);
  ::SetWindowPlacement(window, &placement);
  return show_command;
}
