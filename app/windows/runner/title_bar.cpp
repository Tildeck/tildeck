#include "title_bar.h"

#include <commctrl.h>
#include <shellapi.h>
#include <windowsx.h>

#include <memory>
#include <string>
#include <vector>

namespace {

constexpr UINT_PTR kViewSubclass = 1;
constexpr int kResizeBand = 4;
constexpr LONG kAutoHiddenTaskbarEdge = 2;

bool HasAutoHiddenTaskbar(UINT edge, const RECT& monitor) {
  APPBARDATA data = {};
  data.cbSize = sizeof(data);
  data.uEdge = edge;
  data.rc = monitor;
  return ::SHAppBarMessage(ABM_GETAUTOHIDEBAREX, &data) != 0;
}

void LeaveRoomForAutoHiddenTaskbar(const RECT& window, RECT* client) {
  MONITORINFO monitor = {};
  monitor.cbSize = sizeof(monitor);
  if (!::GetMonitorInfo(::MonitorFromRect(&window, MONITOR_DEFAULTTONEAREST),
                        &monitor)) {
    return;
  }
  if (HasAutoHiddenTaskbar(ABE_TOP, monitor.rcMonitor)) {
    client->top += kAutoHiddenTaskbarEdge;
  }
  if (HasAutoHiddenTaskbar(ABE_BOTTOM, monitor.rcMonitor)) {
    client->bottom -= kAutoHiddenTaskbarEdge;
  }
  if (HasAutoHiddenTaskbar(ABE_LEFT, monitor.rcMonitor)) {
    client->left += kAutoHiddenTaskbarEdge;
  }
  if (HasAutoHiddenTaskbar(ABE_RIGHT, monitor.rcMonitor)) {
    client->right -= kAutoHiddenTaskbarEdge;
  }
}

}  // namespace

TitleBar::TitleBar(HWND window) : window_(window) {}

TitleBar::~TitleBar() {
  if (view_) {
    ::RemoveWindowSubclass(view_, ViewProc, kViewSubclass);
  }
}

void TitleBar::Attach(
    HWND view, flutter::MethodChannel<flutter::EncodableValue>* channel) {
  view_ = view;
  channel_ = channel;
  ::SetWindowSubclass(view, ViewProc, kViewSubclass,
                      reinterpret_cast<DWORD_PTR>(this));
}

LRESULT CALLBACK TitleBar::ViewProc(HWND view, UINT message, WPARAM wparam,
                                    LPARAM lparam, UINT_PTR id,
                                    DWORD_PTR title_bar) {
  if (message == WM_NCHITTEST &&
      reinterpret_cast<TitleBar*>(title_bar)->HitTest(lparam) != HTCLIENT) {
    return HTTRANSPARENT;
  }
  return ::DefSubclassProc(view, message, wparam, lparam);
}

bool TitleBar::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call) {
  const std::string& method = call.method_name();
  if (method == "minimize") {
    ::PostMessage(window_, WM_SYSCOMMAND, SC_MINIMIZE, 0);
  } else if (method == "toggleMaximized") {
    ToggleMaximized();
  } else if (method == "close") {
    ::PostMessage(window_, WM_SYSCOMMAND, SC_CLOSE, 0);
  } else if (method == "startDrag") {
    StartDrag();
  } else if (method == "showSystemMenu") {
    ::PostMessage(window_, kShowSystemMenu, 0, 0);
  } else if (method == "reportMaximized") {
    ReportMaximized();
  } else if (method == "placeMaximizeButton") {
    const auto* place = std::get_if<std::vector<int32_t>>(call.arguments());
    if (place == nullptr || place->size() != 4) {
      return false;
    }
    maximize_button_ = {(*place)[0], (*place)[1], (*place)[2], (*place)[3]};
  } else {
    return false;
  }
  return true;
}

std::optional<LRESULT> TitleBar::HandleWindowMessage(UINT message,
                                                     WPARAM wparam,
                                                     LPARAM lparam) {
  const bool on_maximize_button = wparam == HTMAXBUTTON;
  switch (message) {
    case WM_NCCALCSIZE:
      if (wparam) {
        return RemoveCaption(wparam, lparam);
      }
      break;
    case WM_NCHITTEST: {
      const LRESULT hit = HitTest(lparam);
      if (hit != HTCLIENT) {
        return hit;
      }
      break;
    }
    case WM_NCMOUSEMOVE: {
      if (!on_maximize_button) {
        SetMaximizeButtonState(ButtonState::kIdle);
        break;
      }
      TRACKMOUSEEVENT leave = {sizeof(leave), TME_LEAVE | TME_NONCLIENT,
                               window_, 0};
      ::TrackMouseEvent(&leave);
      press_began_on_maximize_button_ =
          press_began_on_maximize_button_ && ::GetKeyState(VK_LBUTTON) < 0;
      SetMaximizeButtonState(press_began_on_maximize_button_
                                 ? ButtonState::kPressed
                                 : ButtonState::kHovered);
      return 0;
    }
    case WM_NCMOUSELEAVE:
      SetMaximizeButtonState(ButtonState::kIdle);
      break;
    case WM_NCLBUTTONDOWN:
    case WM_NCLBUTTONDBLCLK:
      press_began_on_maximize_button_ = on_maximize_button;
      if (on_maximize_button) {
        SetMaximizeButtonState(ButtonState::kPressed);
        return 0;
      }
      break;
    case WM_NCLBUTTONUP:
      if (on_maximize_button) {
        if (press_began_on_maximize_button_) {
          ToggleMaximized();
        }
        press_began_on_maximize_button_ = false;
        SetMaximizeButtonState(ButtonState::kHovered);
        return 0;
      }
      break;
    case WM_SIZE:
      if (maximized_ != (::IsZoomed(window_) != FALSE)) {
        ReportMaximized();
      }
      break;
    case kShowSystemMenu:
      ShowSystemMenu();
      return 0;
  }
  return std::nullopt;
}

