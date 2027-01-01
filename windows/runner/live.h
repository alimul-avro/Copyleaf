#ifndef RUNNER_LIVE_H_
#define RUNNER_LIVE_H_

#include <windows.h>

#include <string>
#include <vector>

#include "clip_native.h"

// Shows translations over a part of the screen, with a small bar below it. Neither window takes
// the focus, and neither is in pictures of the screen, so the original can be read again and
// again. Everything that the bar says comes from the app.
class Live {
 public:
  struct Block {
    RECT place;  // In pixels of the area.
    int line;    // The height of one line of the original.
    std::wstring text;
    bool right_to_left;
    COLORREF ground, ink;  // Found in the picture.
  };
  struct Button {
    std::wstring name;
    std::vector<std::wstring> menu;  // Empty for a simple button.
    int chosen = -1;
    RECT place = {};
  };

  ~Live() { Stop(); }
  // False when Windows is too old to leave the windows out of pictures. Then `text` in Show is the
  // only way to show a translation.
  bool Start(HWND owner, UINT message, const RECT& area, bool dark);
  void Stop();
  bool running() const { return bar_ != nullptr; }

  // Takes a picture of the area. False when nothing that matters is different from the last
  // one that was taken, unless `always` is set.
  bool Shot(bool always, clip::Pixels* out);
  void Show(std::vector<Block> blocks, const std::wstring& text, std::vector<Button> buttons);

 private:
  static LRESULT CALLBACK BarProc(HWND, UINT, WPARAM, LPARAM);
  static LRESULT CALLBACK CoverProc(HWND, UINT, WPARAM, LPARAM);
  void Arrange();
  void PaintBar(HDC dc);
  void PaintCover(HDC dc);
  void FindColors(Block* b) const;
  void Press(int button);
  int Px(int v) const { return ::MulDiv(v, dpi_, 96); }

  HWND bar_ = nullptr, cover_ = nullptr, owner_ = nullptr;
  UINT message_ = 0, dpi_ = 96;
  RECT area_ = {};
  bool dark_ = false, moved_ = false;
  bool menu_ = false;  // A menu of the bar is open, or still fades.
  int chosen_button_ = -1, chosen_item_ = 0;
  int small_changes_ = 0;
  clip::Pixels last_;
  std::vector<Block> blocks_;
  std::vector<Button> buttons_;
  std::wstring text_;
  RECT text_place_ = {};
};

#endif  // RUNNER_LIVE_H_
