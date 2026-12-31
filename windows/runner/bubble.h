#ifndef RUNNER_BUBBLE_H_
#define RUNNER_BUBBLE_H_

#include <windows.h>

#include <string>

// A small note near the clock that goes away by itself. A new one replaces the old one, so
// copying a lot never makes a queue. It doesn't take the focus, stay in the notification
// center or show in screenshots and recordings.
class Bubble {
 public:
  ~Bubble() { Hide(); }
  // Posts `message` to `owner` when it is clicked.
  void Show(HWND owner, UINT message, const std::wstring& title,
            const std::wstring& text, bool dark);
  void Hide();

 private:
  static LRESULT CALLBACK Proc(HWND, UINT, WPARAM, LPARAM);
  void Paint(HDC dc);

  HWND window_ = nullptr;
  HWND owner_ = nullptr;
  UINT message_ = 0;
  UINT dpi_ = 96;
  bool dark_ = false;
  std::wstring title_, text_;
};

#endif  // RUNNER_BUBBLE_H_
