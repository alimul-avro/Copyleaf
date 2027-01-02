#include "desktop_channel.h"

#include <commdlg.h>
#include <dwmapi.h>
#include <mmsystem.h>
#include <shellapi.h>
#include <shlobj.h>
#include <windowsx.h>

#include <algorithm>
#include <string>
#include <utility>

#include "clip_native.h"
#include "ocr.h"
#include "resource.h"
#include "updater.h"
#include "video.h"
#include "worker.h"

namespace {
constexpr UINT kTrayMessage = WM_APP + 1;
constexpr UINT kRecorded = WM_APP + 2;
constexpr UINT kBubbleClick = WM_APP + 3;
constexpr UINT kDragOut = WM_APP + 4;
constexpr UINT kLivePress = WM_APP + 60;
constexpr UINT_PTR kClipboardTimer = 101;
constexpr UINT_PTR kUncloakTimer = 102;
constexpr UINT_PTR kSoundTimer = 103;
constexpr UINT kSoundLimit = 4000;  // Milliseconds. A whole song would never end.
constexpr UINT kTrayId = 1;
constexpr DWORD kCloak = 13;    // DWMWA_CLOAK
constexpr DWORD kDarkBar = 20;  // DWMWA_USE_IMMERSIVE_DARK_MODE
constexpr DWORD kCorners = 33;  // DWMWA_WINDOW_CORNER_PREFERENCE
enum { kMenuOpen = 1, kMenuPause, kMenuQuit, kMenuStop };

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

// `filters` has pairs of a name and an ending, such as "PNG picture" and "png".
std::wstring PickSavePath(HWND owner, const std::string& name,
                          const EncodableList& filters) {
  std::wstring filter, first;
  for (size_t i = 0; i + 1 < filters.size(); i += 2) {
    const auto* label = std::get_if<std::string>(&filters[i]);
    const auto* ending = std::get_if<std::string>(&filters[i + 1]);
    if (!label || !ending) return L"";
    const std::wstring e = clip::Widen(*ending);
    if (first.empty()) first = e;
    filter += clip::Widen(*label) + L" (*." + e + L")" + L'\0' + L"*." + e + L'\0';
  }
  filter += L'\0';
  wchar_t path[1024] = L"";
  ::wcsncpy_s(path, clip::Widen(name).c_str(), _TRUNCATE);
  OPENFILENAMEW o = {};
  o.lStructSize = sizeof(o);
  o.hwndOwner = owner;
  o.lpstrFilter = filters.empty() ? nullptr : filter.c_str();
  o.lpstrDefExt = first.empty() ? nullptr : first.c_str();
  o.lpstrFile = path;
  o.nMaxFile = 1024;
  o.Flags = OFN_OVERWRITEPROMPT | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR |
            OFN_HIDEREADONLY;
  return ::GetSaveFileNameW(&o) ? path : L"";
}

std::wstring PickFolder(HWND owner, const std::wstring& start) {
  std::wstring out;
  IFileOpenDialog* d = nullptr;
  if (FAILED(::CoCreateInstance(CLSID_FileOpenDialog, nullptr,
                                CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&d)))) {
    return out;
  }
  DWORD options = 0;
  d->GetOptions(&options);
  d->SetOptions(options | FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM);
  IShellItem* item = nullptr;
  if (!start.empty() && SUCCEEDED(::SHCreateItemFromParsingName(
                            start.c_str(), nullptr, IID_PPV_ARGS(&item)))) {
    d->SetFolder(item);
    item->Release();
    item = nullptr;
  }
  if (SUCCEEDED(d->Show(owner)) && SUCCEEDED(d->GetResult(&item))) {
    wchar_t* path = nullptr;
    if (SUCCEEDED(item->GetDisplayName(SIGDN_FILESYSPATH, &path))) {
      out = path;
      ::CoTaskMemFree(path);
    }
    item->Release();
  }
  d->Release();
  return out;
}

std::string KnownFolder(REFKNOWNFOLDERID id) {
  wchar_t* path = nullptr;
  std::string out;
  if (SUCCEEDED(::SHGetKnownFolderPath(id, 0, nullptr, &path))) {
    out = clip::Narrow(path);
  }
  ::CoTaskMemFree(path);
  return out;
}

