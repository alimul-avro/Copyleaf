#include "ocr.h"

#include "worker.h"

#include <windows.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Globalization.h>
#include <winrt/Windows.Graphics.Imaging.h>
#include <winrt/Windows.Media.Ocr.h>
#include <winrt/Windows.Storage.Streams.h>

#include <algorithm>
#include <memory>
#include <utility>

namespace ocr {
namespace {

std::string Run(const std::vector<uint8_t>& image, bool* ok) {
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
  const uint32_t w = decoder.PixelWidth(), h = decoder.PixelHeight();
  const uint32_t max = Media::Ocr::OcrEngine::MaxImageDimension();
  // Windows finds nothing in a picture that is only one line of text high, and reads
  // small screen text better at twice the size.
  double f = std::max(2.0, 80.0 / std::max(1u, std::min(w, h)));
  f = std::min(f, static_cast<double>(max) / std::max(1u, std::max(w, h)));
  if (f != 1) {
    scale.ScaledWidth(std::max(1u, static_cast<uint32_t>(w * f)));
    scale.ScaledHeight(std::max(1u, static_cast<uint32_t>(h * f)));
    // Smooth edges. The default repeats pixels, which makes letters harder to read.
    scale.InterpolationMode(Graphics::Imaging::BitmapInterpolationMode::Cubic);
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

void Recognize(std::vector<uint8_t> image,
               std::function<void(bool, const std::string&)> done) {
  struct Job {
    std::vector<uint8_t> image;
    std::string text;
    bool ok = false;
  };
  auto job = std::make_shared<Job>();
  job->image = std::move(image);
  RunLater(
      [job] {
        try {
          job->text = Run(job->image, &job->ok);
        } catch (const winrt::hresult_error&) {
          job->text = "The text in this picture can't be read.";
        }
      },
      [job, done = std::move(done)] { done(job->ok, job->text); });
}

}  // namespace ocr
