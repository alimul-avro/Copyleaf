#include "live.h"

#include <dwmapi.h>

#include <algorithm>
#include <cstdlib>
#include <cstring>
#include <utility>

namespace {
constexpr wchar_t kBar[] = L"CopyleafLiveBar", kCover[] = L"CopyleafLiveCover";
constexpr COLORREF kClear = RGB(1, 2, 3);  // What the cover lets through.
constexpr int kTile = 16, kPad = 10, kRow = 32;
constexpr UINT_PTR kMenuGone = 1;
constexpr UINT kBody = DT_WORDBREAK | DT_NOPREFIX | DT_EDITCONTROL;

// Segoe UI has no letters for the languages of India and Bangladesh.
const wchar_t* FaceFor(const std::wstring& text) {
  for (wchar_t c : text) {
    if (c >= 0x900 && c < 0xe00) return L"Nirmala UI";
    if (c >= 0xe00 && c < 0xe80) return L"Leelawadee UI";
    if (c >= 0x3040 && c < 0x3100) return L"Yu Gothic UI";
    if (c >= 0xac00 && c < 0xd7b0) return L"Malgun Gothic";
    if (c >= 0x4e00 && c < 0xa000) return L"Microsoft YaHei UI";
  }
  return L"Segoe UI";
}

HFONT Font(int size, int weight, const wchar_t* face = L"Segoe UI") {
  return ::CreateFontW(-size, 0, 0, 0, weight, 0, 0, 0, DEFAULT_CHARSET, 0, 0,
                       CLEARTYPE_QUALITY, 0, face);
}

// How wide the longest word is, because a word must not break in the middle. Thai, Chinese and
// Japanese have no spaces and may break.
LONG LongestWord(HDC dc, const std::wstring& text) {
  LONG most = 0;
  for (size_t i = 0; i < text.size();) {
    const size_t end = std::min(text.find_first_of(L" \n", i), text.size());
    SIZE s = {};
    const bool spaced = std::none_of(text.begin() + i, text.begin() + end, [](wchar_t c) {
      return (c >= 0xe00 && c < 0xf00) || (c >= 0x2e80 && c < 0xac00) || (c >= 0xf900 && c < 0xfb00) || c >= 0xff00;
    });
    if (spaced) ::GetTextExtentPoint32W(dc, text.c_str() + i, static_cast<int>(end - i), &s);
    most = std::max(most, s.cx);
    i = end + 1;
  }
  return most;
}

void Fill(HDC dc, const RECT& r, COLORREF color) {
  HBRUSH b = ::CreateSolidBrush(color);
  ::FillRect(dc, &r, b);
  ::DeleteObject(b);
}

int Away(COLORREF a, COLORREF b) {
  return std::abs(GetRValue(a) - GetRValue(b)) + std::abs(GetGValue(a) - GetGValue(b)) +
         std::abs(GetBValue(a) - GetBValue(b));
}

template <typename T>
T* Self(HWND w, UINT message, LPARAM lparam) {
  if (message == WM_NCCREATE) {
    ::SetWindowLongPtrW(w, GWLP_USERDATA,
                        reinterpret_cast<LONG_PTR>(
                            reinterpret_cast<CREATESTRUCTW*>(lparam)->lpCreateParams));
  }
  return reinterpret_cast<T*>(::GetWindowLongPtrW(w, GWLP_USERDATA));
}

// Draws without flicker.
template <typename Draw>
void PaintTo(HWND w, Draw draw) {
  PAINTSTRUCT p;
  HDC to = ::BeginPaint(w, &p);
  RECT r;
  ::GetClientRect(w, &r);
  HDC dc = ::CreateCompatibleDC(to);
  HBITMAP bitmap = ::CreateCompatibleBitmap(to, r.right, r.bottom);
  HGDIOBJ old = ::SelectObject(dc, bitmap);
  ::SetBkMode(dc, TRANSPARENT);
  draw(dc);
  ::BitBlt(to, 0, 0, r.right, r.bottom, dc, 0, 0, SRCCOPY);
  ::SelectObject(dc, old);
  ::DeleteObject(bitmap);
  ::DeleteDC(dc);
  ::EndPaint(w, &p);
}
}  // namespace

