#ifndef RUNNER_VIDEO_H_
#define RUNNER_VIDEO_H_

#include <cstdint>
#include <functional>
#include <string>
#include <vector>

// Looks into videos and cuts them with what is built into Windows. `done` runs on the calling
// thread, which must have a message loop. Times are in milliseconds.
namespace video {
void Length(std::wstring path, std::function<void(bool ok, int64_t length)> done);

// A picture of the video at a time, `width` pixels wide. A negative time is near the start.
void Frame(std::wstring path, int64_t at, int width,
           std::function<void(bool ok, std::vector<uint8_t> image)> done);

// Writes the part from `start` to `end` as a new MP4 file.
void Cut(std::wstring path, int64_t start, int64_t end, std::wstring to,
         std::function<void(bool ok)> done);
}  // namespace video

#endif  // RUNNER_VIDEO_H_
