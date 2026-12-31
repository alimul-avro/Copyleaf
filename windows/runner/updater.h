#ifndef RUNNER_UPDATER_H_
#define RUNNER_UPDATER_H_

#include <windows.h>

#include <string>

// Replaces the files of the app with those of a new version. The new copyleaf.exe does it
// from its own folder, after the old one ended, because Windows locks files in use.
namespace update {

// Starts `from`\copyleaf.exe to update the folder of this program. The caller then quits.
// False when the folder can't be changed or the new version isn't there.
bool Launch(const std::wstring& from, bool hidden);

// Runs in the new copyleaf.exe when its command line asks for it. False when it doesn't.
bool RunIfAsked(int argc, const wchar_t* const* argv);

// Copies everything in `from` over `to`. When anything fails, `to` stays as it was.
bool Replace(const std::wstring& from, const std::wstring& to);

}  // namespace update

#endif  // RUNNER_UPDATER_H_
