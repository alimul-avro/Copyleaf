#include "ocr.h"

#include <windows.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Globalization.h>
#include <winrt/Windows.Graphics.Imaging.h>
#include <winrt/Windows.Media.Ocr.h>
#include <winrt/Windows.Storage.Streams.h>

#include <algorithm>
#include <memory>
#include <thread>
#include <utility>

namespace ocr {
namespace {

using Callback = std::function<void(bool, const std::string&)>;

struct Answer {
  bool ok = false;
  std::string text;
  Callback done;
};

constexpr UINT kDone = WM_APP + 1;

// A hidden window carries the answer back to the thread that asked.
LRESULT CALLBACK Proc(HWND w, UINT m, WPARAM wp, LPARAM lp) {
  if (m == kDone) {
    std::unique_ptr<Answer> a(reinterpret_cast<Answer*>(lp));
    ::DestroyWindow(w);
    a->done(a->ok, a->text);
    return 0;
  }
  return ::DefWindowProcW(w, m, wp, lp);
}

HWND MakeWindow() {
  static const ATOM atom = [] {
    WNDCLASSW c = {};
    c.lpfnWndProc = Proc;
    c.hInstance = ::GetModuleHandleW(nullptr);
    c.lpszClassName = L"CopyleafOcr";
    return ::RegisterClassW(&c);
  }();
  return ::CreateWindowW(MAKEINTATOM(atom), L"", 0, 0, 0, 0, 0, HWND_MESSAGE,
                         nullptr, ::GetModuleHandleW(nullptr), nullptr);
}

std::string Run(const std::vector<uint8_t>& image, const RECT& area, bool* ok) {
  using namespace winrt::Windows;
  using Graphics::Imaging::BitmapAlphaMode;
  using Graphics::Imaging::BitmapDecoder;
  using Graphics::Imaging::BitmapPixelFormat;
  auto engine = Media::Ocr::OcrEngine::TryCreateFromUserProfileLanguages();
  if (!engine) {
    return "Windows has no text recognition for your language. Add it in "
           "Settings, under Language.";
  }
  Storage::Streams::InMemoryRandomAccessStream stream;
  Storage::Streams::DataWriter writer(stream);
  writer.WriteBytes(winrt::array_view<const uint8_t>(
      image.data(), static_cast<uint32_t>(image.size())));
  writer.StoreAsync().get();
  writer.DetachStream();
  stream.Seek(0);
  auto decoder = BitmapDecoder::CreateAsync(stream).get();
  Graphics::Imaging::BitmapTransform scale;
  const uint32_t all_w = decoder.PixelWidth(), all_h = decoder.PixelHeight();
  const uint32_t x = std::min<uint32_t>(std::max<LONG>(0, area.left), all_w);
  const uint32_t y = std::min<uint32_t>(std::max<LONG>(0, area.top), all_h);
  const bool part = area.right > area.left && area.bottom > area.top && x < all_w && y < all_h;
  const uint32_t w = part ? std::min<uint32_t>(area.right - area.left, all_w - x) : all_w;
  const uint32_t h = part ? std::min<uint32_t>(area.bottom - area.top, all_h - y) : all_h;
  const uint32_t max = Media::Ocr::OcrEngine::MaxImageDimension();
  // Windows finds nothing in a picture that is only one line of text high, and reads
  // small screen text better at twice the size.
  double f = std::max(2.0, 80.0 / std::max(1u, std::min(w, h)));
  f = std::min(f, static_cast<double>(max) / std::max(1u, std::max(w, h)));
  if (f != 1) {
    scale.ScaledWidth(std::max(1u, static_cast<uint32_t>(all_w * f)));
    scale.ScaledHeight(std::max(1u, static_cast<uint32_t>(all_h * f)));
    // Smooth edges. The default repeats pixels, which makes letters harder to read.
    scale.InterpolationMode(Graphics::Imaging::BitmapInterpolationMode::Cubic);
  }
  if (part) {
    // The bounds count in pixels of the scaled picture.
    Graphics::Imaging::BitmapBounds b;
    b.X = static_cast<uint32_t>(x * f);
    b.Y = static_cast<uint32_t>(y * f);
    b.Width = std::max(1u, static_cast<uint32_t>(w * f));
    b.Height = std::max(1u, static_cast<uint32_t>(h * f));
    b.Width = std::min(b.Width, static_cast<uint32_t>(all_w * f) - b.X);
    b.Height = std::min(b.Height, static_cast<uint32_t>(all_h * f) - b.Y);
    scale.Bounds(b);
  }
  auto bitmap =
      decoder
          .GetSoftwareBitmapAsync(
              BitmapPixelFormat::Bgra8, BitmapAlphaMode::Premultiplied, scale,
              Graphics::Imaging::ExifOrientationMode::RespectExifOrientation,
              Graphics::Imaging::ColorManagementMode::DoNotColorManage)
          .get();
  auto found = engine.RecognizeAsync(bitmap).get();
  std::string out;
  for (const auto& line : found.Lines()) {
    if (!out.empty()) out += '\n';
    out += winrt::to_string(line.Text());
  }
  *ok = !out.empty();
  return out.empty() ? "There is no readable text in this picture." : out;
}

}  // namespace

void Recognize(std::vector<uint8_t> image, RECT area, Callback done) {
  HWND window = MakeWindow();
  if (!window) return done(false, "Text recognition couldn't start.");
  std::thread([image = std::move(image), area, done = std::move(done), window] {
    auto answer = std::make_unique<Answer>();
    answer->done = done;
    winrt::init_apartment(winrt::apartment_type::multi_threaded);
    try {
      answer->text = Run(image, area, &answer->ok);
    } catch (const winrt::hresult_error&) {
      answer->text = "The text in this picture can't be read.";
    }
    winrt::uninit_apartment();
    Answer* raw = answer.release();
    if (!::PostMessageW(window, kDone, 0, reinterpret_cast<LPARAM>(raw))) {
      delete raw;
    }
  }).detach();
}

}  // namespace ocr
