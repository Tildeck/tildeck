#ifndef RUNNER_TITLE_BAR_H_
#define RUNNER_TITLE_BAR_H_

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <optional>

class TitleBar {
 public:
  explicit TitleBar(HWND window);
  ~TitleBar();

  TitleBar(const TitleBar&) = delete;
  TitleBar& operator=(const TitleBar&) = delete;

  void Attach(HWND view,
              flutter::MethodChannel<flutter::EncodableValue>* channel);

  bool HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call);

  std::optional<LRESULT> HandleWindowMessage(UINT message, WPARAM wparam,
                                             LPARAM lparam);

 private:
  enum class ButtonState { kIdle, kHovered, kPressed };

  static constexpr UINT kShowSystemMenu = WM_APP + 2;

  static LRESULT CALLBACK ViewProc(HWND view, UINT message, WPARAM wparam,
                                   LPARAM lparam, UINT_PTR id,
                                   DWORD_PTR title_bar);

  int FrameThickness() const;
  LRESULT RemoveCaption(WPARAM wparam, LPARAM lparam) const;
  LRESULT HitTest(LPARAM screen_position) const;
  void StartDrag() const;
  void ShowSystemMenu() const;
  void ToggleMaximized() const;
  void ReportMaximized();
  void SetMaximizeButtonState(ButtonState state);

  HWND window_;
  HWND view_ = nullptr;
  flutter::MethodChannel<flutter::EncodableValue>* channel_ = nullptr;
  RECT maximize_button_ = {};
  ButtonState maximize_button_state_ = ButtonState::kIdle;
  bool press_began_on_maximize_button_ = false;
  bool maximized_ = false;
};

#endif  // RUNNER_TITLE_BAR_H_
