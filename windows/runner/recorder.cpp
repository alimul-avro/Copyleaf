#include "recorder.h"

#include <dwmapi.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <mmsystem.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <thread>
#include <tuple>
#include <utility>
#include <vector>

namespace rec {
namespace {
constexpr int kFps = 30;
constexpr int64_t kSecond = 10000000;
constexpr size_t kMaxWaiting = 64 << 20;  // Bytes, until the encoder is ready.
constexpr int kMaxWidth = 4096, kMaxHeight = 2304;  // The H.264 encoder in Windows.

template <typename T>
class Ptr {
 public:
  Ptr() = default;
  Ptr(const Ptr&) = delete;
  Ptr(Ptr&& other) noexcept : p_(other.p_) { other.p_ = nullptr; }
  Ptr& operator=(const Ptr&) = delete;
  ~Ptr() { if (p_) p_->Release(); }
  T** out() { return &p_; }
  T* get() const { return p_; }
  T* operator->() const { return p_; }
  void reset() {
    if (p_) p_->Release();
    p_ = nullptr;
  }

 private:
  T* p_ = nullptr;
};

int64_t Now() {
  LARGE_INTEGER f, t;
  ::QueryPerformanceFrequency(&f);
  ::QueryPerformanceCounter(&t);
  return t.QuadPart / f.QuadPart * kSecond +
         t.QuadPart % f.QuadPart * kSecond / f.QuadPart;
}

// Copies the screen into memory, with the mouse pointer.
class Grabber {
 public:
  explicit Grabber(SIZE size) : size_(size) {
    BITMAPINFO bi = {};
    bi.bmiHeader.biSize = sizeof(bi.bmiHeader);
    bi.bmiHeader.biWidth = size.cx;
    bi.bmiHeader.biHeight = -size.cy;
    bi.bmiHeader.biPlanes = 1;
    bi.bmiHeader.biBitCount = 32;
    bi.bmiHeader.biCompression = BI_RGB;
    screen_ = ::GetDC(nullptr);
    mem_ = ::CreateCompatibleDC(screen_);
    void* bits = nullptr;
    bmp_ = ::CreateDIBSection(mem_, &bi, DIB_RGB_COLORS, &bits, nullptr, 0);
    bits_ = static_cast<const uint8_t*>(bits);
    if (bmp_) old_ = ::SelectObject(mem_, bmp_);
    ::SetStretchBltMode(mem_, HALFTONE);
  }
  ~Grabber() {
    if (bmp_) {
      ::SelectObject(mem_, old_);
      ::DeleteObject(bmp_);
    }
    ::DeleteDC(mem_);
    ::ReleaseDC(nullptr, screen_);
  }
  bool ready() const { return bits_ != nullptr; }
  const uint8_t* bits() const { return bits_; }

  // `full` is the size that fills the video. `from` may be smaller or larger than that.
  bool Grab(const RECT& from, SIZE full) {
    const int w = std::min<int>(from.right - from.left, full.cx);
    const int h = std::min<int>(from.bottom - from.top, full.cy);
    if (w <= 0 || h <= 0) return false;
    if (w < full.cx || h < full.cy) {
      ::PatBlt(mem_, 0, 0, size_.cx, size_.cy, BLACKNESS);
    }
    const double scale = static_cast<double>(size_.cx) / full.cx;
    const BOOL ok =
        size_.cx == full.cx && size_.cy == full.cy
            ? ::BitBlt(mem_, 0, 0, w, h, screen_, from.left, from.top, SRCCOPY)
            : ::StretchBlt(mem_, 0, 0, static_cast<int>(w * scale),
                           static_cast<int>(h * scale), screen_, from.left,
                           from.top, w, h, SRCCOPY);
    if (!ok) return false;
    DrawPointer(from, scale);
    ::GdiFlush();
    return true;
  }

