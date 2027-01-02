import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../core/store.dart';

/// The parts that need Windows or Android itself. On other systems, which are only used
/// for development, the calls do nothing.
class Native {
  static const _channel = MethodChannel('copyleaf/native');
  static bool isWindows = Platform.isWindows;
  static bool isPhone = Platform.isAndroid;
  /// Whether there is a Windows or Android side. A test can stand in for it.
  static bool supported = Platform.isWindows || Platform.isAndroid;

  static void Function()? onClipboardChanged;
  static void Function(int id)? onHotkey;
  static void Function()? onPopupLost;
  static void Function(bool paused)? onPaused;

  /// Disconnect was chosen in the phone's notification.
  static void Function()? onDisconnect;

  /// The phone joined a Wi-Fi network.
  static void Function()? onNetwork;

  /// Android didn't install the new version.
  static void Function()? onUpdateFailed;

  /// A button of the live translation: its place, and the chosen entry of its menu.
  static void Function(int button, int item)? onLive;

  /// A screen recording ended.
  static void Function(Map<Object?, Object?> result)? onRecorded;

  /// Something that another app sent to Copyleaf.
  static Future<void> Function(Map<Object?, Object?> message)? onReceived;

  /// Files from another program are over the window, or were dropped on it.
  static Future<void> Function(Map<Object?, Object?> event)? onDrag;

  /// Counts the times that files were dragged out of the window.
  static final dragEnded = ValueNotifier(0);

  static void listen() => _channel.setMethodCallHandler((call) async {
        switch (call.method) {
          case 'clipboardChanged':
            onClipboardChanged?.call();
          case 'hotkey':
            onHotkey?.call(call.arguments as int);
          case 'popupLost':
            onPopupLost?.call();
          case 'paused':
            onPaused?.call(call.arguments as bool);
          case 'network':
            onNetwork?.call();
          case 'disconnect':
            onDisconnect?.call();
          case 'updateFailed':
            onUpdateFailed?.call();
          case 'live':
            final [button as int, item as int] = call.arguments as List<Object?>;
            onLive?.call(button, item);
          case 'drag':
            await onDrag?.call(call.arguments as Map<Object?, Object?>);
          case 'dragEnded':
            dragEnded.value++;
          case 'recorded':
            onRecorded?.call(call.arguments as Map<Object?, Object?>);
          case 'received':
            await onReceived?.call(call.arguments as Map<Object?, Object?>);
        }
      });

  static Future<T?> _call<T>(String method, [Object? args]) async =>
      supported ? _channel.invokeMethod<T>(method, args) : null;

  /// Tells Android that this side can take what other apps sent.
  static Future<void> ready() async => isPhone ? _channel.invokeMethod<void>('ready') : null;

  static Future<Formats> readClipboard() async {
    if (supported) return await _channel.invokeMapMethod<String, Uint8List>('readClipboard') ?? {};
    final t = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    return t == null || t.isEmpty ? {} : textClip(t);
  }

  static Future<bool> writeClipboard(Formats f) async {
    if (supported) return await _channel.invokeMethod<bool>('writeClipboard', f) ?? false;
    await Clipboard.setData(ClipboardData(text: utf8.decode(f['text'] ?? const [])));
    return true;
  }

  static Future<Uint8List> wrapKey(Uint8List key) async => await _call<Uint8List>('wrapKey', key) ?? key;
  static Future<Uint8List> unwrapKey(Uint8List key) async => await _call<Uint8List>('unwrapKey', key) ?? key;

  static Future<String> deviceName() async =>
      (isPhone ? await _call<String>('deviceName') : null) ?? Platform.localHostname;

  static Future<void> speak(String text) => _call('speak', text);
  static Future<void> stopSpeaking() => _call('stopSpeaking');

  /// Android only.
  static Future<void> share({String? text, Uint8List? png}) => _call('share', {'text': text, 'png': png});

  /// Plays the first seconds of a sound file. [asset] is one that comes with the app.
  static Future<void> playSound({String? asset, String? path}) => _call('playSound', {
        if (asset != null && isWindows)
          'path': p.join(p.dirname(Platform.resolvedExecutable), 'data', 'flutter_assets', p.joinAll(asset.split('/')))
        else if (asset != null)
          'asset': asset
        else
          'path': path,
      });

