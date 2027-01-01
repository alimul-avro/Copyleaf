#ifndef RUNNER_CLIP_NATIVE_H_
#define RUNNER_CLIP_NATIVE_H_

#include <windows.h>

#include <cstdint>
#include <map>
#include <string>
#include <utility>
#include <vector>

// Plain Win32 code with no Flutter in it, so it can be tested on its own.
namespace clip {

using Bytes = std::vector<uint8_t>;
// text and files (one path per line) are UTF-8, html is the copied fragment,
// rtf is raw RTF and png is a PNG file.
using Formats = std::map<std::string, Bytes>;

std::wstring Widen(const std::string& s);
std::string Narrow(const std::wstring& s);

enum class ReadResult { kOk, kEmpty, kPrivate, kBusy };

// kPrivate: the app that copied, such as a password manager, asked not to be recorded.
// With `raw`, a bitmap is left there without making a PNG file of it, which is slow.
struct Pixels;
ReadResult Read(HWND owner, Formats* out, Pixels* raw = nullptr);

// Writing takes two steps, because the first is slow for pictures and can run on any thread.
using Prepared = std::vector<std::pair<UINT, Bytes>>;
Prepared Prepare(const Formats& formats);
bool Put(HWND owner, const Prepared& data);
bool Write(HWND owner, const Formats& formats);

std::string ToCfHtml(const std::string& fragment);
bool FromCfHtml(const std::string& data, std::string* fragment);

// 32-bit top-down BGRA pixels.
struct Pixels {
  int width = 0;
  int height = 0;
  Bytes bgra;
};
bool EncodePng(const Pixels& pixels, Bytes* png);
bool DecodeImage(const Bytes& data, Pixels* out);
// The whole desktop across all monitors. `area` is its position.
bool CaptureScreen(RECT* area, Pixels* out);
// A part of the desktop.
bool CaptureArea(const RECT& area, Pixels* out);
// What the screen shows inside the frame of `window`, without its shadow.
bool CaptureWindow(HWND window, Pixels* out);
// The part of a picture inside `area`.
Pixels Crop(const Pixels& from, RECT area);
// Much faster than PNG, for a picture that is only shown.
Bytes ToBmp(const Pixels& pixels);

// Encrypts for the signed-in Windows user.
bool Protect(const Bytes& in, Bytes* out);
bool Unprotect(const Bytes& in, Bytes* out);

// Brings `target` to the front and presses Ctrl+V there.
bool PasteInto(HWND target);
// Asks the program in front to copy what is selected there. False when nothing was copied.
bool CopySelection();

bool SetAutostart(bool on);
bool Autostart();

void Speak(const std::wstring& text);
void StopSpeaking();

}  // namespace clip

#endif  // RUNNER_CLIP_NATIVE_H_