 private:
  void DrawPointer(const RECT& from, double scale) {
    CURSORINFO c = {};
    c.cbSize = sizeof(c);
    if (!::GetCursorInfo(&c) || !(c.flags & CURSOR_SHOWING)) return;
    ICONINFO i = {};
    if (!::GetIconInfo(c.hCursor, &i)) return;
    if (i.hbmMask) ::DeleteObject(i.hbmMask);
    if (i.hbmColor) ::DeleteObject(i.hbmColor);
    ::DrawIconEx(mem_,
                 static_cast<int>((c.ptScreenPos.x - from.left) * scale) -
                     static_cast<int>(i.xHotspot),
                 static_cast<int>((c.ptScreenPos.y - from.top) * scale) -
                     static_cast<int>(i.yHotspot),
                 c.hCursor, 0, 0, 0, nullptr, DI_NORMAL);
  }

  SIZE size_;
  HDC screen_ = nullptr, mem_ = nullptr;
  HBITMAP bmp_ = nullptr;
  HGDIOBJ old_ = nullptr;
  const uint8_t* bits_ = nullptr;
};

bool SetVideo(IMFMediaType* t, const GUID& format, SIZE size) {
  return SUCCEEDED(t->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video)) &&
         SUCCEEDED(t->SetGUID(MF_MT_SUBTYPE, format)) &&
         SUCCEEDED(t->SetUINT32(MF_MT_INTERLACE_MODE,
                                MFVideoInterlace_Progressive)) &&
         SUCCEEDED(t->SetUINT32(MF_MT_YUV_MATRIX,
                                MFVideoTransferMatrix_BT709)) &&
         SUCCEEDED(t->SetUINT32(MF_MT_VIDEO_PRIMARIES,
                                MFVideoPrimaries_BT709)) &&
         SUCCEEDED(t->SetUINT32(MF_MT_TRANSFER_FUNCTION,
                                MFVideoTransFunc_709)) &&
         SUCCEEDED(t->SetUINT32(MF_MT_VIDEO_NOMINAL_RANGE,
                                MFNominalRange_16_235)) &&
         SUCCEEDED(::MFSetAttributeSize(t, MF_MT_FRAME_SIZE, size.cx, size.cy)) &&
         SUCCEEDED(::MFSetAttributeRatio(t, MF_MT_FRAME_RATE, kFps, 1)) &&
         SUCCEEDED(::MFSetAttributeRatio(t, MF_MT_PIXEL_ASPECT_RATIO, 1, 1));
}

// The encoder of the graphics card needs the least memory and processor time.
bool OpenWriter(const std::wstring& path, SIZE size, bool hardware,
                IMFSinkWriter** out, DWORD* stream) {
  Ptr<IMFAttributes> options;
  if (FAILED(::MFCreateAttributes(options.out(), 2)) ||
      FAILED(options->SetUINT32(MF_LOW_LATENCY, TRUE)) ||  // Keeps few pictures.
      FAILED(options->SetUINT32(MF_READWRITE_ENABLE_HARDWARE_TRANSFORMS,
                                hardware)) ||
      FAILED(::MFCreateSinkWriterFromURL(path.c_str(), nullptr, options.get(),
                                         out))) {
    return false;
  }
  IMFSinkWriter* writer = *out;
  Ptr<IMFMediaType> to, from;
  if (FAILED(::MFCreateMediaType(to.out())) ||
      FAILED(::MFCreateMediaType(from.out()))) {
    return false;
  }
  const double rate = static_cast<double>(size.cx) * size.cy * kFps * 0.1;
  return SetVideo(to.get(), MFVideoFormat_H264, size) &&
         SUCCEEDED(to->SetUINT32(
             MF_MT_AVG_BITRATE,
             static_cast<UINT32>(std::clamp(rate, 2e6, 30e6)))) &&
         SUCCEEDED(to->SetUINT32(MF_MT_MPEG2_PROFILE, 77)) &&  // Main
         SUCCEEDED(writer->AddStream(to.get(), stream)) &&
         SetVideo(from.get(), MFVideoFormat_NV12, size) &&
         SUCCEEDED(writer->SetInputMediaType(*stream, from.get(), nullptr)) &&
         SUCCEEDED(writer->BeginWriting());
}

// One picture for the encoder, or nothing when there is no memory.
Ptr<IMFSample> MakeSample(const uint8_t* bgra, SIZE size, int64_t time) {
  const DWORD bytes = static_cast<DWORD>(size.cx) * size.cy * 3 / 2;
  Ptr<IMFMediaBuffer> buffer;
  Ptr<IMFSample> sample;
  BYTE* data = nullptr;
  if (FAILED(::MFCreateMemoryBuffer(bytes, buffer.out())) ||
      FAILED(buffer->Lock(&data, nullptr, nullptr))) {
    return sample;
  }
  ToNv12(bgra, size.cx, size.cy, data);
  buffer->Unlock();
  if (FAILED(buffer->SetCurrentLength(bytes)) ||
      FAILED(::MFCreateSample(sample.out())) ||
      FAILED(sample->AddBuffer(buffer.get())) ||
      FAILED(sample->SetSampleTime(time)) ||
      FAILED(sample->SetSampleDuration(kSecond / kFps))) {
    sample.reset();
  }
  return sample;
}
}  // namespace

