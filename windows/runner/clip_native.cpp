#include "clip_native.h"

#include <dwmapi.h>
#include <objbase.h>
#include <sapi.h>
#include <shellapi.h>
#include <shlobj.h>
#include <wincodec.h>
#include <wincrypt.h>

#include <cstdio>
#include <cstring>

namespace clip {
namespace {

template <typename T>
class Com {
 public:
  ~Com() {
    if (p_) p_->Release();
  }
  T** operator&() { return &p_; }
  T* operator->() const { return p_; }
  T* get() const { return p_; }

 private:
  T* p_ = nullptr;
};

UINT Format(const wchar_t* name) { return ::RegisterClipboardFormatW(name); }
UINT HtmlFormat() {
  static const UINT f = Format(L"HTML Format");
  return f;
}
UINT RtfFormat() {
  static const UINT f = Format(L"Rich Text Format");
  return f;
}
UINT PngFormat() {
  static const UINT f = Format(L"PNG");
  return f;
}

// Other programs hold the clipboard for a moment now and then.
bool OpenPatiently(HWND owner) {
  for (int i = 0; i < 10; ++i) {
    if (::OpenClipboard(owner)) return true;
    ::Sleep(15);
  }
  return false;
}

bool GetBytes(UINT format, Bytes* out) {
  HANDLE h = ::GetClipboardData(format);
  if (!h) return false;
  const void* p = ::GlobalLock(h);
  if (!p) return false;
  const auto* b = static_cast<const uint8_t*>(p);
  out->assign(b, b + ::GlobalSize(h));
  ::GlobalUnlock(h);
  return true;
}

bool PutBytes(UINT format, const void* data, size_t size) {
  HGLOBAL h = ::GlobalAlloc(GMEM_MOVEABLE, size);
  if (!h) return false;
  void* p = ::GlobalLock(h);
  if (!p) {
    ::GlobalFree(h);
    return false;
  }
  std::memcpy(p, data, size);
  ::GlobalUnlock(h);
  if (::SetClipboardData(format, h)) return true;
  ::GlobalFree(h);
  return false;
}

std::string Text(const Bytes& b) { return std::string(b.begin(), b.end()); }
Bytes ToBytes(const std::string& s) { return Bytes(s.begin(), s.end()); }

// Cuts the padding that GlobalAlloc adds after the terminator.
std::string UntilNul(const Bytes& b) {
  std::string s = Text(b);
  size_t n = s.find('\0');
  return n == std::string::npos ? s : s.substr(0, n);
}

bool IsPrivate() {
  if (::IsClipboardFormatAvailable(
          Format(L"ExcludeClipboardContentFromMonitorProcessing")) ||
      ::IsClipboardFormatAvailable(Format(L"Clipboard Viewer Ignore"))) {
    return true;
  }
  Bytes b;
  UINT f = Format(L"CanIncludeInClipboardHistory");
  if (::IsClipboardFormatAvailable(f) && GetBytes(f, &b) && b.size() >= 4) {
    DWORD v;
    std::memcpy(&v, b.data(), 4);
    return v == 0;
  }
  return false;
}

bool Wic(IWICImagingFactory** f) {
  return SUCCEEDED(::CoCreateInstance(CLSID_WICImagingFactory, nullptr,
                                      CLSCTX_INPROC_SERVER,
                                      IID_IWICImagingFactory,
                                      reinterpret_cast<void**>(f)));
}

// Reads the bitmap from the clipboard through a device-independent copy, so every
// colour depth works.
bool ReadBitmap(Pixels* out) {
  HBITMAP bmp = static_cast<HBITMAP>(::GetClipboardData(CF_BITMAP));
  BITMAP info;
  if (!bmp || !::GetObjectW(bmp, sizeof(info), &info)) return false;
  Pixels& px = *out;
  px.width = info.bmWidth;
  px.height = info.bmHeight < 0 ? -info.bmHeight : info.bmHeight;
  if (px.width <= 0 || px.height <= 0 ||
      static_cast<int64_t>(px.width) * px.height > 200000000) {
    return false;
  }
  px.bgra.resize(static_cast<size_t>(px.width) * px.height * 4);
  BITMAPINFO bi = {};
  bi.bmiHeader.biSize = sizeof(bi.bmiHeader);
  bi.bmiHeader.biWidth = px.width;
  bi.bmiHeader.biHeight = -px.height;
  bi.bmiHeader.biPlanes = 1;
  bi.bmiHeader.biBitCount = 32;
  bi.bmiHeader.biCompression = BI_RGB;
  HDC dc = ::GetDC(nullptr);
  int lines = ::GetDIBits(dc, bmp, 0, px.height, px.bgra.data(), &bi,
                          DIB_RGB_COLORS);
  ::ReleaseDC(nullptr, dc);
  if (lines == 0) return false;
  // Most programs leave the alpha byte empty. Treat the picture as opaque.
  for (size_t i = 3; i < px.bgra.size(); i += 4) px.bgra[i] = 255;
  return true;
}

Bytes TextBytes(const void* p, size_t n) {
  const auto* b = static_cast<const uint8_t*>(p);
  return Bytes(b, b + n);
}

void PrepareImage(const Bytes& png, Prepared* out) {
  Pixels px;
  if (!DecodeImage(png, &px)) return;
  out->emplace_back(PngFormat(), png);
  // Older programs only know bitmaps, which have no transparency: put it on white.
  BITMAPINFOHEADER h = {};
  h.biSize = sizeof(h);
  h.biWidth = px.width;
  h.biHeight = px.height;
  h.biPlanes = 1;
  h.biBitCount = 32;
  h.biCompression = BI_RGB;
  h.biSizeImage = static_cast<DWORD>(px.bgra.size());
  Bytes dib(sizeof(h) + px.bgra.size());
  std::memcpy(dib.data(), &h, sizeof(h));
  const size_t row = static_cast<size_t>(px.width) * 4;
  for (int y = 0; y < px.height; ++y) {
    const uint8_t* src = &px.bgra[static_cast<size_t>(px.height - 1 - y) * row];
    uint8_t* dst = &dib[sizeof(h) + y * row];
    for (size_t x = 0; x < row; x += 4) {
      const int a = src[x + 3];
      for (int c = 0; c < 3; ++c) {
        dst[x + c] =
            static_cast<uint8_t>((src[x + c] * a + 255 * (255 - a)) / 255);
      }
    }
  }
  out->emplace_back(CF_DIB, std::move(dib));
}

void PrepareFiles(const std::string& list, Prepared* out) {
  std::wstring paths;
  for (wchar_t c : Widen(list)) {
    if (c == L'\r') continue;
    paths.push_back(c == L'\n' ? L'\0' : c);
  }
  while (!paths.empty() && paths.back() == L'\0') paths.pop_back();
  if (paths.empty()) return;
  paths.append(2, L'\0');
  DROPFILES d = {};
  d.pFiles = sizeof(d);
  d.fWide = TRUE;
  Bytes b(sizeof(d) + paths.size() * sizeof(wchar_t));
  std::memcpy(b.data(), &d, sizeof(d));
  std::memcpy(b.data() + sizeof(d), paths.data(),
              paths.size() * sizeof(wchar_t));
  out->emplace_back(CF_HDROP, std::move(b));
}

}  // namespace

std::wstring Widen(const std::string& s) {
  if (s.empty()) return {};
  int n = ::MultiByteToWideChar(CP_UTF8, 0, s.data(),
                                static_cast<int>(s.size()), nullptr, 0);
  std::wstring w(n, L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), &w[0],
                        n);
  return w;
}

