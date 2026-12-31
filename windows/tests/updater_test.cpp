// Tests how files are replaced, in a folder of its own under the temporary folder.
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <iterator>

#include "../runner/updater.h"

namespace fs = std::filesystem;
static int failures = 0;
#define CHECK(x) \
  do { if (!(x)) { ++failures; std::printf("FAILED line %d: %s\n", __LINE__, #x); } } while (0)

static void Put(const fs::path& p, const char* s) {
  fs::create_directories(p.parent_path());
  std::ofstream(p, std::ios::binary) << s;
}
static std::string Get(const fs::path& p) {
  std::ifstream f(p, std::ios::binary);
  return {std::istreambuf_iterator<char>(f), {}};
}
static int Count(const fs::path& p) {
  int n = 0;
  for (const auto& e : fs::recursive_directory_iterator(p)) n += e.is_regular_file();
  return n;
}

int main() {
  const fs::path base = fs::temp_directory_path() / L"copyleaf-updater-tést";
  fs::remove_all(base);
  const fs::path from = base / L"new", to = base / L"app";
  Put(from / L"copyleaf.exe", "2");
  Put(from / L"data/more/x.txt", "2");
  Put(from / L"z.dll", "2");
  Put(to / L"copyleaf.exe", "1");
  Put(to / L"z.dll", "1");
  Put(to / L"mine.txt", "mine");

  // A locked file: everything stays as it was.
  HANDLE lock = ::CreateFileW((to / L"z.dll").c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING, 0, nullptr);
  CHECK(lock != INVALID_HANDLE_VALUE);
  CHECK(!update::Replace(from.wstring(), to.wstring()));
  CHECK(Get(to / L"copyleaf.exe") == "1" && Get(to / L"z.dll") == "1" && Count(to) == 3);
  ::CloseHandle(lock);

  CHECK(update::Replace(from.wstring(), to.wstring()));
  CHECK(Get(to / L"copyleaf.exe") == "2" && Get(to / L"z.dll") == "2");
  CHECK(Get(to / L"data/more/x.txt") == "2" && Get(to / L"mine.txt") == "mine" && Count(to) == 4);
  CHECK(!update::Replace((base / L"nothing").wstring(), to.wstring()));
  fs::remove_all(base);
  std::printf(failures ? "%d failed\n" : "All passed\n", failures);
  return failures ? 1 : 0;
}