bool FrameOf(HWND window, RECT* out) {
  return SUCCEEDED(::DwmGetWindowAttribute(window, DWMWA_EXTENDED_FRAME_BOUNDS,
                                           out, sizeof(*out))) ||
         ::GetWindowRect(window, out);
}

SIZE VideoSize(int width, int height) {
  const double scale = std::min({1.0, static_cast<double>(kMaxWidth) / width,
                                 static_cast<double>(kMaxHeight) / height});
  return {static_cast<LONG>(width * scale) & ~1L,
          static_cast<LONG>(height * scale) & ~1L};
}

// BT.709, with the limited range that video uses.
void ToNv12(const uint8_t* bgra, int width, int height, uint8_t* out) {
  uint8_t* uv = out + static_cast<size_t>(width) * height;
  for (int y = 0; y < height; y += 2) {
    const uint8_t* rows[2] = {bgra + static_cast<size_t>(y) * width * 4,
                              bgra + static_cast<size_t>(y + 1) * width * 4};
    for (int k = 0; k < 2; ++k) {
      const uint8_t* p = rows[k];
      uint8_t* to = out + static_cast<size_t>(y + k) * width;
      for (int x = 0; x < width; ++x, p += 4) {
        to[x] = static_cast<uint8_t>(
            ((47 * p[2] + 157 * p[1] + 16 * p[0] + 128) >> 8) + 16);
      }
    }
    for (int x = 0; x < width; x += 2) {
      const uint8_t *a = rows[0] + x * 4, *c = rows[1] + x * 4;
      const int b = (a[0] + a[4] + c[0] + c[4] + 2) >> 2;
      const int g = (a[1] + a[5] + c[1] + c[5] + 2) >> 2;
      const int r = (a[2] + a[6] + c[2] + c[6] + 2) >> 2;
      *uv++ = static_cast<uint8_t>(((-26 * r - 86 * g + 112 * b + 128) >> 8) + 128);
      *uv++ = static_cast<uint8_t>(((112 * r - 102 * g - 10 * b + 128) >> 8) + 128);
    }
  }
}

bool Recorder::Start(HWND owner, UINT message, const RECT& area, HWND follow,
                     const std::wstring& path) {
  if (running_) return false;
  if (thread_.joinable()) thread_.join();
  const SIZE size = VideoSize(area.right - area.left, area.bottom - area.top);
  if (size.cx < 64 || size.cy < 64) return false;
  owner_ = owner;
  message_ = message;
  area_ = area;
  follow_ = follow;
  path_ = path;
  stop_ = paused_ = false;
  time_ = 0;
  running_ = true;
  thread_ = std::thread([this] { Run(); });
  return true;
}

void Recorder::Finish() {
  stop_ = true;
  if (thread_.joinable()) thread_.join();
}

RECT Recorder::area() const {
  RECT r = area_, now;
  if (follow_ && !::IsIconic(follow_) && FrameOf(follow_, &now)) {
    r.right += now.left - r.left;
    r.bottom += now.top - r.top;
    r.left = now.left;
    r.top = now.top;
  }
  return r;
}