bool Live::Start(HWND owner, UINT message, const RECT& area, bool dark) {
  Stop();
  owner_ = owner;
  message_ = message;
  area_ = area;
  dark_ = dark;
  HINSTANCE app = ::GetModuleHandleW(nullptr);
  WNDCLASSW c = {};
  c.hInstance = app;
  c.hCursor = ::LoadCursorW(nullptr, IDC_ARROW);
  c.lpfnWndProc = BarProc;
  c.lpszClassName = kBar;
  ::RegisterClassW(&c);
  c.lpfnWndProc = CoverProc;
  c.lpszClassName = kCover;
  ::RegisterClassW(&c);

  // The cover lets every click through to what is below it.
  const int edge = 2;
  cover_ = ::CreateWindowExW(
      WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_LAYERED | WS_EX_TRANSPARENT,
      kCover, L"Copyleaf translation", WS_POPUP, area.left - edge, area.top - edge,
      area.right - area.left + 2 * edge, area.bottom - area.top + 2 * edge, nullptr, nullptr, app,
      this);
  bar_ = ::CreateWindowExW(WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE, kBar,
                           L"Copyleaf translation", WS_POPUP, area.left, area.bottom, 10, 10,
                           nullptr, nullptr, app, this);
  if (!bar_ || !cover_) {
    Stop();
    return false;
  }
  dpi_ = ::GetDpiForWindow(bar_);
  const DWORD round = 2;
  ::DwmSetWindowAttribute(bar_, 33, &round, sizeof(round));
  ::SetLayeredWindowAttributes(cover_, kClear, 255, LWA_COLORKEY);
  const bool hidden = ::SetWindowDisplayAffinity(bar_, 0x11) &&  // WDA_EXCLUDEFROMCAPTURE
                      ::SetWindowDisplayAffinity(cover_, 0x11);
  ::SetWindowPos(cover_, HWND_TOPMOST, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW);
  return hidden;
}

void Live::Stop() {
  if (cover_) ::DestroyWindow(cover_);
  if (bar_) ::DestroyWindow(bar_);
  cover_ = bar_ = nullptr;
  moved_ = menu_ = false;
  small_changes_ = 0;
  last_ = {};
  blocks_.clear();
  buttons_.clear();
  text_.clear();
}

bool Live::Shot(bool always, clip::Pixels* out) {
  clip::Pixels now;
  // The menu lies over the area, and its own words must not be translated.
  if (!bar_ || menu_ || !clip::CaptureArea(area_, &now)) return false;
  if (!always && now.width == last_.width && now.height == last_.height) {
    // Compares small squares. A blinking cursor changes one or two of them, which counts only
    // when it stays that way.
    const int w = now.width, h = now.height;
    const int across = (w + kTile - 1) / kTile, down = (h + kTile - 1) / kTile;
    std::vector<char> changed(static_cast<size_t>(across) * down);
    int count = 0;
    for (int ty = 0; ty < down; ++ty) {
      for (int tx = 0; tx < across; ++tx) {
        const int left = tx * kTile, n = std::min(kTile, w - left) * 4;
        for (int y = ty * kTile; y < std::min(h, (ty + 1) * kTile); ++y) {
          const size_t at = (static_cast<size_t>(y) * w + left) * 4;
          if (std::memcmp(&now.bgra[at], &last_.bgra[at], n) != 0) {
            changed[static_cast<size_t>(ty) * across + tx] = 1;
            ++count;
            break;
          }
        }
      }
    }
    if (count == 0) {
      small_changes_ = 0;
      return false;
    }
    if (count <= 3 && ++small_changes_ < 4) return false;
    // A translation that no longer belongs to what is below it goes at once.
    const size_t before = blocks_.size();
    blocks_.erase(std::remove_if(blocks_.begin(), blocks_.end(),
                                 [&](const Block& b) {
                                   int all = 0, other = 0;
                                   for (int y = b.place.top / kTile; y <= b.place.bottom / kTile && y < down; ++y) {
                                     for (int x = b.place.left / kTile; x <= b.place.right / kTile && x < across; ++x) {
                                       ++all;
                                       other += changed[static_cast<size_t>(y) * across + x];
                                     }
                                   }
                                   return other * 2 > all;
                                 }),
                  blocks_.end());
    if (blocks_.size() != before) ::InvalidateRect(cover_, nullptr, FALSE);
  }
  small_changes_ = 0;
  last_ = now;
  *out = std::move(now);
  return true;
}

