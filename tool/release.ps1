# Tests and builds Copyleaf, and puts the finished apps in the release folder.
# Run it from any folder: powershell -ExecutionPolicy Bypass -File tool\release.ps1
$ErrorActionPreference = 'Stop'
Set-Location (Split-Path $PSScriptRoot)

$flutter = (Get-Command flutter -ErrorAction SilentlyContinue).Source
if (-not $flutter -and $env:FLUTTER_ROOT) { $flutter = Join-Path $env:FLUTTER_ROOT 'bin\flutter.bat' }
if (-not $flutter) { throw 'Add Flutter to PATH, or set FLUTTER_ROOT to its folder.' }
$version = ((Select-String -Path pubspec.yaml -Pattern '^version:\s*([^+\s]+)').Matches[0].Groups[1].Value)
$keys = @()
if (Test-Path keys.json) { $keys = @('--dart-define-from-file=keys.json') }

function Run {
  & $flutter @args
  if ($LASTEXITCODE -ne 0) { throw "flutter $($args[0]) $($args[1]) failed" }
}

Run test
Run build windows --release @keys
# Phones only. The x86 parts serve emulators and make the download much larger.
Run build apk --release --target-platform 'android-arm,android-arm64' @keys

# A folder of its own for each version: an older one may be running.
$out = 'release'
$app = "$out\Copyleaf-$version-Windows"
New-Item -ItemType Directory -Force $app | Out-Null
Copy-Item build\windows\x64\runner\Release\* $app -Recurse -Force -Exclude *.lib
Copy-Item build\app\outputs\flutter-apk\app-release.apk "$out\Copyleaf-$version-Android.apk" -Force
Compress-Archive -Path "$app\*" -DestinationPath "$out\Copyleaf-$version-Windows.zip" -Force
# Collected first, because SHA256.txt can't be read while it is being written.
$hashes = Get-ChildItem $out -File -Filter "Copyleaf-$version-*" | Get-FileHash -Algorithm SHA256 |
  ForEach-Object { "$($_.Hash.ToLower())  $(Split-Path $_.Path -Leaf)" }
$hashes | Set-Content "$out\SHA256.txt"
# Installed copies accept an update only with this signature.
$dart = Join-Path (Split-Path $flutter) 'dart.bat'
$key = if ($env:COPYLEAF_UPDATE_KEY_FILE) { $env:COPYLEAF_UPDATE_KEY_FILE } else { '..\Copyleaf-signing-key\update.key' }
if (Test-Path $key) {
  & $dart run tool/sign.dart sign $key "$out\SHA256.txt"
  if ($LASTEXITCODE -ne 0) { throw 'signing failed' }
} else {
  Write-Warning "No $key, so installed copies will not update to this release."
}
Get-ChildItem $out