  /// Lets the person choose a sound file. Null when they cancel.
  static Future<({String path, String name})?> pickSound() async {
    final m = supported ? await _channel.invokeMapMethod<String, String>('pickSound') : null;
    return m == null ? null : (path: m['path']!, name: m['name']!);
  }

  /// Android only. Keeps the app running behind other apps, with a notification that says [text].
  /// Null stops it.
  static Future<void> keepRunning(String? text) async => isPhone ? _call('keepRunning', text) : null;
  static Future<void> askNotifications() async => isPhone ? _call('askNotifications') : null;

  /// Android only. Whether Copyleaf notices what is copied in other apps. The person turns it on
  /// in Android's accessibility settings, which `setCopyWatch(true)` opens.
  static Future<bool> copyWatch() async => isPhone && (await _call<bool>('copyWatch') ?? false);
  static Future<void> setCopyWatch(bool on) => _call('setCopyWatch', on);

  /// Android only. Whether new screenshots are saved. Returns false when the person refuses.
  static Future<bool> screenshots() async => isPhone && (await _call<bool>('screenshots') ?? false);
  static Future<bool> setScreenshots(bool on) async => await _call<bool>('setScreenshots', on) ?? false;

  /// Whether Android may stop the app to save battery.
  static Future<bool> batterySaved() async => isPhone && (await _call<bool>('batterySaved') ?? false);
  static Future<void> askBattery() => _call('askBattery');

  /// Android only. Lets the person choose a place and saves a file there. False when they cancel.
  static Future<bool> saveDocument(String name, String mime, Uint8List data) async =>
      await _call<bool>('saveDocument', {'name': name, 'mime': mime, 'data': data}) ?? false;

  /// Installs a new version from a file (Android) or a folder (Windows). `started`, `ask` when
  /// the person must allow it first, or `blocked`. Android asks when it must, unless [quiet].
  static Future<String> applyUpdate(String path, {bool quiet = false}) async =>
      await _call<String>('applyUpdate', isPhone ? {'path': path, 'quiet': quiet} : path) ?? 'blocked';

  /// Android only.
  static Future<void> allowUpdates() => _call('allowUpdates');
  static Future<bool> unmetered() async => !isPhone || (await _call<bool>('unmetered') ?? false);

  // Files, Android only. Windows answers these in Dart, see windows_info.dart.
  static Future<bool> filesAllowed() async => !isPhone || (await _call<bool>('filesAllowed') ?? false);
  static Future<void> askFiles() => _call('askFiles');
  static Future<List<({String path, String name})>> volumes() async => !isPhone || !supported
      ? []
      : [for (final v in await _channel.invokeListMethod<Map<Object?, Object?>>('volumes') ?? const <Map<Object?, Object?>>[]) (path: v['path']! as String, name: v['name']! as String)];
  static Future<List<Object?>?> space(String path) async => isPhone ? _call<List<Object?>>('space', path) : null;
  static Future<Uint8List?> videoThumb(String path, int size) async => isPhone
      ? _call<Uint8List>('videoThumb', {'path': path, 'size': size})
      : isWindows
          ? _call<Uint8List>('videoFrame', {'path': path, 'size': size, 'at': -1})
          : null;
  static Future<void> scan(List<String> paths) async => isPhone ? _call('scan', paths) : null;
  static Future<Map<Object?, Object?>?> condition() async => isPhone ? _call<Map<Object?, Object?>>('condition') : null;

  /// Keeps the phone awake while files travel.
  static Future<void> hold(bool on) async => isPhone ? _call('hold', on) : null;

  // Windows only.

  /// Whether the place under the mouse takes the files that another program drags.
  static Future<void> acceptDrop(bool yes) => _call('acceptDrop', yes);

  /// Gives files to other programs, while the mouse button is down.
  static Future<void> dragOut(List<String> paths) => _call('dragOut', paths.join('\n'));

  /// The folder that Windows Explorer or the desktop shows there.
  static Future<String?> folderUnderMouse() => _call<String>('folderUnderMouse');

