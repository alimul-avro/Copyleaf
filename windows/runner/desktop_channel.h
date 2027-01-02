#ifndef RUNNER_DESKTOP_CHANNEL_H_
#define RUNNER_DESKTOP_CHANNEL_H_

#include <flutter/flutter_engine.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>

#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "bubble.h"
#include "clip_native.h"
#include "drag.h"
#include "live.h"
#include "recorder.h"

// Connects the app to Windows: clipboard, shortcuts, tray icon and the three shapes of
// the window (normal, paste menu at the cursor, screenshot overlay).
class DesktopChannel {
 public:
  DesktopChannel(HWND window, flutter::FlutterEngine* engine);
  ~DesktopChannel();

  // Returns a value when the message is fully handled.
  std::optional<LRESULT> HandleMessage(UINT message, WPARAM wparam,
                                       LPARAM lparam);

  // Sent by a second copy of the app before it exits.
  static UINT ShowMessage();

 private:
  using Value = flutter::EncodableValue;
  using Result = flutter::MethodResult<Value>;
  enum class Shape { kMain, kPopup, kOverlay };

  void Handle(const flutter::MethodCall<Value>& call,
              std::unique_ptr<Result> result);
  void Send(const char* method, Value value = Value());
  void ShowMain();
  void ShowPopup(int width, int height);
  void ShowOverlay(const RECT& area);
  // Leaves the popup or overlay and puts the normal window back as it was.
  void Restore(bool show);
  void Reshape(Shape shape, const RECT& r);
  void AddTrayIcon();
  void TrayMenu();
  void SetHotkeys(const flutter::EncodableList& keys, Result* result);
  HWND PasteTarget() const;
  // Hides this window and brings back the one that was in front before it.
  HWND StepAside();
  bool Record(const flutter::EncodableMap& what);
  void Recorded(WPARAM outcome);
  void TakeDrops();
  void DragOut();
  void ShowLive(const flutter::EncodableMap& what);

  static void CALLBACK OnForeground(HWINEVENTHOOK, DWORD, HWND hwnd, LONG, LONG,
                                    DWORD, DWORD);
  static HWND last_target_;

  // Keeps this window from taking the focus back after it gave it away.
  void YieldFocus();
  static LRESULT CALLBACK OnCbt(int code, WPARAM wparam, LPARAM lparam);
  static HWND own_window_;
  static ULONGLONG yield_until_;

  HWND window_;
  flutter::FlutterEngine* engine_;
  std::unique_ptr<flutter::MethodChannel<Value>> channel_;
  HWINEVENTHOOK hook_ = nullptr;
  HHOOK cbt_hook_ = nullptr;
  UINT taskbar_created_;
  DWORD own_sequence_ = 0;
  int clipboard_waits_ = 0;
  std::vector<int> hotkeys_;
  Shape shape_ = Shape::kMain;
  WINDOWPLACEMENT placement_ = {};
  LONG_PTR style_ = 0;
  LONG_PTR ex_style_ = 0;
  bool was_visible_ = false;
  bool taking_ = false;
  HWND above_ = nullptr;  // The window in front before the popup.
  bool paused_ = false;
  bool quitting_ = false;
  rec::Recorder recorder_;
  rec::Controls controls_;
  std::shared_ptr<clip::Pixels> shot_;  // What the overlay shows.
  Bubble bubble_;
  Live live_;
  drag::Target drops_;
  std::wstring dragged_;  // The files that leave the window.
  std::wstring notified_;  // The file that the last bubble was about.
  bool dark_ = false;
};

#endif  // RUNNER_DESKTOP_CHANNEL_H_