int TitleBar::FrameThickness() const {
  const UINT dpi = ::GetDpiForWindow(window_);
  return ::GetSystemMetricsForDpi(SM_CYSIZEFRAME, dpi) +
         ::GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);
}

LRESULT TitleBar::RemoveCaption(WPARAM wparam, LPARAM lparam) const {
  RECT& client = reinterpret_cast<NCCALCSIZE_PARAMS*>(lparam)->rgrc[0];
  const RECT window = client;
  const LRESULT result =
      ::DefWindowProc(window_, WM_NCCALCSIZE, wparam, lparam);
  if (result != 0) {
    return result;
  }
  client.top = window.top;
  if (::IsZoomed(window_)) {
    client.top += FrameThickness();
    LeaveRoomForAutoHiddenTaskbar(window, &client);
  }
  return 0;
}

LRESULT TitleBar::HitTest(LPARAM screen_position) const {
  POINT point = {GET_X_LPARAM(screen_position), GET_Y_LPARAM(screen_position)};
  ::ScreenToClient(window_, &point);
  RECT client;
  ::GetClientRect(window_, &client);
  if (!::PtInRect(&client, point)) {
    return HTCLIENT;
  }
  const int band = ::MulDiv(kResizeBand, ::GetDpiForWindow(window_), 96);
  if (!::IsZoomed(window_) && point.y < band) {
    if (point.x < band) {
      return HTTOPLEFT;
    }
    return point.x >= client.right - band ? HTTOPRIGHT : HTTOP;
  }
  return ::PtInRect(&maximize_button_, point) ? HTMAXBUTTON : HTCLIENT;
}

void TitleBar::StartDrag() const {
  if (::GetKeyState(VK_LBUTTON) >= 0) {
    return;
  }
  POINT cursor;
  ::GetCursorPos(&cursor);
  POINT in_view = cursor;
  ::ScreenToClient(view_, &in_view);
  ::PostMessage(view_, WM_LBUTTONUP, 0, MAKELPARAM(in_view.x, in_view.y));
  ::PostMessage(window_, WM_NCLBUTTONDOWN, HTCAPTION,
                MAKELPARAM(cursor.x, cursor.y));
}

void TitleBar::ShowSystemMenu() const {
  const HWND window = window_;
  HMENU menu = ::GetSystemMenu(window, FALSE);
  const bool maximized = ::IsZoomed(window) != FALSE;
  const auto enable = [menu](UINT item, bool enabled) {
    ::EnableMenuItem(menu, item,
                     MF_BYCOMMAND | (enabled ? MF_ENABLED : MF_GRAYED));
  };
  enable(SC_RESTORE, maximized);
  enable(SC_MOVE, !maximized);
  enable(SC_SIZE, !maximized);
  enable(SC_MAXIMIZE, !maximized);
  POINT cursor;
  ::GetCursorPos(&cursor);
  const int command =
      ::TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON, cursor.x,
                       cursor.y, 0, window, nullptr);
  if (command != 0) {
    ::PostMessage(window, WM_SYSCOMMAND, command, 0);
  }
}

void TitleBar::ToggleMaximized() const {
  ::PostMessage(window_, WM_SYSCOMMAND,
                ::IsZoomed(window_) ? SC_RESTORE : SC_MAXIMIZE, 0);
}

void TitleBar::ReportMaximized() {
  maximized_ = ::IsZoomed(window_) != FALSE;
  if (channel_) {
    channel_->InvokeMethod(
        "maximized", std::make_unique<flutter::EncodableValue>(maximized_));
  }
}

void TitleBar::SetMaximizeButtonState(ButtonState state) {
  if (state == maximize_button_state_) {
    return;
  }
  maximize_button_state_ = state;
  if (channel_) {
    channel_->InvokeMethod("maximizeButton",
                           std::make_unique<flutter::EncodableValue>(
                               static_cast<int32_t>(state)));
  }
}