std::string Narrow(const std::wstring& w) {
  if (w.empty()) return {};
  int n = ::WideCharToMultiByte(CP_UTF8, 0, w.data(),
                                static_cast<int>(w.size()), nullptr, 0, nullptr,
                                nullptr);
  std::string s(n, '\0');
  ::WideCharToMultiByte(CP_UTF8, 0, w.data(), static_cast<int>(w.size()), &s[0],
                        n, nullptr, nullptr);
  return s;
}

std::string ToCfHtml(const std::string& fragment) {
  const std::string pre = "<html><body>\r\n<!--StartFragment-->";
  const std::string post = "<!--EndFragment-->\r\n</body></html>";
  const char* layout =
      "Version:0.9\r\nStartHTML:%010u\r\nEndHTML:%010u\r\n"
      "StartFragment:%010u\r\nEndFragment:%010u\r\n";
  char head[160];
  const unsigned h =
      static_cast<unsigned>(std::snprintf(head, sizeof(head), layout, 0, 0, 0, 0));
  const unsigned start = h + static_cast<unsigned>(pre.size());
  const unsigned end = start + static_cast<unsigned>(fragment.size());
  std::snprintf(head, sizeof(head), layout, h,
                end + static_cast<unsigned>(post.size()), start, end);
  return head + pre + fragment + post;
}