// The ground is the color around the text, and the ink is what differs most from it.
void Live::FindColors(Block* b) const {
  b->ground = RGB(255, 255, 255);
  b->ink = RGB(0, 0, 0);
  const int w = last_.width, h = last_.height;
  if (w < 1 || h < 1) return;
  auto at = [&](int x, int y) {
    const uint8_t* p = &last_.bgra[(static_cast<size_t>(y) * w + x) * 4];
    return RGB(p[2], p[1], p[0]);
  };
  const RECT r = {std::clamp<int>(b->place.left - 2, 0, w - 1), std::clamp<int>(b->place.top - 2, 0, h - 1),
                  std::clamp<int>(b->place.right + 2, 0, w - 1), std::clamp<int>(b->place.bottom + 2, 0, h - 1)};
  struct Sum {
    int n = 0, r = 0, g = 0, b = 0;
  };
  std::vector<Sum> sums(4096);
  auto add = [&](int x, int y) {
    const COLORREF c = at(x, y);
    Sum& s = sums[(GetRValue(c) >> 4) << 8 | (GetGValue(c) >> 4) << 4 | GetBValue(c) >> 4];
    ++s.n;
    s.r += GetRValue(c);
    s.g += GetGValue(c);
    s.b += GetBValue(c);
  };
  for (int x = r.left; x <= r.right; ++x) add(x, r.top), add(x, r.bottom);
  for (int y = r.top; y <= r.bottom; ++y) add(r.left, y), add(r.right, y);
  const Sum& most = *std::max_element(sums.begin(), sums.end(), [](const Sum& x, const Sum& y) { return x.n < y.n; });
  b->ground = RGB(most.r / most.n, most.g / most.n, most.b / most.n);
  int farthest = 0;
  for (int y = r.top; y <= r.bottom; ++y) {
    for (int x = r.left; x <= r.right; ++x) farthest = std::max(farthest, Away(at(x, y), b->ground));
  }
  Sum ink;
  for (int y = r.top; y <= r.bottom; ++y) {
    for (int x = r.left; x <= r.right; ++x) {
      const COLORREF c = at(x, y);
      if (Away(c, b->ground) * 4 < farthest * 3) continue;
      ++ink.n;
      ink.r += GetRValue(c);
      ink.g += GetGValue(c);
      ink.b += GetBValue(c);
    }
  }
  const int light = (GetRValue(b->ground) * 3 + GetGValue(b->ground) * 6 + GetBValue(b->ground)) / 10;
  b->ink = ink.n && farthest > 240 ? RGB(ink.r / ink.n, ink.g / ink.n, ink.b / ink.n)
           : light > 140           ? RGB(0, 0, 0)
                                   : RGB(255, 255, 255);
}

void Live::Show(std::vector<Block> blocks, const std::wstring& text, std::vector<Button> buttons) {
  if (!bar_) return;
  blocks_ = std::move(blocks);
  for (auto& b : blocks_) FindColors(&b);
  text_ = text;
  buttons_ = std::move(buttons);
  Arrange();
  ::InvalidateRect(cover_, nullptr, FALSE);
  ::InvalidateRect(bar_, nullptr, FALSE);
}

