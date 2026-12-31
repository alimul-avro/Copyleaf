#include "updater.h"

#include <cwchar>
#include <filesystem>
#include <system_error>
#include <vector>

namespace fs = std::filesystem;

namespace update {
namespace {
constexpr wchar_t kFlag[] = L"--apply-update";
constexpr wchar_t kExe[] = L"copyleaf.exe";

fs::path With(const fs::path& p, const wchar_t* ending) {
  return p.wstring() + ending;
}

bool Move(const fs::path& from, const fs::path& to) {
  // A virus scanner may hold a new file for a moment.
  for (int i = 0; i < 20; ++i) {
    if (::MoveFileExW(from.c_str(), to.c_str(), MOVEFILE_REPLACE_EXISTING)) return true;
    ::Sleep(100);
  }
  return false;
}

fs::path OwnPath() {
  std::wstring path(32768, L'\0');
  path.resize(::GetModuleFileNameW(nullptr, path.data(), static_cast<DWORD>(path.size())));
  return path;
}

bool Run(const fs::path& exe, const std::wstring& arguments, const fs::path& folder) {
  std::wstring line = L"\"" + exe.wstring() + L"\"" + arguments;
  STARTUPINFOW s = {};
  s.cb = sizeof(s);
  PROCESS_INFORMATION p = {};
  if (!::CreateProcessW(exe.c_str(), line.data(), nullptr, nullptr, FALSE, 0, nullptr,
                        folder.c_str(), &s, &p)) {
    return false;
  }
  ::CloseHandle(p.hThread);
  ::CloseHandle(p.hProcess);
  return true;
}
}  // namespace

bool Replace(const std::wstring& from, const std::wstring& to) {
  std::error_code e;
  std::vector<fs::path> files;
  for (fs::recursive_directory_iterator i(from, e), end; !e && i != end; i.increment(e)) {
    if (i->is_regular_file(e)) files.push_back(i->path().lexically_relative(from));
  }
  if (e || files.empty()) return false;
  const fs::path base = to;
  bool ok = true;
  // First everything that can fail for lack of space or permission.
  for (const auto& f : files) {
    fs::create_directories((base / f).parent_path(), e);
    if (!::CopyFileW((fs::path(from) / f).c_str(), With(base / f, L".new").c_str(), FALSE)) {
      ok = false;
      break;
    }
  }
  size_t done = 0;
  for (; ok && done < files.size(); ++done) {
    const fs::path f = base / files[done];
    const bool had = fs::exists(f, e);
    if (had && !Move(f, With(f, L".old"))) {
      ok = false;
    } else if (!Move(With(f, L".new"), f)) {
      if (had) Move(With(f, L".old"), f);
      ok = false;
    }
    if (!ok) break;
  }
  if (!ok) {
    while (done > 0) {
      const fs::path f = base / files[--done];
      if (fs::exists(With(f, L".old"), e)) {
        Move(With(f, L".old"), f);
      } else {
        fs::remove(f, e);  // It is new in this version.
      }
    }
  }
  for (const auto& f : files) {
    fs::remove(With(base / f, L".new"), e);
    fs::remove(With(base / f, L".old"), e);
  }
  return ok;
}

bool Launch(const std::wstring& from, bool hidden) {
  const fs::path exe = fs::path(from) / kExe, own = OwnPath();
  const fs::path folder = own.parent_path(), probe = folder / L"copyleaf-update.tmp";
  std::error_code e;
  if (!fs::exists(exe, e) || own.filename() != kExe) return false;
  HANDLE h = ::CreateFileW(probe.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS,
                           FILE_FLAG_DELETE_ON_CLOSE, nullptr);
  if (h == INVALID_HANDLE_VALUE) return false;
  ::CloseHandle(h);
  return Run(exe,
             L" " + std::wstring(kFlag) + L" \"" + folder.wstring() + L"\" " +
                 std::to_wstring(::GetCurrentProcessId()) + (hidden ? L" --hidden" : L""),
             from);
}

bool RunIfAsked(int argc, const wchar_t* const* argv) {
  if (argc < 4 || std::wcscmp(argv[1], kFlag) != 0) return false;
  const fs::path to = argv[2], from = OwnPath().parent_path();
  const DWORD id = std::wcstoul(argv[3], nullptr, 10);
  if (HANDLE old = ::OpenProcess(SYNCHRONIZE, FALSE, id)) {
    const DWORD r = ::WaitForSingleObject(old, 60000);
    ::CloseHandle(old);
    if (r != WAIT_OBJECT_0) return true;  // Still running, so nothing changes.
  }
  std::error_code e;
  if (fs::exists(to / kExe, e) && !fs::equivalent(to, from, e)) Replace(from.wstring(), to.wstring());
  // The new version, or the old one when the update failed.
  Run(to / kExe, argc > 4 ? L" --hidden" : L"", to);
  return true;
}

}  // namespace update