bool FromCfHtml(const std::string& data, std::string* fragment) {
  const std::string head = data.substr(0, data.find('<'));
  auto field = [&head](const char* name) -> size_t {
    size_t i = head.find(name);
    if (i == std::string::npos) return std::string::npos;
    return std::strtoul(head.c_str() + i + std::strlen(name), nullptr, 10);
  };
  const size_t start = field("StartFragment:");
  size_t end = field("EndFragment:");
  if (start == std::string::npos || end == std::string::npos) return false;
  if (end > data.size()) end = data.size();
  if (start >= end) return false;
  *fragment = data.substr(start, end - start);
  return true;
}

ReadResult Read(HWND owner, Formats* out, Pixels* raw) {
  Pixels own;
  bool bitmap = false;
  if (!OpenPatiently(owner)) return ReadResult::kBusy;
  out->clear();
  if (IsPrivate()) {
    ::CloseClipboard();
    return ReadResult::kPrivate;
  }
  Bytes b;
  if (HDROP drop = static_cast<HDROP>(::GetClipboardData(CF_HDROP))) {
    std::wstring all;
    const UINT n = ::DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
    for (UINT i = 0; i < n; ++i) {
      std::wstring path(::DragQueryFileW(drop, i, nullptr, 0) + 1, L'\0');
      path.resize(::DragQueryFileW(drop, i, &path[0],
                                   static_cast<UINT>(path.size())));
      if (!all.empty()) all += L'\n';
      all += path;
    }
    if (!all.empty()) (*out)["files"] = ToBytes(Narrow(all));
  } else {
    if (HANDLE h = ::GetClipboardData(CF_UNICODETEXT)) {
      if (const auto* p = static_cast<const wchar_t*>(::GlobalLock(h))) {
        const size_t max = ::GlobalSize(h) / sizeof(wchar_t);
        size_t n = 0;
        while (n < max && p[n]) ++n;
        std::string text = Narrow(std::wstring(p, n));
        ::GlobalUnlock(h);
        if (!text.empty()) (*out)["text"] = ToBytes(text);
      }
    }
    std::string fragment;
    if (GetBytes(HtmlFormat(), &b) && FromCfHtml(UntilNul(b), &fragment)) {
      (*out)["html"] = ToBytes(fragment);
    }
    if (GetBytes(RtfFormat(), &b)) {
      std::string rtf = UntilNul(b);
      if (!rtf.empty()) (*out)["rtf"] = ToBytes(rtf);
    }
    // Office adds a picture of the copied text. Keep pictures only on their own.
    if (!out->count("text")) {
      if (::IsClipboardFormatAvailable(PngFormat()) &&
          GetBytes(PngFormat(), &b) && b.size() > 8 &&
          std::memcmp(b.data(), "\x89PNG", 4) == 0) {
        (*out)["png"] = b;
      } else if (::IsClipboardFormatAvailable(CF_BITMAP)) {
        bitmap = ReadBitmap(raw ? raw : &own);
      }
      // A browser copies a picture together with an <img> tag that points to the web.
      if (out->count("png") || bitmap) out->erase("html");
    }
  }
  // Other programs can use the clipboard again before the slow part.
  ::CloseClipboard();
  if (bitmap && raw) return ReadResult::kOk;
  if (bitmap && EncodePng(own, &b)) (*out)["png"] = b;
  return out->empty() ? ReadResult::kEmpty : ReadResult::kOk;
}

