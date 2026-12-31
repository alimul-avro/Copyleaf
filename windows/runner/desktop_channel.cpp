#include "desktop_channel.h"

#include <commdlg.h>
#include <dwmapi.h>
#include <mmsystem.h>
#include <shellapi.h>
#include <windowsx.h>

#include <algorithm>
#include <string>
#include <utility>

#include "clip_native.h"
#include "ocr.h"
#include "resource.h"

namespace {
constexpr UINT kTrayMessage = WM_APP + 1;
constexpr UINT_PTR kClipboardTimer = 101;
constexpr UINT_PTR kUncloakTimer = 102;
constexpr UINT_PTR kSoundTimer = 103;
constexpr UINT kSoundLimit = 4000;  // Milliseconds. A whole song would never end.
constexpr UINT kTrayId = 1;
constexpr DWORD kCloak = 13;    // DWMWA_CLOAK
constexpr DWORD kDarkBar = 20;  // DWMWA_USE_IMMERSIVE_DARK_MODE
constexpr DWORD kCorners = 33;  // DWMWA_WINDOW_CORNER_PREFERENCE
enum { kMenuOpen = 1, kMenuPause, kMenuQuit };

using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;

template <typename T>
T Arg(const EncodableMap& m, const char* name, T fallback) {
  auto i = m.find(EncodableValue(name));
  if (i == m.end()) return fallback;
  const T* v = std::get_if<T>(&i->second);
  return v ? *v : fallback;
}

void SetDwm(HWND w, DWORD attribute, DWORD value) {
  ::DwmSetWindowAttribute(w, attribute, &value, sizeof(value));
}

// Windows 11 opens its Snipping Tool with Print Screen, unless the person turned that off.
// RegisterHotKey still reports success then, but the key never arrives.
bool SnippingToolHasPrintScreen() {
  DWORD on = 0, size = sizeof(on);
  if (::RegGetValueW(HKEY_CURRENT_USER, L"Control Panel\\Keyboard",
                     L"PrintScreenKeyForSnippingEnabled", RRF_RT_REG_DWORD,
                     nullptr, &on, &size) == ERROR_SUCCESS) {
    return on != 0;
  }
  wchar_t build[16] = L"";
  size = sizeof(build);
  ::RegGetValueW(HKEY_LOCAL_MACHINE,
                 L"SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion",
                 L"CurrentBuildNumber", RRF_RT_REG_SZ, nullptr, build, &size);
  return ::_wtoi(build) >= 22621;
}

void StopSound() {
  ::PlaySoundW(nullptr, nullptr, 0);
  ::mciSendStringW(L"close copyleaf_sound", nullptr, 0, nullptr);
}

bool PlaySoundFile(const std::wstring& path) {
  StopSound();
  if (path.find(L'"') != std::wstring::npos) return false;
  const size_t dot = path.rfind(L'.');
  const std::wstring ending = dot == std::wstring::npos ? L"" : path.substr(dot);
  if (::_wcsicmp(ending.c_str(), L".wav") == 0) {
    return ::PlaySoundW(path.c_str(), nullptr,
                        SND_FILENAME | SND_ASYNC | SND_NODEFAULT) != FALSE;
  }
  const std::wstring open =
      L"open \"" + path + L"\" type mpegvideo alias copyleaf_sound";
  return ::mciSendStringW(open.c_str(), nullptr, 0, nullptr) == 0 &&
         ::mciSendStringW(L"play copyleaf_sound", nullptr, 0, nullptr) == 0;
}

std::wstring PickSoundFile(HWND owner) {
  wchar_t path[1024] = L"";
  OPENFILENAMEW o = {};
  o.lStructSize = sizeof(o);
  o.hwndOwner = owner;
  o.lpstrFilter = L"Sounds (*.wav, *.mp3, *.wma, *.m4a)\0*.wav;*.mp3;*.wma;*.m4a\0";
  o.lpstrFile = path;
  o.nMaxFile = 1024;
  o.Flags = OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR |
            OFN_HIDEREADONLY;
  return ::GetOpenFileNameW(&o) ? path : L"";
}
}  // namespace