  /// In milliseconds.
  static Future<int> videoLength(String path) async => await _call<int>('videoLength', path) ?? 0;
  static Future<Uint8List?> videoFrame(String path, int at, int size) => _call<Uint8List>('videoFrame', {'path': path, 'at': at, 'size': size});
  static Future<void> cutVideo(String path, int start, int end, String to) => _call('cutVideo', {'path': path, 'start': start, 'end': end, 'to': to});
  static Future<bool> paste() async => await _call<bool>('paste') ?? false;
  /// Copies what is selected in the program in front. False when nothing is.
  static Future<bool> copySelection() async => isWindows && (await _call<bool>('copySelection') ?? false);
  static Future<void> showPopup(int width, int height) => _call('showPopup', {'width': width, 'height': height});
  static Future<void> closePopup() => _call('closePopup');
  static Future<void> showMain() => _call('showMain');
  /// A picture of all screens, as `png`. With [overlay], it is a `bmp` that is ready sooner, and
  /// this window hides until [showOverlay] or [closePopup].
  static Future<Map<String, Object?>?> capture({bool overlay = true}) async =>
      isWindows ? _channel.invokeMapMethod<String, Object?>('capture', overlay) : null;

  /// The picture that the overlay shows, or an area of it in pixels. Ask before [closePopup].
  static Future<Uint8List?> shotPng([Rect? area]) => _call<Uint8List>('shotPng', {
        if (area != null) ...{
          'left': area.left.round(),
          'top': area.top.round(),
          'width': area.width.round(),
          'height': area.height.round(),
        },
      });

  /// Hides this window and brings back the one that was in front before it.
  static Future<void> stepAside() => _call('stepAside');

  /// Starts to record an `area`, the `window` in front or the `screen`.
  static Future<bool> record(Map<String, Object?> what) async => await _call<bool>('record', what) ?? false;
  /// Gives memory back to Windows that isn't in use now.
  static Future<void> rest() => _call('rest');

  /// Whether Copyleaf waits in the tray. Flutter itself doesn't notice a start without a window.
  static Future<bool> hidden() async => isWindows && (await _call<bool>('hidden') ?? false);
  static Future<void> stopRecording() => _call('stopRecording');

  /// The person's own folders for `pictures` and `videos`.
  static Future<Map<String, String>> folders() async =>
      isWindows ? await _channel.invokeMapMethod<String, String>('folders') ?? {} : {};
  static Future<String?> pickFolder(String start) => _call<String>('pickFolder', start);

  /// Asks where to save a file. [types] has pairs of a name and an ending.
  static Future<String?> pickSavePath(String name, List<String> types) =>
      _call<String>('pickSavePath', {'name': name, 'types': types});
  static Future<bool> showInFolder(String path) async => await _call<bool>('showInFolder', path) ?? false;

  /// A picture of the window that is in front.
  static Future<Uint8List?> captureWindow() async => isWindows ? _channel.invokeMethod<Uint8List>('captureWindow') : null;
  static Future<void> showOverlay(Map<String, Object?> area) =>
      _call('showOverlay', {for (final k in ['left', 'top', 'width', 'height']) k: area[k]});
  static Future<String?> recognizeText(Uint8List png) => _call<String>('recognizeText', png);

  /// Shows a frame around a part of the screen, in pixels of the whole desktop, and a bar below
  /// it. Returns false when Windows is too old to cover the original.
  static Future<bool> liveStart(Map<String, Object?> area) async => await _call<bool>('liveStart', area) ?? false;

  /// The part of the screen as it is now. Null when it didn't change, unless [always].
  static Future<Map<String, Object?>?> liveShot({bool always = false}) async =>
      supported ? _channel.invokeMapMethod<String, Object?>('liveShot', always) : null;

  /// [blocks] have left, top, width, height, height of a line, right to left, and text. [buttons]
  /// have a name, the chosen entry of their menu, and the menu.
  static Future<void> liveShow({required List<List<Object>> blocks, required String text, required List<List<Object>> buttons}) =>
      _call('liveShow', {'blocks': blocks, 'text': text, 'buttons': buttons});
  static Future<void> liveStop() => _call('liveStop');

  /// A bubble near the clock. Choosing it shows [path] in its folder, or opens Copyleaf.
  static Future<void> notify(String title, String text, {String path = ''}) =>
      _call('notify', {'title': title, 'text': text, 'path': path});
  static Future<bool> openFile(String path) async => await _call<bool>('openFile', path) ?? false;
  static Future<bool> autostart() async => isWindows && (await _call<bool>('autostart') ?? false);
  static Future<void> setAutostart(bool on) => _call('setAutostart', on);
  static Future<void> setPaused(bool on) async => isWindows ? _call('setPaused', on) : null;
  static Future<void> setDark(bool on) async => isWindows ? _call('setDark', on) : null;