Prepared Prepare(const Formats& formats) {
  Prepared out;
  for (const auto& [name, data] : formats) {
    if (name == "text") {
      // Windows programs expect CRLF line ends.
      std::wstring w;
      for (wchar_t c : Widen(Text(data))) {
        if (c == L'\n' && (w.empty() || w.back() != L'\r')) w += L'\r';
        w += c;
      }
      out.emplace_back(CF_UNICODETEXT,
                       TextBytes(w.c_str(), (w.size() + 1) * sizeof(wchar_t)));
    } else if (name == "html") {
      const std::string h = ToCfHtml(Text(data));
      out.emplace_back(HtmlFormat(), TextBytes(h.c_str(), h.size() + 1));
    } else if (name == "rtf") {
      const std::string r = Text(data);
      out.emplace_back(RtfFormat(), TextBytes(r.c_str(), r.size() + 1));
    } else if (name == "png") {
      PrepareImage(data, &out);
    } else if (name == "files") {
      PrepareFiles(Text(data), &out);
    }
  }
  return out;
}

bool Put(HWND owner, const Prepared& data) {
  if (data.empty() || !OpenPatiently(owner)) return false;
  ::EmptyClipboard();
  bool ok = false;
  for (const auto& [format, bytes] : data) {
    ok |= PutBytes(format, bytes.data(), bytes.size());
  }
  ::CloseClipboard();
  return ok;
}

bool Write(HWND owner, const Formats& formats) {
  return Put(owner, Prepare(formats));
}

namespace {
// Trying every filter on every line, the default, takes several times longer and hardly
// makes screenshots smaller.
bool FastFilter(IPropertyBag2* options) {
  PROPBAG2 name = {};
  wchar_t key[] = L"FilterOption";
  name.pstrName = key;
  VARIANT value;
  ::VariantInit(&value);
  value.vt = VT_UI1;
  value.bVal = WICPngFilterSub;
  options->Write(1, &name, &value);  // Without it, the picture is only slower to make.
  return true;
}
}  // namespace

bool EncodePng(const Pixels& px, Bytes* png) {
  Com<IWICImagingFactory> wic;
  Com<IStream> stream;
  Com<IWICBitmapEncoder> enc;
  Com<IWICBitmapFrameEncode> frame;
  Com<IPropertyBag2> options;
  WICPixelFormatGUID format = GUID_WICPixelFormat32bppBGRA;
  if (!Wic(&wic) || FAILED(::CreateStreamOnHGlobal(nullptr, TRUE, &stream)) ||
      FAILED(wic->CreateEncoder(GUID_ContainerFormatPng, nullptr, &enc)) ||
      FAILED(enc->Initialize(stream.get(), WICBitmapEncoderNoCache)) ||
      FAILED(enc->CreateNewFrame(&frame, &options)) ||
      !FastFilter(options.get()) ||
      FAILED(frame->Initialize(options.get())) ||
      FAILED(frame->SetSize(px.width, px.height)) ||
      FAILED(frame->SetPixelFormat(&format)) ||
      !::IsEqualGUID(format, GUID_WICPixelFormat32bppBGRA) ||
      FAILED(frame->WritePixels(px.height, px.width * 4,
                                static_cast<UINT>(px.bgra.size()),
                                const_cast<BYTE*>(px.bgra.data()))) ||
      FAILED(frame->Commit()) || FAILED(enc->Commit())) {
    return false;
  }
  STATSTG stat;
  HGLOBAL h;
  if (FAILED(stream->Stat(&stat, STATFLAG_NONAME)) ||
      FAILED(::GetHGlobalFromStream(stream.get(), &h))) {
    return false;
  }
  const auto* p = static_cast<const uint8_t*>(::GlobalLock(h));
  if (!p) return false;
  png->assign(p, p + stat.cbSize.QuadPart);
  ::GlobalUnlock(h);
  return true;
}