HWND DesktopChannel::last_target_ = nullptr;
HWND DesktopChannel::own_window_ = nullptr;
ULONGLONG DesktopChannel::yield_until_ = 0;

UINT DesktopChannel::ShowMessage() {
  static const UINT m = ::RegisterWindowMessageW(L"CopyleafShowWindow");
  return m;
}

DesktopChannel::DesktopChannel(HWND window, flutter::FlutterEngine* engine)
    : window_(window),
      engine_(engine),
      taskbar_created_(::RegisterWindowMessageW(L"TaskbarCreated")) {
  channel_ = std::make_unique<flutter::MethodChannel<Value>>(
      engine->messenger(), "copyleaf/native",
      &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    Handle(call, std::move(result));
  });
  ::AddClipboardFormatListener(window_);
  // Remembers which window to paste into.
  hook_ = ::SetWinEventHook(EVENT_SYSTEM_FOREGROUND, EVENT_SYSTEM_FOREGROUND,
                            nullptr, OnForeground, 0, 0,
                            WINEVENT_OUTOFCONTEXT | WINEVENT_SKIPOWNPROCESS);
  own_window_ = window_;
  cbt_hook_ = ::SetWindowsHookExW(WH_CBT, OnCbt, nullptr,
                                  ::GetCurrentThreadId());
  AddTrayIcon();
}

DesktopChannel::~DesktopChannel() {
  channel_->SetMethodCallHandler(nullptr);
  ::RemoveClipboardFormatListener(window_);
  if (hook_) ::UnhookWinEvent(hook_);
  if (cbt_hook_) ::UnhookWindowsHookEx(cbt_hook_);
  own_window_ = nullptr;
  for (int id : hotkeys_) ::UnregisterHotKey(window_, id);
  NOTIFYICONDATAW n = {};
  n.cbSize = sizeof(n);
  n.hWnd = window_;
  n.uID = kTrayId;
  ::Shell_NotifyIconW(NIM_DELETE, &n);
}

void CALLBACK DesktopChannel::OnForeground(HWINEVENTHOOK, DWORD, HWND hwnd,
                                           LONG, LONG, DWORD, DWORD) {
  wchar_t name[64] = L"";
  ::GetClassNameW(hwnd, name, 64);
  const std::wstring c = name;
  // The taskbar and the task switcher are never where the person was typing.
  if (c == L"Shell_TrayWnd" || c == L"NotifyIconOverflowWindow" ||
      c == L"MultitaskingViewFrame" || c == L"XamlExplorerHostIslandWindow" ||
      c == L"TopLevelWindowForOverflowXamlIsland") {
    return;
  }
  if (::IsWindowVisible(hwnd)) last_target_ = hwnd;
}

void DesktopChannel::YieldFocus() { yield_until_ = ::GetTickCount64() + 500; }

// When a popup closes, Flutter focuses the main screen again and calls SetFocus. That
// would bring this window back in front of the one that a clip was just pasted into.
LRESULT CALLBACK DesktopChannel::OnCbt(int code, WPARAM wparam, LPARAM lparam) {
  if ((code == HCBT_ACTIVATE || code == HCBT_SETFOCUS) &&
      ::GetTickCount64() < yield_until_) {
    HWND w = reinterpret_cast<HWND>(wparam);
    if (code == HCBT_ACTIVATE &&
        reinterpret_cast<CBTACTIVATESTRUCT*>(lparam)->fMouse) {
      yield_until_ = 0;  // The person clicked it.
    } else if (w == own_window_ || ::IsChild(own_window_, w)) {
      return 1;
    }
  }
  return ::CallNextHookEx(nullptr, code, wparam, lparam);
}

