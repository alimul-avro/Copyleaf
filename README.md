# Copyleaf

An open source clipboard manager for Windows and Android. It keeps what you copy, finds it again, changes it, and moves it between your phone and PC through free storage that you already have.

## What it does

- Saves text, formatted text, HTML, pictures and files that you copy on Windows
- Opens a paste menu at the cursor with Ctrl + Shift + V
- Keeps clips in folders, ordered lists and a pinned view, with optional passwords for folders
- Changes text: case, line sorting, clean up, encoding, sums, split and join, translate and search in the browser
- Takes screenshots, draws on pictures, hides areas and reads text from pictures (Windows)
- Syncs through Google Drive, Koofr, OneDrive, Dropbox, other WebDAV storage or a folder, encrypted with a password that only you know
- Plays a short sound when it saves a clip: five to choose from, or your own file
- Has light and dark themes

Android doesn't let apps read the clipboard in the background. On the phone, tap Save in the app or in the quick settings tile, or share to Copyleaf.

## Build

You need Flutter 3.50 or newer.

```
flutter test
flutter build windows --release
flutter build apk --release
```

Koofr, WebDAV and folder sync work in every build. For Google Drive, OneDrive and Dropbox, see [docs/cloud-sync.md](docs/cloud-sync.md).

## Where your data is

Clips are encrypted on the device. The key is protected by Windows (DPAPI) or by the Android Keystore. Copyleaf has no server and sends no statistics.

## License

MIT, see [LICENSE](LICENSE). The fonts have their own licenses in `assets/fonts`.
