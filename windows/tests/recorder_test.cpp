// Records a small window for about two seconds and reads the video back.
#include <mfapi.h>
#include <mfidl.h>
#include <mfreadwrite.h>

#include <cstdio>
#include <cstdlib>

#include "../runner/recorder.h"

static int failures = 0;
#define CHECK(x) \
  do { if (!(x)) { ++failures; std::printf("FAILED line %d: %s\n", __LINE__, #x); } } while (0)

static void Pump(DWORD ms) {
  const ULONGLONG end = ::GetTickCount64() + ms;
  while (::GetTickCount64() < end) {
    MSG m;
    while (::PeekMessageW(&m, nullptr, 0, 0, PM_REMOVE)) ::DispatchMessageW(&m);
    ::Sleep(5);
    if (HWND w = ::FindWindowW(L"CopyleafColors", nullptr)) ::InvalidateRect(w, nullptr, FALSE);
  }
}

// The top left is red and the rest is blue, so a picture that is upside down shows.
static LRESULT CALLBACK Colors(HWND w, UINT m, WPARAM a, LPARAM b) {
  if (m != WM_PAINT) return ::DefWindowProcW(w, m, a, b);
  PAINTSTRUCT p;
  HDC dc = ::BeginPaint(w, &p);
  static int step = 0;
  step = (step + 5) % 100;
  RECT all, corner = {0, 0, 200, 100}, moving = {300 + step, 300, 340 + step, 340};
  ::GetClientRect(w, &all);
  HBRUSH blue = ::CreateSolidBrush(RGB(0, 0, 255)), red = ::CreateSolidBrush(RGB(255, 0, 0));
  ::FillRect(dc, &all, blue);
  ::FillRect(dc, &corner, red);
  ::FillRect(dc, &moving, red);
  ::DeleteObject(blue);
  ::DeleteObject(red);
  ::EndPaint(w, &p);
  return 0;
}

static void ReadBack(const wchar_t* path, UINT32 w, UINT32 h) {
  IMFSourceReader* reader = nullptr;
  CHECK(SUCCEEDED(::MFCreateSourceReaderFromURL(path, nullptr, &reader)));
  if (!reader) return;
  IMFMediaType *want = nullptr, *got = nullptr;
  ::MFCreateMediaType(&want);
  want->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
  want->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_NV12);
  const DWORD video = static_cast<DWORD>(MF_SOURCE_READER_FIRST_VIDEO_STREAM);
  CHECK(SUCCEEDED(reader->SetCurrentMediaType(video, nullptr, want)));
  reader->GetNativeMediaType(video, 0, &got);
  UINT32 vw = 0, vh = 0;
  ::MFGetAttributeSize(got, MF_MT_FRAME_SIZE, &vw, &vh);
  CHECK(vw == w && vh == h);
  int frames = 0;
  LONGLONG last = 0;
  for (;;) {
    DWORD flags = 0;
    LONGLONG time = 0;
    IMFSample* s = nullptr;
    if (FAILED(reader->ReadSample(video, 0, nullptr, &flags, &time, &s))) break;
    if (s) {
      last = time;
      if (++frames == 10) {
        IMFMediaBuffer* buffer = nullptr;
        BYTE* d = nullptr;
        s->ConvertToContiguousBuffer(&buffer);
        buffer->Lock(&d, nullptr, nullptr);
        // Brightness of red is about 63 and of blue about 32 in BT.709.
        const int a = d[50 * w + 100], c = d[200 * w + 100];
        std::printf("brightness %d and %d\n", a, c);
        CHECK(std::abs(a - 63) < 10 && std::abs(c - 32) < 10);
        buffer->Unlock();
        buffer->Release();
      }
      s->Release();
    }
    if (flags & MF_SOURCE_READERF_ENDOFSTREAM) break;
  }
  std::printf("%d frames, %.2f s\n", frames, last / 1e7);
  CHECK(frames > 25);  // The window changes all the time.
  CHECK(last > 13000000 && last < 21000000);  // The pause isn't in it.
  got->Release();
  want->Release();
  reader->Release();
}

int main() {
  ::SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
  const SIZE odd = rec::VideoSize(641, 481), big = rec::VideoSize(7680, 4320);
  CHECK(odd.cx == 640 && odd.cy == 480);
  CHECK(big.cx == 4096 && big.cy == 2304);
  const uint8_t white[16] = {255, 255, 255, 255, 255, 255, 255, 255,
                             255, 255, 255, 255, 255, 255, 255, 255};
  uint8_t yuv[6];
  rec::ToNv12(white, 2, 2, yuv);
  CHECK(yuv[0] == 235 && yuv[3] == 235 && yuv[4] == 128 && yuv[5] == 128);

  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  WNDCLASSW c = {};
  c.lpfnWndProc = Colors;
  c.lpszClassName = L"CopyleafColors";
  ::RegisterClassW(&c);
  HWND w = ::CreateWindowExW(WS_EX_TOPMOST | WS_EX_TOOLWINDOW, c.lpszClassName, L"", WS_POPUP | WS_VISIBLE,
                             100, 100, 641, 401, nullptr, nullptr, nullptr, nullptr);
  Pump(400);
  wchar_t path[MAX_PATH];
  ::GetTempPathW(MAX_PATH, path);
  wcscat_s(path, L"copyleaf-recorder-test.mp4");
  RECT area;
  CHECK(rec::FrameOf(w, &area));
  rec::Recorder r;
  rec::Controls bar;
  CHECK(r.Start(w, WM_APP, area, w, path));
  CHECK(!r.Start(w, WM_APP, area, w, path));
  bar.Show(&r, true);
  Pump(1000);
  ::SetWindowPos(w, nullptr, 160, 140, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
  r.SetPaused(true);
  Pump(700);
  r.SetPaused(false);
  Pump(900);
  r.Finish();
  bar.Hide();
  CHECK(!r.running());
  ::MFStartup(MF_VERSION);
  ReadBack(path, 640, 400);

  // Closing the window ends the recording by itself.
  CHECK(r.Start(nullptr, WM_APP, area, w, path));
  Pump(500);
  ::DestroyWindow(w);
  Pump(1500);
  CHECK(!r.running());
  r.Finish();
  ::MFShutdown();
  ::DeleteFileW(path);
  std::printf(failures ? "%d failed\n" : "All passed\n", failures);
  return failures ? 1 : 0;
}
