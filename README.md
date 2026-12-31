<p align="center"><img src="assets/icon.svg" width="88" alt="Copyleaf logo"></p>
<h1 align="center">Copyleaf</h1>
<p align="center"><b>Everything you copy, ready to paste again.</b><br>A free, open source clipboard manager for Windows and Android.</p>
<p align="center"><a href="https://github.com/alimul-avro/Copyleaf/releases/latest"><b>Download for Windows or Android</b></a> · <a href="https://alimul-avro.github.io/projects/copyleaf/">Take the guided tour</a></p>

![Copyleaf on Windows, and on an Android phone in dark mode](docs/images/overview.webp)

You copy a second thing and the first one is gone. Copyleaf keeps a history of what you copy, finds any clip as you type, and keeps your PCs and phones in step over your own Wi-Fi, encrypted and without a cloud. It needs no account, shows no ads and collects no statistics.

## Who it's for

- **Writers and students:** keep quotes, notes and sources, put them in a list, and paste them in order.
- **Developers:** keep snippets, paste as plain text, encode and decode Base64 and links, and sort lines.
- **Support and office work:** keep saved replies in folders and paste them from the menu.
- **Anyone with more than one device:** copy on one PC and paste on the other, or on your phone.

## What it does

| | Windows | Android |
|---|:---:|:---:|
| Clipboard history with search | Automatic | One tap to save |
| Text, formatted text and pictures | Yes | Yes |
| Folders, ordered lists and pinned clips | Yes | Yes |
| Change case, sort lines, clean up and convert text | Yes | Yes |
| Real-time sync over your own network | Yes | Yes |
| Encrypted cloud sync, if you want it | Yes | Yes |
| Light and dark themes, and copy sounds | Yes | Yes |
| Files | Yes | |
| Paste menu over other apps | Yes | |
| Screenshots of an area, the active window or the full screen | Yes | |
| Screen recording to MP4 video, without sound | Yes | |
| Save any clip as a file | Yes | Yes |
| Updates by itself | Yes | Yes, after you allow it once |
| Copy text from anywhere on the screen, offline | Yes | |
| Copy text from a picture or screenshot, offline | Yes | Yes, Latin letters |

### Paste without leaving your app

Press **Ctrl + Shift + V**, type to search or press a number, and the clip is pasted. Hold Shift to paste plain text.

![The paste menu in the light and dark themes](docs/images/paste-menu.webp)

### Copy text that you can't select

Press **Alt + Shift + T** and drag over text in a picture, a video or a window. Copyleaf reads it on your PC, without limits or internet, in the languages that Windows can recognize.

### Capture the screen

Take a screenshot or record a video of an area, the active window or the full screen, from the **Capture** menu or with a shortcut. **Alt + S** copies the window in front. You choose the shortcuts, the folders and what happens to a screenshot once, in Settings.

### Change text in one step

Switch the case, clean up spaces, sort lines, add up numbers, encode, count words and more.

![The list of actions for a text clip](docs/images/text-actions.webp)

### On your phone too

Tap **Save** to keep what you copied, or share text to Copyleaf from another app.

![Copyleaf on Android](docs/images/android.webp)

## Install

Get both files from the [latest release](https://github.com/alimul-avro/Copyleaf/releases/latest).

- **Windows:** extract the whole zip and run `copyleaf.exe`. The app is not code-signed yet, so Windows SmartScreen may show a warning. Choose **More info**, then **Run anyway**, only if you trust the download.
- **Android 7 or later:** open the APK and allow the install if Android asks.

`SHA256.txt` in the release lets you check that a file arrived unchanged.

## Sync

Open Copyleaf on your devices, on the same Wi-Fi or network. They find each other. Choose **Connect**, check that both show the same number, and allow it on both. If a device doesn't appear, scan a QR code instead.

- **Real time:** a clip appears on your other devices as soon as you save it, ready to paste.
- **Any number of PCs and phones:** you allow each new device once. They connect directly, so sync goes on when one PC is off.
- **Stays connected** until you disconnect, and comes back by itself after a break.
- **Private:** everything is encrypted, and nothing leaves your network.

You can also sync through WebDAV storage such as Koofr or Nextcloud, or a folder that another program syncs. Google Drive, OneDrive and Dropbox work only if you build Copyleaf yourself with free app IDs. See [docs/cloud-sync.md](docs/cloud-sync.md).

## Good to know

- Cloud sync was tested with a temporary WebDAV server, not yet with Koofr, Nextcloud or other real services.
- Android doesn't let apps read the clipboard in the background, so on a phone you tap Save. Settings, Save by itself, has two new choices for new screenshots and for copies in other apps. Both are off at first, and are not yet tested on a real phone.
- Automatic updates were tested on Windows, not yet on Android.
- Windows 11 may use the Print Screen key for its own Snipping Tool. Choose another key in Settings, Shortcuts, or use the Capture button.
- Screen recordings have no sound yet, and there is no rich text editor.

## Privacy

Clips are encrypted on the device, and the key is protected by Windows (DPAPI) or by the Android Keystore. Copyleaf has no server and sends no statistics. Once a day it asks GitHub for a new version, which you can turn off in Settings. It installs only versions signed by this project. Translate and web search open your browser, and only when you choose them.

## Build it

You need Flutter 3.50 or newer.

```
flutter test
flutter build windows --release
flutter build apk --release
```

## License

MIT, see [LICENSE](LICENSE). The fonts have their own licenses in `assets/fonts`.