void Recorder::Run() {
  Outcome outcome = kFailed;
  if (SUCCEEDED(::CoInitializeEx(nullptr, COINIT_MULTITHREADED))) {
    if (SUCCEEDED(::MFStartup(MF_VERSION, MFSTARTUP_LITE))) {
      ::timeBeginPeriod(1);
      outcome = Record();
      ::timeEndPeriod(1);
      ::MFShutdown();
    }
    ::CoUninitialize();
  }
  if (outcome == kFailed) ::DeleteFileW(path_.c_str());
  running_ = false;
  ::PostMessageW(owner_, message_, outcome, 0);
}

Outcome Recorder::Record() {
  const SIZE full = {area_.right - area_.left, area_.bottom - area_.top};
  const SIZE size = VideoSize(full.cx, full.cy);
  // Without scaling, an odd last row or column is left out.
  const SIZE part = size.cx + 1 >= full.cx && size.cy + 1 >= full.cy ? size : full;
  Grabber grabber(size);
  if (!grabber.ready()) return kFailed;
  Ptr<IMFSinkWriter> writer;
  DWORD stream = 0;
  bool hardware = true;
  const auto open = [&] {
    writer.reset();
    ::DeleteFileW(path_.c_str());
    return OpenWriter(path_, size, hardware, writer.out(), &stream);
  };
  // A graphics card can take a second to start. The first pictures wait for it here.
  // Not every PC has an encoder in its graphics card, or one that takes this size.
  std::atomic<bool> opened{false};
  bool usable = false;
  std::thread opener([&] {
    const bool com = SUCCEEDED(::CoInitializeEx(nullptr, COINIT_MULTITHREADED));
    usable = open();
    if (!usable) {
      hardware = false;
      usable = open();
    }
    if (com) ::CoUninitialize();
    opened = true;
  });
  const size_t bytes = static_cast<size_t>(size.cx) * size.cy * 4;
  const size_t most = std::max<size_t>(2, kMaxWaiting / (bytes * 3 / 8));
  std::vector<Ptr<IMFSample>> waiting;
  int pictures = 0;
  const auto write_waiting = [&] {
    if (opener.joinable()) opener.join();
    for (auto& w : waiting) {
      if (!usable) break;
      if (SUCCEEDED(writer->WriteSample(stream, w.get()))) {
        ++pictures;
        continue;
      }
      // A bad driver shows at the first pictures. The recording goes on without it.
      // Later, for example on a full disk, the file so far is worth more.
      if (!hardware || pictures > 2 * kFps) {
        usable = false;
        break;
      }
      hardware = false;
      usable = open() && SUCCEEDED(w->SetSampleTime(0)) &&
               SUCCEEDED(writer->WriteSample(stream, w.get()));
    }
    waiting.clear();
    return usable;
  };
  // False when the file can't take any more.
  const auto add = [&](const uint8_t* bgra, int64_t time) {
    if (!opened && waiting.size() >= most) return true;
    Ptr<IMFSample> sample = MakeSample(bgra, size, time);
    if (!sample.get()) return false;
    waiting.push_back(std::move(sample));
    return !opened || write_waiting();
  };
  bool any = false, broken = false;
  int64_t start = Now(), next = start, written = -kSecond;
  int64_t frame = kSecond / kFps;
  std::vector<uint8_t> last;
  while (!stop_) {
    if (follow_ && !::IsWindow(follow_)) break;
    if (paused_) {
      const int64_t from = Now();
      while (paused_ && !stop_) ::Sleep(20);
      start += Now() - from;
      next = Now();
      continue;
    }
    const int64_t began = Now(), time = began - start;
    // A minimized window or a locked screen can't be copied. The last picture stays.
    if (!follow_ || !::IsIconic(follow_)) {
      RECT from = area_;
      if (follow_) FrameOf(follow_, &from);
      any = grabber.Grab(from, part) || any;
    }
    if (any) {
      // A picture that is still the same needs no work. Players hold the last one.
      if (time - written >= kSecond / 2 || last.size() != bytes ||
          std::memcmp(last.data(), grabber.bits(), bytes) != 0) {
        if (!add(grabber.bits(), time)) {
          broken = true;
          break;
        }
        written = time;
        last.assign(grabber.bits(), grabber.bits() + bytes);
      }
      time_ = time + kSecond / kFps;
    } else if (time > 3 * kSecond) {
      break;
    }
    // A slow PC gets fewer pictures a second, down to 8, so that at least a third of the
    // time stays free for other programs.
    const int64_t work = Now() - began;
    frame += (std::clamp<int64_t>(work * 3 / 2, kSecond / kFps, kSecond / 8) - frame) / 8;
    next += frame;
    const int64_t wait = next - Now();
    if (wait > 0) {
      ::Sleep(static_cast<DWORD>(wait / 10000));
    } else {
      next = Now();
      ::Sleep(1);
    }
  }
  if (any && !broken && time_ - kSecond / kFps > written) {
    // So that the video is as long as the recording.
    broken = !add(last.data(), time_ - kSecond / kFps);
  }
  if (!write_waiting() && !broken) broken = true;
  if (!any || !writer.get() || FAILED(writer->Finalize())) return kFailed;
  return broken ? kCutShort : kSaved;
}

