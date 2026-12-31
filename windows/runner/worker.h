#ifndef RUNNER_WORKER_H_
#define RUNNER_WORKER_H_

#include <functional>

// Runs `work` on another thread, so that the window never waits for it, and then `done` on
// the calling thread, which must have a message loop.
void RunLater(std::function<void()> work, std::function<void()> done);

#endif  // RUNNER_WORKER_H_
