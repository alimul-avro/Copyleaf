#include "bubble.h"

#include <dwmapi.h>

#include <algorithm>

namespace {
constexpr wchar_t kClass[] = L"CopyleafBubble";
constexpr UINT_PTR kEnd = 1;
constexpr int kWidth = 330, kPad = 14, kBar = 4;

HFONT Font(int size, int weight) {
  return ::CreateFontW(-size, 0, 0, 0, weight, 0, 0, 0, DEFAULT_CHARSET, 0, 0,
                       CLEARTYPE_QUALITY, 0, L"Segoe UI");
}

// The first two lines that fit, with dots when there is more.
constexpr UINT kBody = DT_WORDBREAK | DT_EDITCONTROL | DT_END_ELLIPSIS | DT_NOPREFIX;
}  // namespace

void Bubble::Show(HWND owner, UINT message, const std::wstring& title,
                  const std::wstring& text, bool dark) {
  Hide();
  owner_ = owner;
  message_ = message;
  title_ = title;
  dark_ = dark;
  // Line breaks and long runs of spaces would waste the little room.
  text_.clear();
  for (wchar_t c : text) {
    const bool space = c <= L' ';
    if (space && (text_.empty() || text_.back() == L' ')) continue;
    text_ += space ? L' ' : c;
    if (text_.size() >= 200) break;
  }
  HINSTANCE app = ::GetModuleHandleW(nullptr);
  WNDCLASSW c = {};
  c.lpfnWndProc = Proc;
  c.hInstance = app;
  c.lpszClassName = kClass;
  c.hCursor = ::LoadCursorW(nullptr, IDC_HAND);
  ::RegisterClassW(&c);  // Fails when it is there already, which is fine.

  POINT p;
  ::GetCursorPos(&p);
  MONITORINFO m = {};
  m.cbSize = sizeof(m);
  ::GetMonitorInfoW(::MonitorFromPoint(p, MONITOR_DEFAULTTONEAREST), &m);
  window_ = ::CreateWindowExW(
      WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE, kClass,
      (title_ + L". " + text_).c_str(), WS_POPUP, m.rcWork.right - 10,
      m.rcWork.bottom - 10, 1, 1, nullptr, nullptr, app, this);
  if (!window_) return;
  dpi_ = ::GetDpiForWindow(window_);
  auto px = [this](int v) { return ::MulDiv(v, dpi_, 96); };

  int height = px(kPad) * 2 + px(20);
  if (!text_.empty()) {
    HDC dc = ::GetDC(window_);
    HFONT font = Font(px(13), FW_NORMAL);
    HGDIOBJ old = ::SelectObject(dc, font);
    RECT r = {0, 0, px(kWidth - 2 * kPad - kBar), 0};
    ::DrawTextW(dc, text_.c_str(), -1, &r, kBody | DT_CALCRECT);
    TEXTMETRICW t;
    ::GetTextMetricsW(dc, &t);
    height += px(2) + std::min<int>(r.bottom, 2 * t.tmHeight);
    ::SelectObject(dc, old);
    ::DeleteObject(font);
    ::ReleaseDC(window_, dc);
  }
  ::SetWindowDisplayAffinity(window_, 0x11);  // WDA_EXCLUDEFROMCAPTURE
  const DWORD round = 2;
  ::DwmSetWindowAttribute(window_, 33, &round, sizeof(round));
  ::SetWindowPos(window_, HWND_TOPMOST, m.rcWork.right - px(kWidth) - px(14),
                 m.rcWork.bottom - height - px(14), px(kWidth), height,
                 SWP_NOACTIVATE | SWP_SHOWWINDOW);
  ::SetTimer(window_, kEnd, 2200, nullptr);
}

void Bubble::Hide() {
  if (window_) ::DestroyWindow(window_);
  window_ = nullptr;
}

LRESULT CALLBACK Bubble::Proc(HWND w, UINT message, WPARAM wparam, LPARAM lparam) {
  if (message == WM_NCCREATE) {
    ::SetWindowLongPtrW(
        w, GWLP_USERDATA,
        reinterpret_cast<LONG_PTR>(
            reinterpret_cast<CREATESTRUCTW*>(lparam)->lpCreateParams));
  }
  auto* self = reinterpret_cast<Bubble*>(::GetWindowLongPtrW(w, GWLP_USERDATA));
  if (!self) return ::DefWindowProcW(w, message, wparam, lparam);
  switch (message) {
    case WM_MOUSEACTIVATE:
      return MA_NOACTIVATE;
    case WM_ERASEBKGND:
      return 1;
    case WM_PAINT: {
      PAINTSTRUCT p;
      self->Paint(::BeginPaint(w, &p));
      ::EndPaint(w, &p);
      return 0;
    }
    case WM_TIMER: {
      // It waits while the mouse is on it.
      POINT p;
      RECT r;
      ::GetCursorPos(&p);
      ::GetWindowRect(w, &r);
      if (::PtInRect(&r, p)) {
        ::SetTimer(w, kEnd, 700, nullptr);
      } else {
        self->Hide();
      }
      return 0;
    }
    case WM_LBUTTONUP:
      ::PostMessageW(self->owner_, self->message_, 0, 0);
      self->Hide();
      return 0;
  }
  return ::DefWindowProcW(w, message, wparam, lparam);
}

void Bubble::Paint(HDC dc) {
  auto px = [this](int v) { return ::MulDiv(v, dpi_, 96); };
  RECT r;
  ::GetClientRect(window_, &r);
  auto fill = [dc](const RECT& a, COLORREF color) {
    HBRUSH b = ::CreateSolidBrush(color);
    ::FillRect(dc, &a, b);
    ::DeleteObject(b);
  };
  fill(r, dark_ ? RGB(18, 33, 29) : RGB(255, 255, 255));
  fill({0, 0, px(kBar), r.bottom}, dark_ ? RGB(79, 214, 180) : RGB(0, 112, 92));
  ::SetBkMode(dc, TRANSPARENT);
  HFONT bold = Font(px(14), FW_SEMIBOLD), normal = Font(px(13), FW_NORMAL);
  HGDIOBJ old = ::SelectObject(dc, bold);
  ::SetTextColor(dc, dark_ ? RGB(232, 243, 240) : RGB(12, 33, 29));
  RECT t = {px(kPad + kBar), px(kPad), r.right - px(kPad), px(kPad + 20)};
  ::DrawTextW(dc, title_.c_str(), -1, &t, DT_SINGLELINE | DT_END_ELLIPSIS | DT_NOPREFIX);
  ::SelectObject(dc, normal);
  ::SetTextColor(dc, dark_ ? RGB(151, 176, 169) : RGB(75, 99, 93));
  t.top = t.bottom + px(2);
  t.bottom = r.bottom - px(kPad);
  ::DrawTextW(dc, text_.c_str(), -1, &t, kBody);
  ::SelectObject(dc, old);
  ::DeleteObject(bold);
  ::DeleteObject(normal);
}