namespace {
constexpr wchar_t kClass[] = L"CopyleafRecorder";
constexpr DWORD kHidden = 0x11;  // WDA_EXCLUDEFROMCAPTURE
constexpr COLORREF kPanel = RGB(19, 32, 28), kText = RGB(232, 240, 236),
                   kGreen = RGB(95, 208, 170), kRed = RGB(255, 92, 92);
constexpr int kBarWidth = 268, kBarHeight = 48, kLine = 3;
enum { kPause = 1, kStop = 2 };
}  // namespace

void Controls::Show(Recorder* recorder, bool frame) {
  Hide();
  recorder_ = recorder;
  HINSTANCE app = ::GetModuleHandleW(nullptr);
  WNDCLASSW c = {};
  c.lpfnWndProc = Proc;
  c.hInstance = app;
  c.lpszClassName = kClass;
  c.hCursor = ::LoadCursorW(nullptr, IDC_ARROW);
  ::RegisterClassW(&c);  // Fails when it is there already, which is fine.

  const RECT a = recorder->area();
  MONITORINFO m = {};
  m.cbSize = sizeof(m);
  ::GetMonitorInfoW(::MonitorFromRect(&a, MONITOR_DEFAULTTONEAREST), &m);
  bar_ = ::CreateWindowExW(
      WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE, kClass,
      L"Copyleaf recording", WS_POPUP | WS_CLIPCHILDREN, m.rcWork.left,
      m.rcWork.top, 10, 10, nullptr, nullptr, app, this);
  if (!bar_) return;
  dpi_ = ::GetDpiForWindow(bar_);
  auto px = [this](int v) { return ::MulDiv(v, dpi_, 96); };
  const int w = px(kBarWidth), h = px(kBarHeight), gap = px(10);
  const int x = std::clamp<int>((a.left + a.right - w) / 2, m.rcWork.left,
                                std::max<int>(m.rcWork.left, m.rcWork.right - w));
  int y = a.bottom + gap;
  if (y + h > m.rcWork.bottom) y = a.top - gap - h;
  if (y < m.rcWork.top) y = m.rcWork.bottom - h - gap;
  font_ = ::CreateFontW(-px(14), 0, 0, 0, FW_SEMIBOLD, 0, 0, 0, DEFAULT_CHARSET,
                        0, 0, CLEARTYPE_QUALITY, 0, L"Segoe UI");
  for (const auto& [id, name, left] :
       {std::tuple{kPause, L"Pause", 94}, std::tuple{kStop, L"Stop", 182}}) {
    ::CreateWindowExW(0, L"BUTTON", name, WS_CHILD | WS_VISIBLE | BS_OWNERDRAW,
                      px(left), px(8), px(78), h - px(16), bar_,
                      reinterpret_cast<HMENU>(static_cast<INT_PTR>(id)), app,
                      nullptr);
  }
  ::SetWindowDisplayAffinity(bar_, kHidden);
  const DWORD round = 2;
  ::DwmSetWindowAttribute(bar_, 33, &round, sizeof(round));
  ::SetWindowPos(bar_, HWND_TOPMOST, x, y, w, h, SWP_NOACTIVATE | SWP_SHOWWINDOW);
  if (frame) {
    frame_ = ::CreateWindowExW(
        WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_LAYERED |
            WS_EX_TRANSPARENT,
        kClass, L"", WS_POPUP, 0, 0, 0, 0, nullptr, nullptr, app, this);
    ::SetLayeredWindowAttributes(frame_, 0, 255, LWA_ALPHA);
    ::SetWindowDisplayAffinity(frame_, kHidden);
    last_ = {};
  }
  Tick();
  ::SetTimer(bar_, 1, 100, nullptr);
}