bool DecodeImage(const Bytes& data, Pixels* out) {
  Com<IWICImagingFactory> wic;
  Com<IWICStream> stream;
  Com<IWICBitmapDecoder> dec;
  Com<IWICBitmapFrameDecode> frame;
  Com<IWICFormatConverter> conv;
  UINT w = 0, h = 0;
  if (!Wic(&wic) || FAILED(wic->CreateStream(&stream)) ||
      FAILED(stream->InitializeFromMemory(const_cast<BYTE*>(data.data()),
                                          static_cast<DWORD>(data.size()))) ||
      FAILED(wic->CreateDecoderFromStream(
          stream.get(), nullptr, WICDecodeMetadataCacheOnLoad, &dec)) ||
      FAILED(dec->GetFrame(0, &frame)) ||
      FAILED(wic->CreateFormatConverter(&conv)) ||
      FAILED(conv->Initialize(frame.get(), GUID_WICPixelFormat32bppBGRA,
                              WICBitmapDitherTypeNone, nullptr, 0,
                              WICBitmapPaletteTypeCustom)) ||
      FAILED(conv->GetSize(&w, &h)) || w == 0 || h == 0 ||
      static_cast<uint64_t>(w) * h > 200000000) {
    return false;
  }
  out->width = static_cast<int>(w);
  out->height = static_cast<int>(h);
  out->bgra.resize(static_cast<size_t>(w) * h * 4);
  return SUCCEEDED(conv->CopyPixels(
      nullptr, w * 4, static_cast<UINT>(out->bgra.size()), out->bgra.data()));
}

namespace {
RECT VirtualScreen() {
  RECT r;
  r.left = ::GetSystemMetrics(SM_XVIRTUALSCREEN);
  r.top = ::GetSystemMetrics(SM_YVIRTUALSCREEN);
  r.right = r.left + ::GetSystemMetrics(SM_CXVIRTUALSCREEN);
  r.bottom = r.top + ::GetSystemMetrics(SM_CYVIRTUALSCREEN);
  return r;
}
}  // namespace

bool CaptureArea(const RECT& area, Pixels* out) {
  Pixels& px = *out;
  px.width = area.right - area.left;
  px.height = area.bottom - area.top;
  if (px.width <= 0 || px.height <= 0) return false;
  BITMAPINFO bi = {};
  bi.bmiHeader.biSize = sizeof(bi.bmiHeader);
  bi.bmiHeader.biWidth = px.width;
  bi.bmiHeader.biHeight = -px.height;
  bi.bmiHeader.biPlanes = 1;
  bi.bmiHeader.biBitCount = 32;
  bi.bmiHeader.biCompression = BI_RGB;
  HDC screen = ::GetDC(nullptr);
  HDC mem = ::CreateCompatibleDC(screen);
  void* bits = nullptr;
  HBITMAP bmp = ::CreateDIBSection(mem, &bi, DIB_RGB_COLORS, &bits, nullptr, 0);
  bool ok = false;
  if (bmp && bits) {
    HGDIOBJ old = ::SelectObject(mem, bmp);
    ok = ::BitBlt(mem, 0, 0, px.width, px.height, screen, area.left, area.top,
                  SRCCOPY | CAPTUREBLT) != 0;
    ::GdiFlush();
    const auto* p = static_cast<const uint8_t*>(bits);
    px.bgra.assign(p, p + static_cast<size_t>(px.width) * px.height * 4);
    ::SelectObject(mem, old);
  }
  if (bmp) ::DeleteObject(bmp);
  ::DeleteDC(mem);
  ::ReleaseDC(nullptr, screen);
  if (!ok) return false;
  for (size_t i = 3; i < px.bgra.size(); i += 4) px.bgra[i] = 255;
  return true;
}

bool CaptureScreen(RECT* area, Pixels* out) {
  *area = VirtualScreen();
  return CaptureArea(*area, out);
}

Pixels Crop(const Pixels& from, RECT area) {
  Pixels out;
  const RECT all = {0, 0, from.width, from.height};
  if (!::IntersectRect(&area, &area, &all)) return out;
  out.width = area.right - area.left;
  out.height = area.bottom - area.top;
  const size_t row = static_cast<size_t>(out.width) * 4;
  out.bgra.resize(row * out.height);
  for (int y = 0; y < out.height; ++y) {
    std::memcpy(&out.bgra[y * row],
                &from.bgra[(static_cast<size_t>(area.top + y) * from.width + area.left) * 4],
                row);
  }
  return out;
}

