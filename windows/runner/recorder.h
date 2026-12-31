#ifndef RUNNER_RECORDER_H_
#define RUNNER_RECORDER_H_

#include <windows.h>

#include <atomic>
#include <cstdint>
#include <string>
#include <thread>
#include <vector>

// Records a part of the screen as an MP4 video, without sound. Plain Win32 code with no
// Flutter in it, so it can be tested on its own.
namespace rec {

// Sent to the owner in wparam when a recording ends.
enum Outcome : WPARAM {
  kFailed = 0,  // There is no file.
  kSaved = 1,
  kCutShort = 2,  // Something went wrong, such as a full disk. The file has the first part.
};

class Recorder {
 public:
  ~Recorder() { Finish(); }

  // Records `area`, or `follow` where it goes when it isn't null. Posts `message` to
  // `owner` when the file is complete.
  bool Start(HWND owner, UINT message, const RECT& area, HWND follow,
             const std::wstring& path);
  // Returns at once. The message follows.
  void Stop() { stop_ = true; }
  // Stops and waits until the file is complete.
  void Finish();

  bool running() const { return running_; }
  bool paused() const { return paused_; }
  void SetPaused(bool on) { paused_ = on; }
  int seconds() const { return static_cast<int>(time_ / 10000000); }
  RECT area() const;
  const std::wstring& path() const { return path_; }

 private:
  void Run();
  Outcome Record();

  HWND owner_ = nullptr;
  UINT message_ = 0;
  RECT area_ = {};
  HWND follow_ = nullptr;
  std::wstring path_;
  std::thread thread_;
  std::atomic<bool> running_{false}, stop_{false}, paused_{false};
  std::atomic<int64_t> time_{0};  // Length so far, in units of 100 ns.
};

// The visible frame of a window, without its shadow.
bool FrameOf(HWND window, RECT* out);

// The size of the video for an area: even, and no larger than the encoder allows.
SIZE VideoSize(int width, int height);

// 32-bit top-down BGRA to NV12. Width and height are even.
void ToNv12(const uint8_t* bgra, int width, int height, uint8_t* out);

// The small bar with the time, Pause and Stop, and the line around the recorded area.
// Neither shows in the recording (Windows 10 version 2004 or later).
class Controls {
 public:
  ~Controls() { Hide(); }
  void Show(Recorder* recorder, bool frame);
  void Hide();

 private:
  static LRESULT CALLBACK Proc(HWND, UINT, WPARAM, LPARAM);
  void Paint(HDC dc);
  void PaintButton(const DRAWITEMSTRUCT& d);
  void Tick();

  Recorder* recorder_ = nullptr;
  HWND bar_ = nullptr;
  HWND frame_ = nullptr;
  HFONT font_ = nullptr;
  UINT dpi_ = 96;
  RECT last_ = {};
};

}  // namespace rec

#endif  // RUNNER_RECORDER_H_