void Controls::Hide() {
  if (bar_) ::DestroyWindow(bar_);
  if (frame_) ::DestroyWindow(frame_);
  if (font_) ::DeleteObject(font_);
  bar_ = frame_ = nullptr;
  font_ = nullptr;
  recorder_ = nullptr;
}

void Controls::Tick() {
  if (!recorder_) return;
  const RECT r = {0, 0, ::MulDiv(90, dpi_, 96), ::MulDiv(kBarHeight, dpi_, 96)};
  ::InvalidateRect(bar_, &r, FALSE);
  if (!frame_) return;
  RECT a = recorder_->area();
  if (::EqualRect(&a, &last_)) return;
  last_ = a;
  ::InflateRect(&a, kLine, kLine);
  const int w = a.right - a.left, h = a.bottom - a.top;
  HRGN ring = ::CreateRectRgn(0, 0, w, h);
  HRGN hole = ::CreateRectRgn(kLine, kLine, w - kLine, h - kLine);
  ::CombineRgn(ring, ring, hole, RGN_DIFF);
  ::DeleteObject(hole);
  ::SetWindowRgn(frame_, ring, TRUE);  // Windows owns the region now.
  ::SetWindowPos(frame_, HWND_TOPMOST, a.left, a.top, w, h,
                 SWP_NOACTIVATE | SWP_SHOWWINDOW);
}

LRESULT CALLBACK Controls::Proc(HWND w, UINT message, WPARAM wparam,
                                LPARAM lparam) {
  if (message == WM_NCCREATE) {
    ::SetWindowLongPtrW(
        w, GWLP_USERDATA,
        reinterpret_cast<LONG_PTR>(
            reinterpret_cast<CREATESTRUCTW*>(lparam)->lpCreateParams));
  }
  auto* self = reinterpret_cast<Controls*>(::GetWindowLongPtrW(w, GWLP_USERDATA));
  if (!self || !self->recorder_) return ::DefWindowProcW(w, message, wparam, lparam);
  switch (message) {
    case WM_ERASEBKGND:
      return 1;
    case WM_PAINT: {
      PAINTSTRUCT p;
      HDC dc = ::BeginPaint(w, &p);
      if (w == self->bar_) {
        self->Paint(dc);
      } else {
        HBRUSH b = ::CreateSolidBrush(kGreen);
        RECT r;
        ::GetClientRect(w, &r);
        ::FillRect(dc, &r, b);
        ::DeleteObject(b);
      }
      ::EndPaint(w, &p);
      return 0;
    }
    case WM_DRAWITEM:
      self->PaintButton(*reinterpret_cast<DRAWITEMSTRUCT*>(lparam));
      return TRUE;
    case WM_COMMAND:
      if (LOWORD(wparam) == kStop) {
        self->recorder_->Stop();
      } else if (LOWORD(wparam) == kPause) {
        const bool on = !self->recorder_->paused();
        self->recorder_->SetPaused(on);
        ::SetWindowTextW(reinterpret_cast<HWND>(lparam), on ? L"Resume" : L"Pause");
      }
      return 0;
    case WM_TIMER:
      self->Tick();
      return 0;
    case WM_NCHITTEST:
      return HTCAPTION;  // Drag it anywhere. The buttons are windows of their own.
    case WM_CLOSE:
      self->recorder_->Stop();
      return 0;
  }
  return ::DefWindowProcW(w, message, wparam, lparam);
}