  /// Returns the shortcuts that another program already uses.
  static Future<List<int>> setHotkeys(List<Hotkey> keys) async {
    if (!isWindows) return [];
    final failed = await _channel.invokeListMethod<int>('setHotkeys', [
      for (final k in keys)
        if (k.enabled) {'id': k.id, 'mods': k.mods, 'key': k.key}
    ]);
    return failed ?? [];
  }
}

/// A shortcut, for the whole system or inside Copyleaf. [mods] and [key] are Windows codes.
class Hotkey {
  const Hotkey(this.id, this.name, this.mods, this.key, {this.enabled = true});
  final int id;
  final String name;
  final int mods;
  final int key;
  final bool enabled;

  static const alt = 1, ctrl = 2, shift = 4, win = 8;
  static const pasteMenu = 1, actions = 2, screenshot = 3, edit = 4, window = 5, screen = 6;
  static const recordArea = 7, recordWindow = 8, recordScreen = 9, extract = 10, translate = 11, translateText = 12;

  static const defaults = [
    Hotkey(pasteMenu, 'Open the paste menu', ctrl | shift, 0x56),
    Hotkey(actions, 'Actions for the latest clip', ctrl | shift, 0x41),
    Hotkey(screenshot, 'Screenshot of an area', 0, 0x2c),
    Hotkey(window, 'Screenshot of the active window', alt, 0x53),
    Hotkey(screen, 'Screenshot of the full screen', alt | shift, 0x53),
    Hotkey(extract, 'Extract text from the screen', alt | shift, 0x54),
    Hotkey(translate, 'Translate the screen', alt | shift, 0x4c),
    Hotkey(translateText, 'Translate selected text or the latest clip', alt | shift, 0x44),
    Hotkey(recordArea, 'Record an area, or stop', alt | shift, 0x52),
    Hotkey(recordWindow, 'Record the active window, or stop', alt | shift, 0x57),
    Hotkey(recordScreen, 'Record the full screen, or stop', alt | shift, 0x46),
    Hotkey(edit, 'Edit the latest clip', ctrl | shift, 0x45),
  ];

  // Inside Copyleaf.
  static const search = 101, newClip = 102, save = 103, closeTab = 104, nextTab = 105, previousTab = 106;
  static const openFile = 121, back = 122, forward = 123, up = 124, refresh = 125, newFolder = 126, selectAll = 127, copy = 128, cut = 129, paste = 130;
  static const rename = 131, delete = 132, deleteForever = 133, copyAcross = 134;
  static const shotDone = 141, shotFile = 142, shotEdit = 143, shotText = 144, shotTranslate = 145, shotRecord = 146;

  static const inside = {
    'Everywhere in Copyleaf': [
      Hotkey(search, 'Search', ctrl, 0x46),
      Hotkey(newClip, 'New clip', ctrl, 0x4e),
      Hotkey(save, 'Save the clip that you edit', ctrl, 0x53),
      Hotkey(closeTab, 'Close the tab', ctrl, 0x57),
      Hotkey(nextTab, 'Next tab', ctrl, 0x09),
      Hotkey(previousTab, 'Previous tab', ctrl | shift, 0x09),
    ],
    'Files': [
      Hotkey(openFile, 'Open', 0, 0x0d),
      Hotkey(back, 'Back', alt, 0x25),
      Hotkey(forward, 'Forward', alt, 0x27),
      Hotkey(up, 'Up to the folder above', 0, 0x08),
      Hotkey(refresh, 'Refresh', 0, 0x74),
      Hotkey(newFolder, 'New folder', ctrl | shift, 0x4e),
      Hotkey(selectAll, 'Select all', ctrl, 0x41),
      Hotkey(copy, 'Copy', ctrl, 0x43),
      Hotkey(cut, 'Cut', ctrl, 0x58),
      Hotkey(paste, 'Paste', ctrl, 0x56),
      Hotkey(rename, 'Rename', 0, 0x71),
      Hotkey(delete, 'Delete to the bin', 0, 0x2e),
      Hotkey(deleteForever, 'Delete for good', shift, 0x2e),
      Hotkey(copyAcross, 'Copy to the other list', 0, 0x77),
    ],
    'While you mark a part of the screen': [
      Hotkey(shotDone, 'Finish', 0, 0x0d),
      Hotkey(shotFile, 'Save as a file', 0, 0x53),
      Hotkey(shotEdit, 'Edit the picture', 0, 0x45),
      Hotkey(shotText, 'Copy the text', 0, 0x54),
      Hotkey(shotTranslate, 'Translate', 0, 0x4c),
      Hotkey(shotRecord, 'Record a video', 0, 0x52),
    ],
  };

