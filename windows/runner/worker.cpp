#include "worker.h"

#include <windows.h>

#include <memory>
#include <thread>
#include <utility>

namespace {
constexpr UINT kDone = WM_APP + 1;

// A hidden window carries the answer back to the thread that asked.
LRESULT CALLBACK Proc(HWND w, UINT m, WPARAM wp, LPARAM lp) {
  if (m == kDone) {
    std::unique_ptr<std::function<void()>> done(
        reinterpret_cast<std::function<void()>*>(lp));
    ::DestroyWindow(w);
    (*done)();
    return 0;
  }
  return ::DefWindowProcW(w, m, wp, lp);
}

HWND MakeWindow() {
  static const ATOM atom = [] {
    WNDCLASSW c = {};
    c.lpfnWndProc = Proc;
    c.hInstance = ::GetModuleHandleW(nullptr);
    c.lpszClassName = L"CopyleafWorker";
    return ::RegisterClassW(&c);
  }();
  return ::CreateWindowW(MAKEINTATOM(atom), L"", 0, 0, 0, 0, 0, HWND_MESSAGE,
                         nullptr, ::GetModuleHandleW(nullptr), nullptr);
}
}  // namespace

void RunLater(std::function<void()> work, std::function<void()> done) {
  HWND window = MakeWindow();
  if (!window) {
    work();
    return done();
  }
  auto* answer = new std::function<void()>(std::move(done));
  std::thread([work = std::move(work), answer, window] {
    const HRESULT com = ::CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    work();
    if (SUCCEEDED(com)) ::CoUninitialize();
    if (!::PostMessageW(window, kDone, 0, reinterpret_cast<LPARAM>(answer))) {
      delete answer;
    }
  }).detach();
}