void Controls::Paint(HDC dc) {
  auto px = [this](int v) { return ::MulDiv(v, dpi_, 96); };
  const int w = px(kBarWidth), h = px(kBarHeight);
  HDC mem = ::CreateCompatibleDC(dc);
  HBITMAP bmp = ::CreateCompatibleBitmap(dc, w, h);
  HGDIOBJ old = ::SelectObject(mem, bmp);
  HBRUSH panel = ::CreateSolidBrush(kPanel);
  const RECT all = {0, 0, w, h};
  ::FillRect(mem, &all, panel);
  ::DeleteObject(panel);
  const bool paused = recorder_->paused();
  HBRUSH dot = ::CreateSolidBrush(paused ? RGB(130, 145, 139) : kRed);
  HGDIOBJ old_brush = ::SelectObject(mem, dot);
  HGDIOBJ old_pen = ::SelectObject(mem, ::GetStockObject(NULL_PEN));
  ::Ellipse(mem, px(14), h / 2 - px(5), px(24), h / 2 + px(5));
  ::SelectObject(mem, old_brush);
  ::SelectObject(mem, old_pen);
  ::DeleteObject(dot);
  wchar_t time[32];
  const int s = recorder_->seconds();
  if (s < 3600) {
    ::swprintf(time, 32, L"%d:%02d", s / 60, s % 60);
  } else {
    ::swprintf(time, 32, L"%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60);
  }
  HGDIOBJ old_font = ::SelectObject(mem, font_);
  ::SetBkMode(mem, TRANSPARENT);
  ::SetTextColor(mem, kText);
  RECT r = {px(32), 0, px(94), h};
  ::DrawTextW(mem, time, -1, &r, DT_SINGLELINE | DT_VCENTER | DT_LEFT);
  ::SelectObject(mem, old_font);
  ::BitBlt(dc, 0, 0, w, h, mem, 0, 0, SRCCOPY);
  ::SelectObject(mem, old);
  ::DeleteObject(bmp);
  ::DeleteDC(mem);
}

void Controls::PaintButton(const DRAWITEMSTRUCT& d) {
  const bool stop = d.CtlID == kStop, down = (d.itemState & ODS_SELECTED) != 0;
  HBRUSH back = ::CreateSolidBrush(kPanel);
  ::FillRect(d.hDC, &d.rcItem, back);
  ::DeleteObject(back);
  HBRUSH fill = ::CreateSolidBrush(
      stop ? (down ? RGB(70, 176, 142) : kGreen)
           : (down ? RGB(34, 52, 46) : RGB(43, 64, 57)));
  HGDIOBJ old_brush = ::SelectObject(d.hDC, fill);
  HGDIOBJ old_pen = ::SelectObject(d.hDC, ::GetStockObject(NULL_PEN));
  const int round = ::MulDiv(12, dpi_, 96);
  ::RoundRect(d.hDC, d.rcItem.left, d.rcItem.top, d.rcItem.right,
              d.rcItem.bottom, round, round);
  ::SelectObject(d.hDC, old_brush);
  ::SelectObject(d.hDC, old_pen);
  ::DeleteObject(fill);
  wchar_t name[16];
  ::GetWindowTextW(d.hwndItem, name, 16);
  HGDIOBJ old_font = ::SelectObject(d.hDC, font_);
  ::SetBkMode(d.hDC, TRANSPARENT);
  ::SetTextColor(d.hDC, stop ? RGB(8, 28, 22) : kText);
  RECT r = d.rcItem;
  ::DrawTextW(d.hDC, name, -1, &r, DT_SINGLELINE | DT_VCENTER | DT_CENTER);
  ::SelectObject(d.hDC, old_font);
}

}  // namespace rec