Bytes ToBmp(const Pixels& px) {
  BITMAPFILEHEADER file = {};
  BITMAPINFOHEADER info = {};
  info.biSize = sizeof(info);
  info.biWidth = px.width;
  info.biHeight = -px.height;
  info.biPlanes = 1;
  info.biBitCount = 32;
  info.biCompression = BI_RGB;
  info.biSizeImage = static_cast<DWORD>(px.bgra.size());
  file.bfType = 0x4d42;  // BM
  file.bfOffBits = sizeof(file) + sizeof(info);
  file.bfSize = file.bfOffBits + info.biSizeImage;
  Bytes out(file.bfSize);
  std::memcpy(out.data(), &file, sizeof(file));
  std::memcpy(out.data() + sizeof(file), &info, sizeof(info));
  std::memcpy(out.data() + file.bfOffBits, px.bgra.data(), px.bgra.size());
  return out;
}

bool CaptureWindow(HWND window, Pixels* out) {
  window = ::GetAncestor(window, GA_ROOT);
  if (!window || ::IsIconic(window)) return false;
  // GetWindowRect would include the invisible edges for resizing.
  RECT frame;
  if (FAILED(::DwmGetWindowAttribute(window, DWMWA_EXTENDED_FRAME_BOUNDS, &frame,
                                     sizeof(frame))) &&
      !::GetWindowRect(window, &frame)) {
    return false;
  }
  const RECT screen = VirtualScreen();
  RECT area;
  return ::IntersectRect(&area, &frame, &screen) && CaptureArea(area, out);
}

namespace {
bool Dpapi(bool protect, const Bytes& in, Bytes* out) {
  DATA_BLOB i = {static_cast<DWORD>(in.size()), const_cast<BYTE*>(in.data())};
  DATA_BLOB o = {};
  const BOOL ok =
      protect ? ::CryptProtectData(&i, L"Copyleaf", nullptr, nullptr, nullptr,
                                   CRYPTPROTECT_UI_FORBIDDEN, &o)
              : ::CryptUnprotectData(&i, nullptr, nullptr, nullptr, nullptr,
                                     CRYPTPROTECT_UI_FORBIDDEN, &o);
  if (!ok) return false;
  out->assign(o.pbData, o.pbData + o.cbData);
  ::SecureZeroMemory(o.pbData, o.cbData);
  ::LocalFree(o.pbData);
  return true;
}
}  // namespace

bool Protect(const Bytes& in, Bytes* out) { return Dpapi(true, in, out); }
bool Unprotect(const Bytes& in, Bytes* out) { return Dpapi(false, in, out); }

bool PasteInto(HWND target) {
  if (!::IsWindow(target)) return false;
  ::SetForegroundWindow(target);
  // The keys only arrive once a control in that window has the focus.
  const DWORD thread = ::GetWindowThreadProcessId(target, nullptr);
  for (int i = 0; i < 20; ++i) {
    GUITHREADINFO info = {};
    info.cbSize = sizeof(info);
    if (::GetForegroundWindow() == target &&
        ::GetGUIThreadInfo(thread, &info) && info.hwndFocus) {
      break;
    }
    ::Sleep(10);
  }
  if (::GetForegroundWindow() != target) return false;
  std::vector<INPUT> keys;
  auto key = [&keys](WORD vk, bool up) {
    INPUT in = {};
    in.type = INPUT_KEYBOARD;
    in.ki.wVk = vk;
    in.ki.dwFlags = up ? KEYEVENTF_KEYUP : 0;
    keys.push_back(in);
  };
  // The person may still hold the keys of the shortcut.
  constexpr WORD kModifiers[] = {VK_LSHIFT, VK_RSHIFT, VK_LMENU,    VK_RMENU,
                                 VK_LWIN,   VK_RWIN,   VK_LCONTROL, VK_RCONTROL};
  for (WORD vk : kModifiers) {
    if (::GetAsyncKeyState(vk) & 0x8000) key(vk, true);
  }
  key(VK_CONTROL, false);
  key('V', false);
  key('V', true);
  key(VK_CONTROL, true);
  const UINT n = static_cast<UINT>(keys.size());
  return ::SendInput(n, keys.data(), sizeof(INPUT)) == n;
}

