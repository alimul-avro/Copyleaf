// Tests the clipboard code on its own. It replaces the content of the clipboard.
#include <algorithm>
#include <cstdio>

#include "../runner/clip_native.h"

static int failures = 0;
#define CHECK(x) \
  do { if (!(x)) { ++failures; std::printf("FAILED line %d: %s\n", __LINE__, #x); } } while (0)

static clip::Bytes B(const std::string& s) { return clip::Bytes(s.begin(), s.end()); }

int main() {
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  HWND w = ::CreateWindowW(L"STATIC", L"", 0, 0, 0, 0, 0, nullptr, nullptr, nullptr, nullptr);
  clip::Formats f;

  CHECK(clip::Write(w, {{"text", B("Hé\nline")}, {"html", B("<b>H\xC3\xA9</b>")}, {"rtf", B("{\\rtf1 x}")}}));
  CHECK(clip::Read(w, &f) == clip::ReadResult::kOk);
  CHECK(f["text"] == B("Hé\r\nline"));
  CHECK(f["html"] == B("<b>H\xC3\xA9</b>"));
  CHECK(f["rtf"] == B("{\\rtf1 x}"));

  CHECK(clip::Write(w, {{"files", B("C:\\a b.txt\nC:\\é.txt")}}));
  CHECK(clip::Read(w, &f) == clip::ReadResult::kOk);
  CHECK(f.size() == 1 && f["files"] == B("C:\\a b.txt\nC:\\é.txt"));

  clip::Pixels px;
  px.width = 3;
  px.height = 2;
  for (int i = 0; i < 6; ++i) for (int c : {i * 40, 10, 200 - i, 255}) px.bgra.push_back(static_cast<uint8_t>(c));
  clip::Bytes png;
  CHECK(clip::EncodePng(px, &png));
  CHECK(clip::Write(w, {{"png", png}}));
  CHECK(clip::Read(w, &f) == clip::ReadResult::kOk);
  CHECK(f["png"] == png);
  // Without the PNG format, the picture comes from the bitmap.
  ::OpenClipboard(w);
  HANDLE dib = ::GetClipboardData(CF_DIB);
  clip::Bytes copy(::GlobalSize(dib));
  memcpy(copy.data(), ::GlobalLock(dib), copy.size());
  ::GlobalUnlock(dib);
  ::EmptyClipboard();
  HGLOBAL h = ::GlobalAlloc(GMEM_MOVEABLE, copy.size());
  memcpy(::GlobalLock(h), copy.data(), copy.size());
  ::GlobalUnlock(h);
  ::SetClipboardData(CF_DIB, h);
  ::CloseClipboard();
  clip::Pixels back;
  CHECK(clip::Read(w, &f) == clip::ReadResult::kOk);
  CHECK(clip::DecodeImage(f["png"], &back));
  CHECK(back.width == 3 && back.height == 2 && back.bgra == px.bgra);
  CHECK(!clip::DecodeImage(B("junk"), &back));

  // A password manager's marker keeps the clip out.
  ::OpenClipboard(w);
  h = ::GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, 4);
  ::SetClipboardData(::RegisterClipboardFormatW(L"CanIncludeInClipboardHistory"), h);
  ::CloseClipboard();
  CHECK(clip::Read(w, &f) == clip::ReadResult::kPrivate);
  CHECK(f.empty());

  std::string s;
  CHECK(!clip::FromCfHtml("StartFragment:9\r\nEndFragment:2\r\n<b>", &s));
  CHECK(!clip::FromCfHtml("junk", &s));

  clip::Bytes sealed, open;
  CHECK(clip::Protect(B("key"), &sealed));
  CHECK(sealed != B("key") && clip::Unprotect(sealed, &open) && open == B("key"));
  CHECK(!clip::Unprotect(B("junk"), &open));

  RECT r;
  CHECK(clip::CaptureScreen(&r, &px) && clip::EncodePng(px, &png) && clip::DecodeImage(png, &back));
  CHECK(back.width == r.right - r.left && back.height == r.bottom - r.top);
  CHECK(clip::DecodeImage(clip::ToBmp(px), &back) && back.bgra == px.bgra);
  const clip::Pixels part = clip::Crop(px, {10, 20, 40, 60});
  CHECK(part.width == 30 && part.height == 40);
  CHECK(std::equal(part.bgra.begin(), part.bgra.begin() + 120, px.bgra.begin() + (20 * px.width + 10) * 4));
  CHECK(clip::Crop(px, {-5, -5, 10, 10}).width == 10 && clip::Crop(px, {-9, -9, -1, -1}).bgra.empty());

  HWND shown = ::CreateWindowW(L"STATIC", L"", WS_POPUP | WS_VISIBLE, 40, 50, 300, 200, nullptr, nullptr, nullptr, nullptr);
  CHECK(clip::CaptureWindow(shown, &back));
  CHECK(back.width == 300 && back.height == 200);
  ::DestroyWindow(shown);
  CHECK(!clip::CaptureWindow(nullptr, &back));

  // A Copyleaf that is in use on this PC keeps its own entry.
  const wchar_t* run = L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
  wchar_t before[1024];
  DWORD size = sizeof(before);
  const bool had = ::RegGetValueW(HKEY_CURRENT_USER, run, L"Copyleaf", RRF_RT_REG_SZ, nullptr, before, &size) == ERROR_SUCCESS;
  CHECK(clip::SetAutostart(true) && clip::Autostart());
  CHECK(clip::SetAutostart(false) && !clip::Autostart() && clip::SetAutostart(false));
  if (had) CHECK(::RegSetKeyValueW(HKEY_CURRENT_USER, run, L"Copyleaf", REG_SZ, before, size) == ERROR_SUCCESS);

  std::printf(failures ? "%d failed\n" : "all passed\n", failures);
  return failures != 0;
}
