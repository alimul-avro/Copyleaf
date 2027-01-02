#ifndef RUNNER_DRAG_H_
#define RUNNER_DRAG_H_

#include <windows.h>

#include <functional>
#include <string>

struct IDropTarget;

// Drag and drop of files between this window and other programs, such as Windows Explorer.
// Lists of files have one path in each line.
namespace drag {

// What happens over the window. The point is in pixels of the window. `paths` is only set for
// a drop.
struct Event {
  enum class Kind { kOver, kLeave, kDrop } kind;
  POINT at = {};
  bool shift = false;
  std::wstring paths;
};

// Takes files that are dropped on the window until Stop.
class Target {
 public:
  ~Target() { Stop(); }
  void Start(HWND window, std::function<void(const Event&)> on_event);
  void Stop();
  // Whether the place under the mouse takes files. The app answers after each event.
  void Accept(bool yes);

 private:
  HWND window_ = nullptr;
  IDropTarget* target_ = nullptr;
};

// Gives files to other programs while the mouse button is down. Returns when it goes up.
void Out(HWND window, const std::wstring& paths);

// The folder that Windows Explorer or the desktop shows under the mouse. Empty without one.
std::wstring FolderUnderMouse();

}  // namespace drag

#endif  // RUNNER_DRAG_H_
