#ifndef RUNNER_CLIP_NATIVE_H_
#define RUNNER_CLIP_NATIVE_H_

#include <windows.h>

#include <cstdint>
#include <map>
#include <string>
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
ReadResult Read(HWND owner, Formats* out);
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
bool CaptureScreen(RECT* area, Bytes* png);
// What the screen shows inside the frame of `window`, without its shadow.
bool CaptureWindow(HWND window, Bytes* png);

// Encrypts for the signed-in Windows user.
bool Protect(const Bytes& in, Bytes* out);
bool Unprotect(const Bytes& in, Bytes* out);

// Brings `target` to the front and presses Ctrl+V there.
bool PasteInto(HWND target);

bool SetAutostart(bool on);
bool Autostart();

void Speak(const std::wstring& text);
void StopSpeaking();

}  // namespace clip

#endif  // RUNNER_CLIP_NATIVE_H_