HWND DesktopChannel::PasteTarget() const {
  return ::IsWindow(last_target_) ? last_target_ : nullptr;
}

void DesktopChannel::Send(const char* method, Value value) {
  channel_->InvokeMethod(method, std::make_unique<Value>(std::move(value)));
}

std::optional<LRESULT> DesktopChannel::HandleMessage(UINT message,
                                                     WPARAM wparam,
                                                     LPARAM lparam) {
  if (message == taskbar_created_) {
    AddTrayIcon();
    return 0;
  }
  if (message == ShowMessage()) {
    ShowMain();
    return 0;
  }
  switch (message) {
    case WM_CLIPBOARDUPDATE:
      // Programs write several formats one after another. Wait until they finish.
      ::SetTimer(window_, kClipboardTimer, 60, nullptr);
      return 0;
    case WM_TIMER:
      if (wparam == kClipboardTimer) {
        ::KillTimer(window_, kClipboardTimer);
        if (!paused_ && ::GetClipboardSequenceNumber() != own_sequence_) {
          Send("clipboardChanged");
        }
        return 0;
      }
      if (wparam == kSoundTimer) {
        ::KillTimer(window_, kSoundTimer);
        StopSound();
        return 0;
      }
      if (wparam == kUncloakTimer) {
        ::KillTimer(window_, kUncloakTimer);
        SetDwm(window_, kCloak, FALSE);
        return 0;
      }
      break;
    case WM_HOTKEY: {
      HWND front = ::GetForegroundWindow();
      if (front && front != window_) last_target_ = front;
      Send("hotkey", Value(static_cast<int>(wparam)));
      return 0;
    }
    case WM_DPICHANGED:
      // The popup and the overlay already have the size they need.
      if (shape_ != Shape::kMain) return 0;
      break;
    case WM_ACTIVATE:
      if (LOWORD(wparam) == WA_INACTIVE && shape_ == Shape::kPopup) {
        Send("popupLost");
      }
      break;
    case WM_CLOSE:
      if (quitting_) break;
      if (shape_ == Shape::kMain) {
        ::ShowWindow(window_, SW_HIDE);
      } else {
        Send("popupLost");
      }
      return 0;
    case kTrayMessage:
      if (LOWORD(lparam) == WM_LBUTTONUP) {
        ShowMain();
      } else if (LOWORD(lparam) == WM_RBUTTONUP) {
        TrayMenu();
      }
      return 0;
  }
  return std::nullopt;
}

void DesktopChannel::AddTrayIcon() {
  NOTIFYICONDATAW n = {};
  n.cbSize = sizeof(n);
  n.hWnd = window_;
  n.uID = kTrayId;
  n.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  n.uCallbackMessage = kTrayMessage;
  n.hIcon = static_cast<HICON>(::LoadImageW(
      ::GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON,
      ::GetSystemMetrics(SM_CXSMICON), ::GetSystemMetrics(SM_CYSMICON),
      LR_SHARED));
  ::wcscpy_s(n.szTip, L"Copyleaf");
  ::Shell_NotifyIconW(NIM_ADD, &n);
}

void DesktopChannel::TrayMenu() {
  HMENU menu = ::CreatePopupMenu();
  ::AppendMenuW(menu, MF_STRING, kMenuOpen, L"Open Copyleaf");
  ::AppendMenuW(menu, MF_STRING | (paused_ ? MF_CHECKED : 0), kMenuPause,
                L"Pause saving");
  ::AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  ::AppendMenuW(menu, MF_STRING, kMenuQuit, L"Quit");
  ::SetMenuDefaultItem(menu, kMenuOpen, FALSE);
  POINT p;
  ::GetCursorPos(&p);
  ::SetForegroundWindow(window_);  // So that a click elsewhere closes the menu.
  const int id = ::TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON, p.x,
                                  p.y, 0, window_, nullptr);
  ::DestroyMenu(menu);
  if (id == kMenuOpen) {
    ShowMain();
  } else if (id == kMenuPause) {
    paused_ = !paused_;
    Send("paused", Value(paused_));
  } else if (id == kMenuQuit) {
    quitting_ = true;
    ::DestroyWindow(window_);
  }
}

