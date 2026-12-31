# Set up sync

## On the same network, in real time

1. Open Copyleaf on your PC and your phone, with both on the same Wi-Fi or network. If Windows asks about the firewall, allow Copyleaf on private networks.
2. The phone shows your PC by itself. Choose **Connect**.
3. Both devices show a number. If it is the same, choose **Allow** on both.

If the PC doesn't appear, open **Settings**, **Sync** on the PC and choose **Show code**. On the phone, choose **Scan a code** on the same page. Each code works once and ends after five minutes.

Add as many phones and PCs as you like. You allow each new device once, on any PC that is already connected. The devices then connect to each other directly, so sync goes on when one PC is off. Two phones exchange clips through a PC.

The connection stays until you choose **Disconnect**, and comes back by itself after a break. The phone shows a notification while it is connected. If your phone ends connections to save battery, open **Settings**, **Sync** and choose **Allow** beside **Stay connected with the screen off**.

New clips from other devices also go on your clipboard, ready to paste. You can turn that off with **Copy new clips here**. Android doesn't let apps read the clipboard in the background, so on a phone you still tap **Save** to send what you copied.

Each device gets its own key, everything is encrypted, and Copyleaf only connects to addresses on your own network. Public Wi-Fi and guest networks often keep devices apart. Use cloud sync there.

## Through a cloud

Copyleaf encrypts clips on your device before it uploads them. Use the same storage and the same sync password on your phone and PC.

## Works in every build

**Koofr** (10 GB free): make an account at <https://koofr.eu/register>, open <https://app.koofr.net/app>, then Preferences, Password, App passwords, and generate one for Copyleaf. Enter your Koofr email and that password under Settings, Sync, Koofr.

**Other WebDAV storage**, such as Nextcloud, and **a folder** that another program syncs need no setup either.

## Google Drive, Dropbox and OneDrive

These services only let registered apps sign in. Whoever builds Copyleaf registers it once, for free, and puts the IDs in a file named `keys.json` next to `pubspec.yaml`. Copy `keys.example.json` to start. Leave out a service that you don't need. Git ignores `keys.json`.

```
flutter build windows --release --dart-define-from-file=keys.json
flutter build apk --release --dart-define-from-file=keys.json
```

Use the same `keys.json` for both builds, because each service keeps the folders of different apps apart.

### Google Drive

1. Create a project at <https://console.cloud.google.com/projectcreate>, for example "Copyleaf".
2. Open <https://console.cloud.google.com/apis/library/drive.googleapis.com> and choose **Enable**.
3. Open <https://console.cloud.google.com/auth/overview>, choose **Get started**, fill in the app name and your email, and choose **External**.
4. Under **Audience**, choose **Publish app**. While the app is in testing, Google ends each sign-in after 7 days.
5. Open <https://console.cloud.google.com/auth/clients>, choose **Create client**, then the type **TVs and Limited Input devices**.
6. Put the client ID in `GOOGLE_CLIENT_ID` and the client secret in `GOOGLE_CLIENT_SECRET`.

Copyleaf asks only for `drive.appdata`, its own hidden folder.

### Dropbox

1. Open <https://www.dropbox.com/developers/apps/create>.
2. Choose **Scoped access**, then **App folder**, and name the app. The name must be unique at Dropbox.
3. On the **Permissions** tab, turn on `files.metadata.read`, `files.content.read` and `files.content.write`, then save the changes. Do this before you sign in.
4. On the **Settings** tab, leave **Allow public clients** on, and put the app key in `DROPBOX_APP_KEY`. The app secret isn't needed.

Only your own Dropbox account can sign in until you enable more users on the **Settings** tab.

### OneDrive

Microsoft only lets you register an app if your account has a Microsoft Entra directory. A free Azure account gives you one, and may ask for a payment card.

1. Open <https://entra.microsoft.com>, then **App registrations**, **New registration**.
2. Choose **Personal Microsoft accounts only**, and register.
3. Under **Authentication**, turn on **Allow public client flows**.
4. Put the Application (client) ID in `MICROSOFT_CLIENT_ID`.