// Makes a PNG file on another thread and answers with it.
void AnswerPng(std::shared_ptr<clip::Pixels> pixels,
               std::unique_ptr<flutter::MethodResult<EncodableValue>> result,
               bool in_map) {
  std::shared_ptr<flutter::MethodResult<EncodableValue>> answer = std::move(result);
  auto png = std::make_shared<clip::Bytes>();
  auto ok = std::make_shared<bool>(false);
  RunLater([pixels, png, ok] { *ok = clip::EncodePng(*pixels, png.get()); },
           [answer, png, ok, in_map] {
             if (!*ok) return answer->Error("capture", "This picture can't be saved.");
             EncodableValue v(std::move(*png));
             if (in_map) v = EncodableValue(EncodableMap{{EncodableValue("png"), v}});
             answer->Success(v);
           });
}

// Opens the folder of a file with the file selected.
bool ShowInFolder(const std::wstring& path) {
  PIDLIST_ABSOLUTE id = ::ILCreateFromPathW(path.c_str());
  if (!id) return false;
  const bool ok = SUCCEEDED(::SHOpenFolderAndSelectItems(id, 0, nullptr, 0));
  ::ILFree(id);
  return ok;
}
// Many programs hand over the content only when it is read. When such a program is busy,
// reading would keep the clipboard shut for up to 30 seconds, and its own copy fails.
bool OwnerAnswers(HWND self) {
  HWND owner = ::GetClipboardOwner();
  DWORD_PTR r;
  return !owner || owner == self ||
         ::SendMessageTimeoutW(owner, WM_NULL, 0, 0, SMTO_ABORTIFHUNG | SMTO_BLOCK, 20, &r) ||
         ::GetLastError() != ERROR_TIMEOUT;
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
  TakeDrops();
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
  drops_.Stop();
  controls_.Hide();
  recorder_.Finish();  // Completes the video file.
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

void DesktopChannel::TakeDrops() {
  drops_.Start(window_, [this](const drag::Event& e) {
    using Kind = drag::Event::Kind;
    Send("drag", Value(EncodableMap{
                     {Value("kind"), Value(e.kind == Kind::kOver   ? "over"
                                           : e.kind == Kind::kDrop ? "drop"
                                                                   : "leave")},
                     {Value("x"), Value(static_cast<int>(e.at.x))},
                     {Value("y"), Value(static_cast<int>(e.at.y))},
                     {Value("shift"), Value(e.shift)},
                     {Value("paths"), Value(clip::Narrow(e.paths))},
                 }));
  });
}

void DesktopChannel::DragOut() {
  const std::wstring paths = std::move(dragged_);
  dragged_.clear();
  if (paths.empty() || !(::GetAsyncKeyState(VK_LBUTTON) & 0x8000)) return;
  // Flutter would wait for the button forever, because Windows takes the mouse now. Outside of
  // the window, its own drag ends without a target.
  HWND view = ::GetWindow(window_, GW_CHILD);
  ::SendMessageW(view, WM_LBUTTONUP, 0, MAKELPARAM(-100, -100));
  ::ReleaseCapture();
  drag::Out(window_, paths);
  Send("dragEnded");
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
      clipboard_waits_ = 0;
      ::SetTimer(window_, kClipboardTimer, 60, nullptr);
      return 0;
    case WM_TIMER:
      if (wparam == kClipboardTimer) {
        ::KillTimer(window_, kClipboardTimer);
        if (!OwnerAnswers(window_)) {
          ::SetTimer(window_, kClipboardTimer, ++clipboard_waits_ < 20 ? 60 : 500, nullptr);
          return 0;
        }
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
      if (LOWORD(wparam) == WA_INACTIVE && shape_ == Shape::kPopup && !taking_) {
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
    case kDragOut:
      DragOut();
      return 0;
    case kRecorded:
      Recorded(wparam);
      return 0;
    case kLivePress:
      Send("live", Value(EncodableList{Value(static_cast<int>(wparam)), Value(static_cast<int>(lparam))}));
      return 0;
    case kBubbleClick:
      if (notified_.empty() || !ShowInFolder(notified_)) ShowMain();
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
  if (recorder_.running()) {
    ::AppendMenuW(menu, MF_STRING, kMenuStop, L"Stop recording");
  }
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
  } else if (id == kMenuStop) {
    recorder_.Stop();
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

namespace {
// Windows keeps the keyboard with the program that got the last key, which is the one in front
// when a shortcut was pressed there. Esc would go to it, and a click elsewhere wouldn't count.
void TakeKeyboard(HWND window) {
  ::SetForegroundWindow(window);
  HWND front = ::GetForegroundWindow();
  if (front == window || !front || ::IsHungAppWindow(front)) return;
  const DWORD theirs = ::GetWindowThreadProcessId(front, nullptr), ours = ::GetCurrentThreadId();
  if (theirs == ours || !::AttachThreadInput(ours, theirs, TRUE)) return;
  ::BringWindowToTop(window);
  ::SetForegroundWindow(window);
  ::AttachThreadInput(ours, theirs, FALSE);
}
}  // namespace
void DesktopChannel::Reshape(Shape shape, const RECT& r) {
  if (shape_ == Shape::kMain) {
    placement_.length = sizeof(placement_);
    ::GetWindowPlacement(window_, &placement_);
    was_visible_ = ::IsWindowVisible(window_) && !::IsIconic(window_);
    above_ = ::GetForegroundWindow();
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
  taking_ = true;  // Joining the input of both programs looks like a loss of it.
  TakeKeyboard(window_);
  taking_ = false;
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
  shot_.reset();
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
  // Back to its place behind the window that the person works in.
  if (!show && was_visible_ && above_ != window_ && ::IsWindow(above_) &&
      !(::GetWindowLongPtrW(above_, GWL_EXSTYLE) & WS_EX_TOPMOST)) {
    ::SetWindowPos(window_, above_, 0, 0, 0, 0,
                   SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
  }
}

HWND DesktopChannel::StepAside() {
  HWND target = PasteTarget();
  YieldFocus();
  ::ShowWindow(window_, SW_HIDE);
  if (target) {
    if (::IsIconic(target)) ::ShowWindow(target, SW_RESTORE);
    ::SetForegroundWindow(target);
  }
  ::DwmFlush();
  ::Sleep(200);  // Let the other window finish drawing.
  return target;
}

bool DesktopChannel::Record(const EncodableMap& what) {
  if (recorder_.running()) return false;
  const auto kind = Arg<std::string>(what, "kind", "");
  const auto path = clip::Widen(Arg<std::string>(what, "path", ""));
  HWND front = Arg<bool>(what, "aside", false) ? StepAside() : ::GetForegroundWindow();
  RECT area = {};
  HWND follow = nullptr;
  if (kind == "window") {
    follow = front ? ::GetAncestor(front, GA_ROOT) : nullptr;
    if (!follow || ::IsIconic(follow) || !rec::FrameOf(follow, &area)) return false;
  } else if (kind == "screen") {
    // The screen that the person is using.
    POINT p;
    ::GetCursorPos(&p);
    MONITORINFO m = {};
    m.cbSize = sizeof(m);
    ::GetMonitorInfoW(::MonitorFromPoint(p, MONITOR_DEFAULTTONEAREST), &m);
    area = m.rcMonitor;
  } else {
    area.left = Arg<int>(what, "left", 0);
    area.top = Arg<int>(what, "top", 0);
    area.right = area.left + Arg<int>(what, "width", 0);
    area.bottom = area.top + Arg<int>(what, "height", 0);
  }
  if (!recorder_.Start(window_, kRecorded, area, follow, path)) return false;
  controls_.Show(&recorder_, kind != "screen");
  return true;
}

void DesktopChannel::Recorded(WPARAM outcome) {
  controls_.Hide();
  const std::wstring& path = recorder_.path();
  Send("recorded", Value(EncodableMap{
                       {Value("path"), Value(clip::Narrow(path))},
                       {Value("saved"), Value(outcome != rec::kFailed)},
                       {Value("whole"), Value(outcome == rec::kSaved)},
                   }));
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

// Blocks are [left, top, width, height, line, right to left, text], and buttons are
// [name, chosen, menu...].
void DesktopChannel::ShowLive(const EncodableMap& what) {
  std::vector<Live::Block> blocks;
  for (const auto& v : Arg<EncodableList>(what, "blocks", {})) {
    const auto& b = std::get<EncodableList>(v);
    auto n = [&b](int i) { return std::get<int>(b[i]); };
    blocks.push_back({{n(0), n(1), n(0) + n(2), n(1) + n(3)},
                      n(4),
                      clip::Widen(std::get<std::string>(b[6])),
                      std::get<bool>(b[5]),
                      0,
                      0});
  }
  std::vector<Live::Button> buttons;
  for (const auto& v : Arg<EncodableList>(what, "buttons", {})) {
    const auto& b = std::get<EncodableList>(v);
    Live::Button out;
    out.name = clip::Widen(std::get<std::string>(b[0]));
    out.chosen = std::get<int>(b[1]);
    for (size_t i = 2; i < b.size(); ++i) out.menu.push_back(clip::Widen(std::get<std::string>(b[i])));
    buttons.push_back(std::move(out));
  }
  live_.Show(std::move(blocks), clip::Widen(Arg<std::string>(what, "text", "")), std::move(buttons));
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
    auto raw = std::make_shared<clip::Pixels>();
    const clip::ReadResult r = clip::Read(window_, &f, raw.get());
    if (r == clip::ReadResult::kBusy) {
      // Another program holds it. The copy isn't lost: look again for up to 30 seconds.
      if (++clipboard_waits_ < 80) ::SetTimer(window_, kClipboardTimer, 400, nullptr);
      return result->Error("busy", "The clipboard is in use.");
    }
    if (!raw->bgra.empty()) return AnswerPng(raw, std::move(result), true);
    EncodableMap out;
    for (auto& [key, data] : f) out[Value(key)] = Value(std::move(data));
    return result->Success(Value(out));
  }
  if (name == "writeClipboard" && map) {
    auto f = std::make_shared<clip::Formats>();
    for (const auto& [key, data] : *map) {
      (*f)[std::get<std::string>(key)] = std::get<std::vector<uint8_t>>(data);
    }
    auto put = [this](const clip::Prepared& p, Result& answer) {
      const bool ok = clip::Put(window_, p);
      own_sequence_ = ::GetClipboardSequenceNumber();
      answer.Success(Value(ok));
    };
    if (!f->count("png")) return put(clip::Prepare(*f), *result);
    std::shared_ptr<Result> answer = std::move(result);
    auto ready = std::make_shared<clip::Prepared>();
    return RunLater([f, ready] { *ready = clip::Prepare(*f); },
                    [put, ready, answer] { put(*ready, *answer); });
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
  if (name == "copySelection") return result->Success(Value(clip::CopySelection()));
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
    // True when the overlay follows, which shows this window again. False leaves
    // everything as it is and takes the picture at once.
    const bool overlay = !flag || *flag;
    const bool visible = overlay && ::IsWindowVisible(window_) != 0;
    if (visible) {
      SetDwm(window_, kCloak, TRUE);
      ::DwmFlush();
      ::Sleep(60);  // Let the screen repaint what was behind the window.
    }
    RECT area;
    auto shot = std::make_shared<clip::Pixels>();
    if (!clip::CaptureScreen(&area, shot.get())) {
      if (visible) SetDwm(window_, kCloak, FALSE);
      return result->Error("capture", "The screen can't be captured.");
    }
    if (!overlay) return AnswerPng(shot, std::move(result), true);
    shot_ = shot;
    return result->Success(Value(EncodableMap{
        {Value("bmp"), Value(clip::ToBmp(*shot))},
        {Value("left"), Value(static_cast<int>(area.left))},
        {Value("top"), Value(static_cast<int>(area.top))},
        {Value("width"), Value(static_cast<int>(area.right - area.left))},
        {Value("height"), Value(static_cast<int>(area.bottom - area.top))},
    }));
  }
  if (name == "shotPng" && map) {
    if (!shot_) return result->Error("capture", "There is no screenshot.");
    RECT part;
    part.left = Arg<int>(*map, "left", 0);
    part.top = Arg<int>(*map, "top", 0);
    part.right = part.left + Arg<int>(*map, "width", shot_->width);
    part.bottom = part.top + Arg<int>(*map, "height", shot_->height);
    return AnswerPng(std::make_shared<clip::Pixels>(clip::Crop(*shot_, part)),
                     std::move(result), false);
  }
  if (name == "liveStart" && map) {
    RECT r;
    r.left = Arg<int>(*map, "left", 0);
    r.top = Arg<int>(*map, "top", 0);
    r.right = r.left + Arg<int>(*map, "width", 0);
    r.bottom = r.top + Arg<int>(*map, "height", 0);
    return result->Success(Value(live_.Start(window_, kLivePress, r, dark_)));
  }
  if (name == "liveShot") {
    clip::Pixels shot;
    if (!live_.Shot(flag && *flag, &shot)) return result->Success();
    return result->Success(Value(EncodableMap{
        {Value("width"), Value(shot.width)},
        {Value("height"), Value(shot.height)},
        {Value("bgra"), Value(std::move(shot.bgra))},
    }));
  }
  if (name == "liveShow" && map) {
    ShowLive(*map);
    return result->Success();
  }
  if (name == "liveStop") {
    live_.Stop();
    return result->Success();
  }
  if (name == "stepAside") {
    StepAside();
    return result->Success();
  }
  if (name == "record" && map) return result->Success(Value(Record(*map)));
  if (name == "stopRecording") {
    recorder_.Stop();
    return result->Success();
  }
  if (name == "applyUpdate" && text) {
    if (recorder_.running() || !update::Launch(clip::Widen(*text), !::IsWindowVisible(window_))) {
      return result->Success(Value("blocked"));
    }
    result->Success(Value("started"));
    quitting_ = true;
    ::PostMessageW(window_, WM_CLOSE, 0, 0);
    return;
  }
  if (name == "hidden") {
    return result->Success(Value(!::IsWindowVisible(window_)));
  }
  if (name == "rest") {
    const SIZE_T all = static_cast<SIZE_T>(-1);
    ::SetProcessWorkingSetSize(::GetCurrentProcess(), all, all);
    return result->Success();
  }
  if (name == "folders") {
    return result->Success(Value(EncodableMap{
        {Value("pictures"), Value(KnownFolder(FOLDERID_Pictures))},
        {Value("videos"), Value(KnownFolder(FOLDERID_Videos))},
        {Value("desktop"), Value(KnownFolder(FOLDERID_Desktop))},
        {Value("documents"), Value(KnownFolder(FOLDERID_Documents))},
        {Value("downloads"), Value(KnownFolder(FOLDERID_Downloads))},
        {Value("music"), Value(KnownFolder(FOLDERID_Music))},
    }));
  }
  if (name == "pickFolder") {
    const std::wstring path = PickFolder((::IsWindowVisible(window_) ? window_ : nullptr), text ? clip::Widen(*text) : L"");
    return path.empty() ? result->Success() : result->Success(Value(clip::Narrow(path)));
  }
  if (name == "pickSavePath" && map) {
    const std::wstring path =
        PickSavePath((::IsWindowVisible(window_) ? window_ : nullptr), Arg<std::string>(*map, "name", ""),
                     Arg<EncodableList>(*map, "types", {}));
    return path.empty() ? result->Success() : result->Success(Value(clip::Narrow(path)));
  }
  if (name == "showInFolder" && text) {
    return result->Success(Value(ShowInFolder(clip::Widen(*text))));
  }
  if (name == "captureWindow") {
    auto shot = std::make_shared<clip::Pixels>();
    HWND front = ::GetForegroundWindow();
    if (!front || !clip::CaptureWindow(front, shot.get())) {
      return result->Error("capture", "This window can't be captured.");
    }
    return AnswerPng(shot, std::move(result), false);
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
  if (name == "notify" && map) {
    notified_ = clip::Widen(Arg<std::string>(*map, "path", ""));
    bubble_.Show(window_, kBubbleClick,
                 clip::Widen(Arg<std::string>(*map, "title", "")),
                 clip::Widen(Arg<std::string>(*map, "text", "")), dark_);
    return result->Success();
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
  if (name == "acceptDrop" && flag) {
    drops_.Accept(*flag);
    return result->Success();
  }
  if (name == "dragOut" && text) {
    // After this answer, because the drag keeps this thread until the button goes up.
    dragged_ = clip::Widen(*text);
    ::PostMessageW(window_, kDragOut, 0, 0);
    return result->Success();
  }
  if (name == "folderUnderMouse") {
    return result->Success(Value(clip::Narrow(drag::FolderUnderMouse())));
  }
  if (name == "videoLength" && text) {
    std::shared_ptr<Result> shared = std::move(result);
    video::Length(clip::Widen(*text), [shared](bool ok, int64_t n) {
      ok ? shared->Success(Value(n)) : shared->Error("video", "This video can't be opened.");
    });
    return;
  }
  if (name == "videoFrame" && map) {
    std::shared_ptr<Result> shared = std::move(result);
    video::Frame(clip::Widen(Arg<std::string>(*map, "path", "")), Arg<int>(*map, "at", -1),
                 Arg<int>(*map, "size", 320), [shared](bool ok, clip::Bytes image) {
                   ok ? shared->Success(Value(std::move(image))) : shared->Success();
                 });
    return;
  }
  if (name == "cutVideo" && map) {
    std::shared_ptr<Result> shared = std::move(result);
    video::Cut(clip::Widen(Arg<std::string>(*map, "path", "")), Arg<int>(*map, "start", 0),
               Arg<int>(*map, "end", 0), clip::Widen(Arg<std::string>(*map, "to", "")),
               [shared](bool ok) {
                 ok ? shared->Success() : shared->Error("video", "The video can't be saved.");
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
    dark_ = *flag;
    SetDwm(window_, kDarkBar, *flag);
    return result->Success();
  }
  result->NotImplemented();
}