void DesktopChannel::ShowMain() {
  yield_until_ = 0;
  if (shape_ != Shape::kMain) {
    Send("popupLost");
    Restore(true);
  }
  ::ShowWindow(window_, ::IsIconic(window_) ? SW_RESTORE : SW_SHOW);
  ::SetForegroundWindow(window_);
}

void DesktopChannel::Reshape(Shape shape, const RECT& r) {
  if (shape_ == Shape::kMain) {
    placement_.length = sizeof(placement_);
    ::GetWindowPlacement(window_, &placement_);
    was_visible_ = ::IsWindowVisible(window_) && !::IsIconic(window_);
    style_ = ::GetWindowLongPtrW(window_, GWL_STYLE);
    ex_style_ = ::GetWindowLongPtrW(window_, GWL_EXSTYLE);
  }
  shape_ = shape;
  yield_until_ = 0;
  // Hidden from view, but still drawing, until the first frame in the new size is ready.
  SetDwm(window_, kCloak, TRUE);
  if (::IsIconic(window_)) ::ShowWindow(window_, SW_SHOWNOACTIVATE);
  ::SetWindowLongPtrW(window_, GWL_STYLE,
                      WS_POPUP | (style_ & WS_CLIPCHILDREN) | WS_VISIBLE);
  ::SetWindowLongPtrW(window_, GWL_EXSTYLE,
                      (ex_style_ & ~WS_EX_APPWINDOW) | WS_EX_TOOLWINDOW);
  SetDwm(window_, kCorners, shape == Shape::kPopup ? 2 : 1);
  ::SetWindowPos(window_, HWND_TOPMOST, r.left, r.top, r.right - r.left,
                 r.bottom - r.top, SWP_FRAMECHANGED | SWP_SHOWWINDOW);
  ::SetForegroundWindow(window_);
  ::SetTimer(window_, kUncloakTimer, 90, nullptr);
}

void DesktopChannel::ShowPopup(int width, int height) {
  POINT p;
  ::GetCursorPos(&p);
  // The text caret is a better place than the mouse, when the program reports one.
  HWND front = PasteTarget();
  GUITHREADINFO info = {};
  info.cbSize = sizeof(info);
  if (front &&
      ::GetGUIThreadInfo(::GetWindowThreadProcessId(front, nullptr), &info) &&
      info.hwndCaret && info.rcCaret.bottom > 0) {
    POINT c = {info.rcCaret.left, info.rcCaret.bottom + 4};
    if (::ClientToScreen(info.hwndCaret, &c)) p = c;
  }
  MONITORINFO m = {};
  m.cbSize = sizeof(m);
  HMONITOR monitor = ::MonitorFromPoint(p, MONITOR_DEFAULTTONEAREST);
  ::GetMonitorInfoW(monitor, &m);
  const UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
  const int w = ::MulDiv(width, dpi, 96), h = ::MulDiv(height, dpi, 96);
  RECT r;
  r.left = std::max(m.rcWork.left, std::min<LONG>(p.x, m.rcWork.right - w - 8));
  r.top = std::max(m.rcWork.top, std::min<LONG>(p.y, m.rcWork.bottom - h - 8));
  r.right = r.left + w;
  r.bottom = r.top + h;
  Reshape(Shape::kPopup, r);
}

void DesktopChannel::ShowOverlay(const RECT& area) {
  Reshape(Shape::kOverlay, area);
}