// Measures the bar, and puts it below the area, or where there is room.
void Live::Arrange() {
  MONITORINFO m = {};
  m.cbSize = sizeof(m);
  ::GetMonitorInfoW(::MonitorFromRect(&area_, MONITOR_DEFAULTTONEAREST), &m);
  const RECT& screen = m.rcWork;
  HDC dc = ::GetDC(bar_);
  HFONT font = Font(Px(13), FW_SEMIBOLD);
  HGDIOBJ old = ::SelectObject(dc, font);
  int x = Px(kPad + 14);  // Room for the handle.
  for (auto& b : buttons_) {
    SIZE s;
    const std::wstring name = b.menu.empty() ? b.name : b.name + L" \u25be";
    ::GetTextExtentPoint32W(dc, name.c_str(), static_cast<int>(name.size()), &s);
    b.place = {x, Px(6), x + s.cx + Px(18), Px(6 + kRow)};
    x = b.place.right + Px(4);
  }
  int width = x + Px(kPad - 4), height = Px(kRow + 12);
  ::SelectObject(dc, old);
  ::DeleteObject(font);
  text_place_ = {};
  if (!text_.empty()) {
    width = std::max<int>(width, std::clamp<int>(area_.right - area_.left, Px(360), Px(760)));
    font = Font(Px(15), FW_NORMAL, FaceFor(text_));
    old = ::SelectObject(dc, font);
    RECT r = {0, 0, width - 2 * Px(kPad), 0};
    ::DrawTextW(dc, text_.c_str(), -1, &r, kBody | DT_CALCRECT);
    const int tall = std::min<int>(r.bottom, (screen.bottom - screen.top) * 2 / 5);
    text_place_ = {Px(kPad), height, width - Px(kPad), height + tall};
    height += tall + Px(kPad);
    ::SelectObject(dc, old);
    ::DeleteObject(font);
  }
  ::ReleaseDC(bar_, dc);

  RECT now;
  ::GetWindowRect(bar_, &now);
  int left = now.left, top = now.top;
  if (!moved_) {
    left = area_.left;
    top = area_.bottom + Px(8) + height <= screen.bottom ? area_.bottom + Px(8)
          : area_.top - Px(8) - height >= screen.top     ? area_.top - Px(8) - height
                                                         : screen.bottom - height - Px(8);
  }
  left = std::max<int>(screen.left, std::min<int>(left, screen.right - width));
  top = std::max<int>(screen.top, std::min<int>(top, screen.bottom - height));
  ::SetWindowPos(bar_, HWND_TOPMOST, left, top, width, height, SWP_NOACTIVATE | SWP_SHOWWINDOW);
}

void Live::PaintBar(HDC dc) {
  RECT all;
  ::GetClientRect(bar_, &all);
  Fill(dc, all, dark_ ? RGB(18, 33, 29) : RGB(255, 255, 255));
  const COLORREF ink = dark_ ? RGB(232, 243, 240) : RGB(12, 33, 29), accent = dark_ ? RGB(79, 214, 180) : RGB(0, 112, 92);
  // Six dots: the bar can be moved.
  for (int i = 0; i < 6; ++i) {
    const int x = Px(kPad - 1 + i % 2 * 5), y = Px(16 + i / 2 * 5);
    Fill(dc, {x, y, x + Px(2), y + Px(2)}, dark_ ? RGB(151, 176, 169) : RGB(75, 99, 93));
  }
  HFONT font = Font(Px(13), FW_SEMIBOLD);
  HGDIOBJ old = ::SelectObject(dc, font);
  for (const auto& b : buttons_) {
    const bool menu = !b.menu.empty();
    if (menu) Fill(dc, b.place, dark_ ? RGB(27, 58, 51) : RGB(210, 232, 226));
    ::SetTextColor(dc, menu ? ink : accent);
    RECT r = b.place;
    const std::wstring name = menu ? b.name + L" \u25be" : b.name;
    ::DrawTextW(dc, name.c_str(), -1, &r, DT_SINGLELINE | DT_CENTER | DT_VCENTER | DT_NOPREFIX);
  }
  ::SelectObject(dc, old);
  ::DeleteObject(font);
  if (!text_.empty()) {
    font = Font(Px(15), FW_NORMAL, FaceFor(text_));
    old = ::SelectObject(dc, font);
    ::SetTextColor(dc, ink);
    RECT r = text_place_;
    ::DrawTextW(dc, text_.c_str(), -1, &r, kBody | DT_END_ELLIPSIS);
    ::SelectObject(dc, old);
    ::DeleteObject(font);
  }
}

