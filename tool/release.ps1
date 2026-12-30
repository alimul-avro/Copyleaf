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
Run build apk --release @keys

$out = 'release'
$app = "$out\Copyleaf-Windows"
New-Item -ItemType Directory -Force $app | Out-Null
Copy-Item build\windows\x64\runner\Release\* $app -Recurse -Force -Exclude *.lib
Copy-Item build\app\outputs\flutter-apk\app-release.apk "$out\Copyleaf-$version-Android.apk" -Force
Compress-Archive -Path "$app\*" -DestinationPath "$out\Copyleaf-$version-Windows.zip" -Force
# Collected first, because SHA256.txt can't be read while it is being written.
$hashes = Get-ChildItem $out -File | Where-Object Extension -ne '.txt' | Get-FileHash -Algorithm SHA256 |
  ForEach-Object { "$($_.Hash.ToLower())  $(Split-Path $_.Path -Leaf)" }
$hashes | Set-Content "$out\SHA256.txt"
Get-ChildItem $out