void DesktopChannel::Restore(bool show) {
  if (shape_ == Shape::kMain) return;
  shape_ = Shape::kMain;
  if (!show) YieldFocus();
  ::KillTimer(window_, kUncloakTimer);
  ::ShowWindow(window_, SW_HIDE);
  ::SetWindowLongPtrW(window_, GWL_STYLE, style_ & ~WS_VISIBLE);
  ::SetWindowLongPtrW(window_, GWL_EXSTYLE, ex_style_);
  SetDwm(window_, kCorners, 0);
  ::SetWindowPos(window_, HWND_NOTOPMOST, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_FRAMECHANGED);
  const UINT command = placement_.showCmd;
  placement_.showCmd = SW_HIDE;
  ::SetWindowPlacement(window_, &placement_);
  SetDwm(window_, kCloak, FALSE);
  if (show || was_visible_) {
    ::ShowWindow(window_, command == SW_SHOWMAXIMIZED ? SW_SHOWMAXIMIZED
                 : show                               ? SW_SHOW
                                                      : SW_SHOWNOACTIVATE);
  }
}

void DesktopChannel::SetHotkeys(const EncodableList& keys, Result* result) {
  for (int id : hotkeys_) ::UnregisterHotKey(window_, id);
  hotkeys_.clear();
  EncodableList failed;
  for (const auto& k : keys) {
    const auto& m = std::get<EncodableMap>(k);
    const int id = Arg<int>(m, "id", 0);
    const int mods = Arg<int>(m, "mods", 0), key = Arg<int>(m, "key", 0);
    const bool taken =
        key == VK_SNAPSHOT && mods == 0 && SnippingToolHasPrintScreen();
    if (!taken && ::RegisterHotKey(window_, id, mods | MOD_NOREPEAT, key)) {
      hotkeys_.push_back(id);
    } else {
      failed.push_back(EncodableValue(id));
    }
  }
  result->Success(EncodableValue(failed));
}