void Live::PaintCover(HDC dc) {
  RECT all;
  ::GetClientRect(cover_, &all);
  Fill(dc, all, kClear);
  HBRUSH line = ::CreateSolidBrush(RGB(0, 160, 130));
  ::FrameRect(dc, &all, line);
  ::DeleteObject(line);
  const int edge = 2, width = all.right - 2 * edge, height = all.bottom - 2 * edge;
  for (const auto& b : blocks_) {
    // How far it may grow to the right without covering a neighbor.
    LONG room = width - 2;
    for (const auto& o : blocks_) {
      if (o.place.left >= b.place.right && o.place.top < b.place.bottom && o.place.bottom > b.place.top) {
        room = std::min<LONG>(room, o.place.left - 6);
      }
    }
    const UINT how = kBody | (b.right_to_left ? DT_RTLREADING | DT_RIGHT : 0);
    const wchar_t* face = FaceFor(b.text);
    RECT r = {};
    HFONT font = nullptr;
    const int start = std::max(b.line, Px(9));
    const int least = std::min(start, std::max(Px(9), start * 6 / 10));
    LONG right = b.place.right;
    for (int size = start;; size -= std::max(1, start / 14)) {
      // First smaller letters, then more room.
      if (size < least) {
        if (right >= room) break;
        right = room;
        size = start;
      }
      if (font) ::DeleteObject(font);
      font = Font(size, FW_NORMAL, face);
      HGDIOBJ old = ::SelectObject(dc, font);
      r = {b.place.left, 0, std::max(right, b.place.left + 24), 0};
      const LONG limit = r.right;
      ::DrawTextW(dc, b.text.c_str(), -1, &r, how | DT_CALCRECT);
      const LONG word = r.left + LongestWord(dc, b.text);
      ::SelectObject(dc, old);
      if (r.right <= limit && (word <= limit || word > room) && r.bottom <= (b.place.bottom - b.place.top) + b.line * 6 / 10) break;
    }
    const LONG tall = r.bottom;
    RECT box = {b.place.left - 2, b.place.top - 2, std::max(b.place.right, r.right) + 3,
                std::max(b.place.bottom + 2, b.place.top + tall)};
    // It stays inside the area.
    if (box.bottom > height) ::OffsetRect(&box, 0, -std::min<LONG>(box.bottom - height, std::max<LONG>(box.top, 0)));
    ::OffsetRect(&box, edge, edge);
    // The color that lets through must not be in a box.
    Fill(dc, box, b.ground == kClear ? RGB(0, 0, 0) : b.ground);
    HGDIOBJ old = ::SelectObject(dc, font);
    ::SetTextColor(dc, b.ink == kClear ? RGB(0, 0, 0) : b.ink);
    RECT text = {box.left + 2, box.top + std::max<LONG>(0, (box.bottom - box.top - tall) / 2), box.right - 1, box.bottom};
    ::DrawTextW(dc, b.text.c_str(), -1, &text, how);
    ::SelectObject(dc, old);
    ::DeleteObject(font);
  }
}