  bool get isInside => id > 100;

  /// 1 everywhere, 2 in the files, 3 while an area is marked. 0 is the whole system.
  int get _part => id < 100 ? 0 : id < 121 ? 1 : id < 141 ? 2 : 3;

  /// Whether both could answer the same press.
  bool clashes(Hotkey o) =>
      id != o.id && enabled && o.enabled && mods == o.mods && key == o.key && (_part == o._part || _part == 0 || o._part == 0 || _part + o._part == 3);

  /// Whether these keys still let the person type.
  bool get usable => mods & ~shift != 0 || key == 0x2c || key >= 0x70 && key <= 0x87 || _part >= 2;

  static int modsNow(HardwareKeyboard k) =>
      (k.isControlPressed ? ctrl : 0) | (k.isAltPressed ? alt : 0) | (k.isShiftPressed ? shift : 0) | (k.isMetaPressed ? win : 0);
  bool hits(KeyEvent e) => enabled && e is! KeyUpEvent && codeFor(e.logicalKey) == key && modsNow(HardwareKeyboard.instance) == mods;

  static final _special = <LogicalKeyboardKey, (int, String)>{
    LogicalKeyboardKey.tab: (0x09, 'Tab'),
    LogicalKeyboardKey.enter: (0x0d, 'Enter'),
    LogicalKeyboardKey.backspace: (0x08, 'Backspace'),
    LogicalKeyboardKey.delete: (0x2e, 'Del'),
    LogicalKeyboardKey.home: (0x24, 'Home'),
    LogicalKeyboardKey.end: (0x23, 'End'),
    LogicalKeyboardKey.pageUp: (0x21, 'Page Up'),
    LogicalKeyboardKey.pageDown: (0x22, 'Page Down'),
    LogicalKeyboardKey.arrowLeft: (0x25, 'Left'),
    LogicalKeyboardKey.arrowUp: (0x26, 'Up'),
    LogicalKeyboardKey.arrowRight: (0x27, 'Right'),
    LogicalKeyboardKey.arrowDown: (0x28, 'Down'),
  };

  String get label {
    if (!enabled) return 'Off';
    final k = switch (key) {
      0x2c => 'Print Screen',
      0x20 => 'Space',
      0x2d => 'Insert',
      >= 0x70 && <= 0x87 => 'F${key - 0x6f}',
      _ => _special.values.where((v) => v.$1 == key).firstOrNull?.$2 ?? String.fromCharCode(key),
    };
    return [
      if (mods & ctrl != 0) 'Ctrl',
      if (mods & alt != 0) 'Alt',
      if (mods & shift != 0) 'Shift',
      if (mods & win != 0) 'Win',
      k,
    ].join(' + ');
  }

  Hotkey change({int? mods, int? key, bool? enabled}) =>
      Hotkey(id, name, mods ?? this.mods, key ?? this.key, enabled: enabled ?? this.enabled);

  /// The Windows code of a key that can be part of a shortcut.
  static int? codeFor(LogicalKeyboardKey k) {
    final label = k.keyLabel.toUpperCase();
    if (RegExp(r'^[A-Z0-9]$').hasMatch(label)) return label.codeUnitAt(0);
    final f = RegExp(r'^F(\d+)$').firstMatch(label);
    if (f != null) return 0x6f + int.parse(f[1]!);
    if (k == LogicalKeyboardKey.printScreen) return 0x2c;
    if (k == LogicalKeyboardKey.space) return 0x20;
    if (k == LogicalKeyboardKey.insert) return 0x2d;
    return _special[k]?.$1;
  }
}