void DesktopChannel::Handle(const flutter::MethodCall<Value>& call,
                            std::unique_ptr<Result> result) {
  const std::string& name = call.method_name();
  const Value none;
  const Value& arg = call.arguments() ? *call.arguments() : none;
  const auto* map = std::get_if<EncodableMap>(&arg);
  const auto* bytes = std::get_if<std::vector<uint8_t>>(&arg);
  const auto* text = std::get_if<std::string>(&arg);
  const auto* flag = std::get_if<bool>(&arg);

  if (name == "readClipboard") {
    clip::Formats f;
    const clip::ReadResult r = clip::Read(window_, &f);
    if (r == clip::ReadResult::kBusy) {
      return result->Error("busy", "The clipboard is in use.");
    }
    EncodableMap out;
    for (auto& [key, data] : f) out[Value(key)] = Value(std::move(data));
    return result->Success(Value(out));
  }
  if (name == "writeClipboard" && map) {
    clip::Formats f;
    for (const auto& [key, data] : *map) {
      f[std::get<std::string>(key)] = std::get<std::vector<uint8_t>>(data);
    }
    const bool ok = clip::Write(window_, f);
    own_sequence_ = ::GetClipboardSequenceNumber();
    return result->Success(Value(ok));
  }
  if (name == "paste") {
    HWND target = PasteTarget();
    if (shape_ == Shape::kMain) {
      YieldFocus();
      ::ShowWindow(window_, SW_HIDE);
    } else {
      Restore(false);
    }
    return result->Success(Value(target && clip::PasteInto(target)));
  }
  if (name == "setHotkeys") {
    if (const auto* list = std::get_if<EncodableList>(&arg)) {
      return SetHotkeys(*list, result.get());
    }
  }
  if (name == "showPopup" && map) {
    ShowPopup(Arg<int>(*map, "width", 400), Arg<int>(*map, "height", 560));
    return result->Success();
  }
  if (name == "showMain") {
    ShowMain();
    return result->Success();
  }
  if (name == "closePopup") {
    Restore(false);
    return result->Success();
  }
  if (name == "capture") {
    const bool visible = ::IsWindowVisible(window_) != 0;
    if (visible) {
      SetDwm(window_, kCloak, TRUE);
      ::DwmFlush();
      ::Sleep(60);  // Let the screen repaint what was behind the window.
    }
    RECT area;
    clip::Bytes png;
    const bool ok = clip::CaptureScreen(&area, &png);
    if (!ok) {
      if (visible) SetDwm(window_, kCloak, FALSE);
      return result->Error("capture", "The screen can't be captured.");
    }
    return result->Success(Value(EncodableMap{
        {Value("png"), Value(std::move(png))},
        {Value("left"), Value(static_cast<int>(area.left))},
        {Value("top"), Value(static_cast<int>(area.top))},
        {Value("width"), Value(static_cast<int>(area.right - area.left))},
        {Value("height"), Value(static_cast<int>(area.bottom - area.top))},
    }));
  }
  if (name == "captureWindow") {
    clip::Bytes png;
    HWND front = ::GetForegroundWindow();
    if (!front || !clip::CaptureWindow(front, &png)) {
      return result->Error("capture", "This window can't be captured.");
    }
    return result->Success(Value(std::move(png)));
  }
  if (name == "showOverlay" && map) {
    RECT r;
    r.left = Arg<int>(*map, "left", 0);
    r.top = Arg<int>(*map, "top", 0);
    r.right = r.left + Arg<int>(*map, "width", 0);
    r.bottom = r.top + Arg<int>(*map, "height", 0);
    ShowOverlay(r);
    return result->Success();
  }
  if ((name == "wrapKey" || name == "unwrapKey") && bytes) {
    clip::Bytes out;
    const bool ok = name == "wrapKey" ? clip::Protect(*bytes, &out)
                                      : clip::Unprotect(*bytes, &out);
    if (!ok) return result->Error("key", "Windows can't open the key.");
    return result->Success(Value(std::move(out)));
  }
  if (name == "recognizeText" && bytes) {
    // Runs on a worker thread and answers on this one.
    std::shared_ptr<Result> shared = std::move(result);
    ocr::Recognize(*bytes, [shared](bool ok, const std::string& s) {
      if (ok) {
        shared->Success(Value(s));
      } else {
        shared->Error("ocr", s);
      }
    });
    return;
  }
  if (name == "speak" && text) {
    clip::Speak(clip::Widen(*text));
    return result->Success();
  }
  if (name == "stopSpeaking") {
    clip::StopSpeaking();
    return result->Success();
  }
  if (name == "playSound" && map) {
    const auto path = Arg<std::string>(*map, "path", "");
    if (!PlaySoundFile(clip::Widen(path))) {
      return result->Error("sound", "This sound can't be played.");
    }
    ::SetTimer(window_, kSoundTimer, kSoundLimit, nullptr);
    return result->Success();
  }
  if (name == "pickSound") {
    const std::wstring path = PickSoundFile(window_);
    if (path.empty()) return result->Success();
    const size_t cut = path.find_last_of(L"\\/");
    return result->Success(Value(EncodableMap{
        {Value("path"), Value(clip::Narrow(path))},
        {Value("name"), Value(clip::Narrow(path.substr(cut + 1)))},
    }));
  }
  if (name == "openFile" && text) {
    const auto r = reinterpret_cast<INT_PTR>(
        ::ShellExecuteW(window_, L"open", clip::Widen(*text).c_str(), nullptr,
                        nullptr, SW_SHOWNORMAL));
    return result->Success(Value(r > 32));
  }
  if (name == "setAutostart" && flag) {
    return result->Success(Value(clip::SetAutostart(*flag)));
  }
  if (name == "autostart") return result->Success(Value(clip::Autostart()));
  if (name == "setPaused" && flag) {
    paused_ = *flag;
    return result->Success();
  }
  if (name == "setDark" && flag) {
    SetDwm(window_, kDarkBar, *flag);
    return result->Success();
  }
  result->NotImplemented();
}
