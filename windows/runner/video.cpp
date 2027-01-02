#include "video.h"

#include "worker.h"

#include <windows.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Graphics.Imaging.h>
#include <winrt/Windows.Media.Editing.h>
#include <winrt/Windows.Media.MediaProperties.h>
#include <winrt/Windows.Media.Transcoding.h>
#include <winrt/Windows.Storage.Streams.h>
#include <winrt/Windows.Storage.h>

#include <algorithm>
#include <chrono>
#include <memory>
#include <utility>

namespace video {
namespace {
using namespace winrt::Windows;
using Media::Editing::MediaClip;
using Media::Editing::MediaComposition;
using std::chrono::milliseconds;

MediaClip Open(const std::wstring& path) {
  return MediaClip::CreateFromFileAsync(
             Storage::StorageFile::GetFileFromPathAsync(path).get())
      .get();
}

int64_t Milliseconds(Foundation::TimeSpan t) {
  return std::chrono::duration_cast<milliseconds>(t).count();
}

// Runs `work` in the background. It counts as failed when it throws.
template <typename T>
void Run(std::function<T()> work, std::function<void(bool, T)> done) {
  struct Job {
    T value{};
    bool ok = false;
  };
  auto job = std::make_shared<Job>();
  RunLater(
      [job, work = std::move(work)] {
        try {
          job->value = work();
          job->ok = true;
        } catch (const winrt::hresult_error&) {
        } catch (const std::exception&) {
        }
      },
      [job, done = std::move(done)] { done(job->ok, std::move(job->value)); });
}
}  // namespace

void Length(std::wstring path, std::function<void(bool, int64_t)> done) {
  Run<int64_t>([path] { return Milliseconds(Open(path).OriginalDuration()); },
               std::move(done));
}

void Frame(std::wstring path, int64_t at, int width,
           std::function<void(bool, std::vector<uint8_t>)> done) {
  Run<std::vector<uint8_t>>(
      [path, at, width] {
        MediaClip clip = Open(path);
        MediaComposition all;
        all.Clips().Append(clip);
        const int64_t length = Milliseconds(clip.OriginalDuration());
        const int64_t time = at < 0 ? std::min<int64_t>(1000, length / 10)
                                    : std::min(at, length);
        auto stream = all.GetThumbnailAsync(
                             milliseconds(time), width, 0,
                             at < 0 ? Media::Editing::VideoFramePrecision::NearestKeyFrame
                                    : Media::Editing::VideoFramePrecision::NearestFrame)
                          .get();
        const auto size = static_cast<uint32_t>(stream.Size());
        Storage::Streams::DataReader reader(stream.GetInputStreamAt(0));
        reader.LoadAsync(size).get();
        std::vector<uint8_t> out(size);
        reader.ReadBytes(out);
        return out;
      },
      std::move(done));
}

void Cut(std::wstring path, int64_t start, int64_t end, std::wstring to,
         std::function<void(bool)> done) {
  Run<bool>(
      [path, start, end, to] {
        MediaClip clip = Open(path);
        const int64_t length = Milliseconds(clip.OriginalDuration());
        clip.TrimTimeFromStart(milliseconds(std::clamp<int64_t>(start, 0, length)));
        clip.TrimTimeFromEnd(milliseconds(std::clamp<int64_t>(length - end, 0, length)));
        MediaComposition all;
        all.Clips().Append(clip);
        const size_t cut = to.find_last_of(L'\\');
        auto folder =
            Storage::StorageFolder::GetFolderFromPathAsync(to.substr(0, cut)).get();
        auto file = folder
                        .CreateFileAsync(to.substr(cut + 1),
                                         Storage::CreationCollisionOption::FailIfExists)
                        .get();
        // The same size and quality as before.
        auto profile = Media::MediaProperties::MediaEncodingProfile::CreateFromFileAsync(
                           Storage::StorageFile::GetFileFromPathAsync(path).get())
                           .get();
        const auto r = all.RenderToFileAsync(
                              file, Media::Editing::MediaTrimmingPreference::Precise,
                              profile)
                           .get();
        if (r != Media::Transcoding::TranscodeFailureReason::None) {
          file.DeleteAsync().get();
          return false;
        }
        return true;
      },
      [done = std::move(done)](bool ok, bool saved) { done(ok && saved); });
}

}  // namespace video