void Live::Press(int button) {
  int item = 0;
  const Button& b = buttons_[button];
  if (!b.menu.empty()) {
    HMENU menu = ::CreatePopupMenu();
    for (size_t i = 0; i < b.menu.size(); ++i) {
      if (b.menu[i].empty()) {
        ::AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
      } else {
        ::AppendMenuW(menu, MF_STRING | (static_cast<int>(i) == b.chosen ? MF_CHECKED : 0), i + 1, b.menu[i].c_str());
      }
    }
    POINT p = {b.place.left, b.place.bottom};
    ::ClientToScreen(bar_, &p);
    HWND before = ::GetForegroundWindow();
    menu_ = true;
    ::SetForegroundWindow(bar_);  // Without it the menu doesn't close on a click elsewhere.
    item = ::TrackPopupMenu(menu, TPM_RETURNCMD | TPM_NONOTIFY, p.x, p.y, 0, bar_, nullptr);
    ::DestroyMenu(menu);
    if (before) ::SetForegroundWindow(before);
    if (!bar_) return;
    // It takes a moment to fade.
    chosen_button_ = item == 0 ? -1 : button;
    chosen_item_ = item - 1;
    ::SetTimer(bar_, kMenuGone, 400, nullptr);
    return;
  }
  ::PostMessageW(owner_, message_, button, item);
}

LRESULT CALLBACK Live::BarProc(HWND w, UINT message, WPARAM wparam, LPARAM lparam) {
  auto* self = Self<Live>(w, message, lparam);
  if (!self || self->bar_ != w) return ::DefWindowProcW(w, message, wparam, lparam);
  const POINT p = {static_cast<short>(LOWORD(lparam)), static_cast<short>(HIWORD(lparam))};
  auto hit = [&](const POINT& at) {
    for (size_t i = 0; i < self->buttons_.size(); ++i) {
      if (::PtInRect(&self->buttons_[i].place, at)) return static_cast<int>(i);
    }
    return -1;
  };
  switch (message) {
    case WM_MOUSEACTIVATE:
      return MA_NOACTIVATE;
    case WM_ERASEBKGND:
      return 1;
    case WM_PAINT:
      PaintTo(w, [self](HDC dc) { self->PaintBar(dc); });
      return 0;
    case WM_NCHITTEST: {
      POINT at = p;
      ::ScreenToClient(w, &at);
      return hit(at) < 0 ? HTCAPTION : HTCLIENT;  // The rest of the bar moves it.
    }
    case WM_SETCURSOR:
      ::SetCursor(::LoadCursorW(nullptr, LOWORD(lparam) == HTCLIENT ? IDC_HAND : IDC_SIZEALL));
      return TRUE;
    case WM_ENTERSIZEMOVE:  // An update during the move must not put it back.
      self->moved_ = true;
      return 0;
    case WM_TIMER:
      if (wparam != kMenuGone) break;
      ::KillTimer(w, kMenuGone);
      self->menu_ = false;
      if (self->chosen_button_ >= 0) ::PostMessageW(self->owner_, self->message_, self->chosen_button_, self->chosen_item_);
      return 0;
    case WM_DPICHANGED:
      self->dpi_ = HIWORD(wparam);
      self->Arrange();
      ::InvalidateRect(w, nullptr, FALSE);
      return 0;
    case WM_LBUTTONUP:
      if (const int i = hit(p); i >= 0) self->Press(i);
      return 0;
  }
  return ::DefWindowProcW(w, message, wparam, lparam);
}

LRESULT CALLBACK Live::CoverProc(HWND w, UINT message, WPARAM wparam, LPARAM lparam) {
  auto* self = Self<Live>(w, message, lparam);
  if (!self || self->cover_ != w) return ::DefWindowProcW(w, message, wparam, lparam);
  if (message == WM_ERASEBKGND) return 1;
  if (message == WM_PAINT) {
    PaintTo(w, [self](HDC dc) { self->PaintCover(dc); });
    return 0;
  }
  return ::DefWindowProcW(w, message, wparam, lparam);
}