bool CopySelection() {
  HWND front = ::GetForegroundWindow();
  DWORD process = 0;
  ::GetWindowThreadProcessId(front, &process);
  if (!front || process == ::GetCurrentProcessId()) return false;
  // A terminal has its own keys to copy, and could pass these on to the program in it.
  wchar_t name[80] = {};
  ::GetClassNameW(front, name, 80);
  for (const wchar_t* terminal : {L"ConsoleWindowClass", L"CASCADIA_HOSTING_WINDOW_CLASS", L"mintty", L"PuTTY",
                                  L"VirtualConsoleClass", L"Alacritty", L"org.wezfurlong.wezterm"}) {
    if (::lstrcmpiW(name, terminal) == 0) return false;
  }
  std::vector<INPUT> keys;
  auto key = [&keys](WORD vk, bool up) {
    INPUT in = {};
    in.type = INPUT_KEYBOARD;
    in.ki.wVk = vk;
    in.ki.dwFlags = (up ? KEYEVENTF_KEYUP : 0) | (vk == VK_INSERT ? KEYEVENTF_EXTENDEDKEY : 0);
    keys.push_back(in);
  };
  // Ctrl goes down before the keys of the shortcut go up, or Alt alone would open a menu.
  key(VK_CONTROL, false);
  for (const WORD vk : std::initializer_list<WORD>{VK_LSHIFT, VK_RSHIFT, VK_LMENU, VK_RMENU, VK_LWIN, VK_RWIN}) {
    if (::GetAsyncKeyState(vk) & 0x8000) key(vk, true);
  }
  // Ctrl+Insert copies like Ctrl+C, but doesn't stop a program in the terminal of an editor.
  key(VK_INSERT, false);
  key(VK_INSERT, true);
  key(VK_CONTROL, true);
  const DWORD before = ::GetClipboardSequenceNumber();
  const UINT n = static_cast<UINT>(keys.size());
  if (::SendInput(n, keys.data(), sizeof(INPUT)) != n) return false;
  for (int i = 0; i < 40; ++i) {
    ::Sleep(10);
    if (::GetClipboardSequenceNumber() != before) {
      ::Sleep(30);  // Some programs write it in several steps.
      return true;
    }
  }
  return false;
}

namespace {
const wchar_t kRunKey[] = L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
}

bool SetAutostart(bool on) {
  HKEY key;
  if (::RegOpenKeyExW(HKEY_CURRENT_USER, kRunKey, 0, KEY_SET_VALUE, &key)) {
    return false;
  }
  LSTATUS r;
  if (on) {
    wchar_t path[MAX_PATH];
    const DWORD n = ::GetModuleFileNameW(nullptr, path, MAX_PATH);
    if (n == 0 || n == MAX_PATH) {
      ::RegCloseKey(key);
      return false;
    }
    const std::wstring cmd = L"\"" + std::wstring(path) + L"\" --hidden";
    r = ::RegSetValueExW(key, L"Copyleaf", 0, REG_SZ,
                         reinterpret_cast<const BYTE*>(cmd.c_str()),
                         static_cast<DWORD>((cmd.size() + 1) * sizeof(wchar_t)));
  } else {
    r = ::RegDeleteValueW(key, L"Copyleaf");
    if (r == ERROR_FILE_NOT_FOUND) r = ERROR_SUCCESS;
  }
  ::RegCloseKey(key);
  return r == ERROR_SUCCESS;
}

bool Autostart() {
  return ::RegGetValueW(HKEY_CURRENT_USER, kRunKey, L"Copyleaf", RRF_RT_REG_SZ,
                        nullptr, nullptr, nullptr) == ERROR_SUCCESS;
}

namespace {
ISpVoice* Voice() {
  static ISpVoice* voice = [] {
    ISpVoice* v = nullptr;
    ::CoCreateInstance(CLSID_SpVoice, nullptr, CLSCTX_ALL, IID_ISpVoice,
                       reinterpret_cast<void**>(&v));
    return v;
  }();
  return voice;
}
}  // namespace

void Speak(const std::wstring& text) {
  if (ISpVoice* v = Voice()) {
    v->Speak(text.c_str(), SPF_ASYNC | SPF_PURGEBEFORESPEAK | SPF_IS_NOT_XML,
             nullptr);
  }
}

void StopSpeaking() {
  if (ISpVoice* v = Voice()) {
    v->Speak(nullptr, SPF_ASYNC | SPF_PURGEBEFORESPEAK, nullptr);
  }
}

}  // namespace clip
