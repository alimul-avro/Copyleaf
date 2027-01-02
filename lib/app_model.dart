import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show PlatformException;
import 'package:material_ui/material_ui.dart' hide Clip, View;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'core/device_names.dart';
import 'core/features.dart';
import 'core/html_tools.dart';
import 'core/save_files.dart';
import 'core/store.dart';
import 'core/updates.dart';
import 'core/version.dart';
import 'core/vault_crypto.dart';
import 'files/engine.dart' show Job, JobState;
import 'files/hub.dart';
import 'lang/engine.dart';
import 'lang/languages.dart';
import 'lang/live.dart';
import 'lang/translator.dart';
import 'platform/native.dart';
import 'sync/dropbox.dart';
import 'sync/google_drive.dart';
import 'sync/lan_sync.dart';
import 'sync/onedrive.dart';
import 'sync/remote.dart';
import 'sync/sync_engine.dart';
import 'sync/webdav.dart';
import 'ui/workspace.dart';

enum PasteAs { normal, plain, file, title }

/// What happens to the formatting of everything that is copied.
enum Formatting { keep, simplify, remove }

/// The sound that plays when a clip is saved or copied. [leaf] is the default.
enum CopySound {
  off('Off'),
  leaf('Leaf (default)'),
  tap('Tap'),
  pop('Pop'),
  chime('Chime'),
  paper('Paper'),
  own('My own');

  const CopySound(this.label);
  final String label;
}

/// What a screenshot or a recording shows.
enum CaptureArea { area, window, screen }

/// What the area that the person marks on the screen is for.
enum OverlayUse { shot, record, text, translate }

/// What happens to a screenshot.
enum AfterShot {
  keep('Copy and keep in Copyleaf'),
  copy('Only copy'),
  file('Copy, keep and save as a file');

  const AfterShot(this.label);
  final String label;
}

enum UpdateStep { idle, checking, current, downloading, ready, ask, failed }

enum SyncPlace { googleDrive, oneDrive, dropbox, webDav, folder }

/// What the window shows now. Everything but [main] is Windows only.
enum Surface { main, pasteMenu, actions, capture, translate }

class AppModel extends ChangeNotifier {
  AppModel(this.store, this._dir, this._settings, {this.testNetwork = false})
      : lan = LanSync(store, (s) => store.setSecret('lan', s), localOnly: testNetwork, port: testNetwork ? 0 : LanSync.defaultPort) {
    DeviceNames.chosen = {...?(_settings['deviceNames'] as Map?)?.cast<String, String>()};
    lan
      ..onChange = _lanChanged
      ..onAsk = _asked
      ..onNewClip = _arrived;
    _sub = store.changes.listen((_) {
      _scheduleSync(const Duration(seconds: 4));
      notifyListeners();
    });
    store.historyLimit = historyLimit;
  }

  final Store store;
  final bool testNetwork;
  final Directory _dir;
  final Map<String, dynamic> _settings;
  late final StreamSubscription<void> _sub;
  Timer? _timer;

  /// Short messages for the snack bar.
  final messages = StreamController<String>.broadcast();

  static Future<AppModel> open() async {
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    final keyFile = File(p.join(dir.path, 'key.bin')), db = p.join(dir.path, 'clips.db');
    final Uint8List key;
    if (await keyFile.exists()) {
      key = await Native.unwrapKey(await keyFile.readAsBytes());
    } else {
      // Never make a new key for old data: that would hide a problem that can be fixed.
      if (await File(db).exists()) throw StoreError('The key file ${keyFile.path} is missing.');
      key = randomBytes(32);
      await keyFile.writeAsBytes(await Native.wrapKey(key), flush: true);
    }
    var settings = <String, dynamic>{};
    try {
      settings = jsonDecode(await File(p.join(dir.path, 'settings.json')).readAsString()) as Map<String, dynamic>;
    } on Exception {
      // First start, or a damaged file: use the defaults.
    }
    final store = await Store.open(db, key, deviceName: settings['deviceName'] as String? ?? await Native.deviceName(), isPhone: Native.isPhone);
    final m = AppModel(store, dir, settings);
    await m._start();
    return m;
  }

  /// Gives a device another name here. This device also tells it to the others.
  Future<void> renameDevice(String shown, String name) async {
    final to = name.trim();
    if (to.isEmpty || to == shown) return;
    final own = store.deviceName == shown || DeviceNames.of(store.deviceName) == shown;
    // Two phones of one model start with the same name. Then old clips can't be told apart.
    if (!own || !lan.devices.any((d) => d.name == store.deviceName)) DeviceNames.rename(shown, to);
    _settings['deviceNames'] = DeviceNames.chosen;
    if (own) {
      _settings['deviceName'] = store.deviceName = to;
      if (on(Feature.connect)) {
        await lan.setOn(false);
        await lan.setOn(true);
      }
    }
    files.changed();
    _save();
  }

  bool get groupDevices => _settings['groupDevices'] != false;
  set groupDevices(bool v) {
    _settings['groupDevices'] = v;
    _save();
  }

  Future<void> _start() async {
    lan.onNamed = (old, now) {
      if (old == store.deviceName || lan.devices.where((d) => d.name == old).length > 1) return;
      DeviceNames.arrived(old, now);
      _settings['deviceNames'] = DeviceNames.chosen;
      _save();
    };
    Native.listen();
    Native.onClipboardChanged = _captureClipboard;
    Native.onPaused = (v) {
      _settings['paused'] = v;
      _save();
    };
    Native.onHotkey = _hotkey;
    Native.onPopupLost = closePopup;
    Native.onReceived = _received;
    Native.onDisconnect = disconnectAll;
    Native.onNetwork = lan.resume;
    Native.onRecorded = recorded;
    Native.onLive = live.pressed;
    Native.onUpdateFailed = _updateFailed;
    await Native.setPaused(paused);
    await _applyHotkeys();
    await Native.ready();
    await _readAuto();
    try {
      lan.clips = on(Feature.clips);
      await lan.setOn(on(Feature.connect));
      await lan.open(await store.secret('lan'));
      if (findable) await lan.setFindable(true);
      _lanChanged();
    } on Exception catch (e) {
      debugPrint('lan: $e');
    }
    await _openSync();
    _own = await Native.folders();
    files.changed();
    _startUpdates();
    // Started with Windows, without a window.
    if (await Native.hidden().catchError((Object _) => false)) onHide();
    notifyListeners();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _rest?.cancel();
    _updates?.cancel();
    _quiet?.cancel();
    updater.close();
    _sub.cancel();
    messages.close();
    asks.close();
    _remote?.close();
    lan.close();
    unawaited(files.close());
    live.stop();
    unawaited(_translator?.then((t) => t.close()));
    store.close();
    super.dispose();
  }

  void say(String s) {
    if (!messages.isClosed) messages.add(s);
  }

  // Features

  /// What is open in tabs.
  final work = Workspace();

  /// The file manager of all devices.
  late final FilesHub files = FilesHub(this);

  Set<String> get _off => {...?(_settings['off'] as List?)?.cast<String>()};

  /// Whether the person left it on, and everything that it needs is on.
  bool on(Feature f) => f.here && chosen(f) && f.needs.every(on);

  /// The switch itself.
  bool chosen(Feature f) {
    if (f != Feature.sharing) return !_off.contains(f.name);
    // Opens this device to others, so it is off until the person turns it on. The first test
    // version had no such choice, and shared only folders that were picked one by one.
    return _settings['shareThis'] as bool? ?? (!_off.contains(f.name) && ((_settings['shares'] as List?)?.isNotEmpty ?? false));
  }

  Future<void> turn(Feature f, bool on) async {
    if (f == Feature.sharing) _settings['shareThis'] = on;
    final off = _off;
    on ? off.remove(f.name) : off.add(f.name);
    _settings['off'] = off.toList();
    _save();
    await _applyFeatures();
  }

  Future<void> _applyFeatures() async {
    lan.clips = on(Feature.clips);
    await lan.setOn(on(Feature.connect)).catchError((Object _) => say("Copyleaf can't use the network here."));
    if (!on(Feature.translation)) {
      if (live.on) await live.stop();
      final t = _translator;
      _translator = null; // Gives back its memory.
      unawaited(t?.then((t) => t.close()));
    }
    if (!on(Feature.recording) && recording) await Native.stopRecording();
    files.changed();
    await _applyHotkeys();
    notifyListeners();
  }

  /// Only the shortcuts of features that are on. The others stay free for other programs.
  List<Hotkey> get activeHotkeys => [
        for (final k in hotkeys)
          if (!Feature.values.any((f) => f.hotkeys.contains(k.id) && !on(f))) k
      ];
  Future<void> _applyHotkeys() async => busyHotkeys = await Native.setHotkeys(activeHotkeys);

  /// Called when a copy or a move of files ends.
  void transferEnded(Job j) {
    final text = j.state == JobState.done ? '${j.title} ${j.move ? 'moved' : 'copied'} to ${j.folder}' : j.problem;
    say(text);
    if (_hidden) _bubble(j.state == JobState.done ? 'Transfer finished' : "A transfer didn't finish", text);
  }

  /// Whether files, captures and editors open in tabs, or take the place of the page.
  bool get tabs => _settings['tabs'] as bool? ?? !Native.isPhone;
  set tabs(bool v) {
    _settings['tabs'] = v;
    _save();
  }

  Directory get folder => _dir;
  Map<String, String> get ownFolders => _own;

  /// A setting of another part of the app.
  Object? setting(String name) => _settings[name];
  void set(String name, Object? v) {
    _settings[name] = v;
    _save();
  }

  // Settings

  Future<void> _writing = Future.value();
  void _save() {
    notifyListeners();
    final text = jsonEncode(_settings);
    _writing = _writing.then((_) async {
      final tmp = File(p.join(_dir.path, 'settings.json.tmp'));
      await tmp.writeAsString(text, flush: true);
      await tmp.rename(p.join(_dir.path, 'settings.json'));
    }).catchError((Object _) => say("The settings can't be saved."));
  }

  ThemeMode get themeMode => ThemeMode.values.asNameMap()[_settings['theme']] ?? ThemeMode.system;
  set themeMode(ThemeMode v) {
    _settings['theme'] = v.name;
    _save();
  }

  int get historyLimit => _settings['limit'] as int? ?? 1000;
  set historyLimit(int v) {
    _settings['limit'] = store.historyLimit = v;
    _save();
  }

  bool get paused => _settings['paused'] as bool? ?? false;
  set paused(bool v) {
    _settings['paused'] = v;
    Native.setPaused(v);
    _save();
  }

  Formatting get formatting => Formatting.values.asNameMap()[_settings['formatting']] ?? Formatting.keep;
  set formatting(Formatting v) {
    _settings['formatting'] = v.name;
    _save();
  }

  CopySound get copySound {
    final s = CopySound.values.asNameMap()[_settings['sound']] ?? CopySound.leaf;
    return s == CopySound.own && ownSoundName == null ? CopySound.leaf : s;
  }

  set copySound(CopySound v) {
    _settings['sound'] = v.name;
    _save();
    playCopySound();
  }

  /// The name of the sound file that the person chose.
  String? get ownSoundName => _settings['ownSoundName'] as String?;

  static const _maxSound = 5 * 1024 * 1024;

  /// Keeps a copy of the chosen file, so that moving the original doesn't matter.
  Future<void> chooseOwnSound() async {
    final f = await Native.pickSound();
    if (f == null) return;
    final from = File(f.path);
    if (await from.length() > _maxSound) throw StoreError('Choose a sound file under 5 MB.');
    // Fails here, before anything changes, if Windows can't play the file.
    await Native.playSound(path: f.path);
    final old = _settings['ownSoundFile'] as String?;
    final name = 'sound-${DateTime.now().millisecondsSinceEpoch}${p.extension(f.name).toLowerCase()}';
    await from.copy(p.join(_dir.path, name));
    _settings['ownSoundFile'] = name;
    _settings['ownSoundName'] = f.name;
    _settings['sound'] = CopySound.own.name;
    _save();
    if (old != null) {
      try {
        await File(p.join(_dir.path, old)).delete();
      } on FileSystemException {
        // It may still be playing. A leftover small file does no harm.
      }
    }
  }

  Future<void> playCopySound() async {
    try {
      switch (copySound) {
        case CopySound.off:
          break;
        case CopySound.own:
          await Native.playSound(path: p.join(_dir.path, _settings['ownSoundFile'] as String));
        case final s:
          await Native.playSound(asset: 'assets/sounds/${s.name}.wav');
      }
    } on Exception catch (e) {
      debugPrint('sound: $e'); // Copying must never fail because of a sound.
    }
  }

  // Presets for screenshots and recordings

  AfterShot get afterShot => AfterShot.values.asNameMap()[_settings['afterShot']] ?? AfterShot.keep;
  set afterShot(AfterShot v) {
    _settings['afterShot'] = v.name;
    _save();
  }

  /// Small notes near the clock for everything that is copied, captured or received.
  bool get bubbles => _settings['bubbles'] as bool? ?? true;
  set bubbles(bool v) {
    _settings['bubbles'] = v;
    _save();
    if (v) _bubble('Notifications are on', 'They look like this.');
  }

  void _bubble(String title, String text, {String path = ''}) {
    if (bubbles) unawaited(Native.notify(title, text, path: path).catchError((Object _) {}));
  }

  void _bubbleFor(Clip c, [String? title]) => _bubble(
      title ??
          switch (c.kind) {
            ClipKind.image => 'Picture copied',
            ClipKind.files => 'Files copied',
            _ => 'Copied',
          },
      c.kind == ClipKind.image ? 'Ready to paste' : c.preview);

  Map<String, String> _own = {};
  String _folder(String setting, String own) =>
      _settings[setting] as String? ?? p.join(_own[own] ?? _dir.path, 'Copyleaf');
  String get shotFolder => _folder('shotFolder', 'pictures');
  String get recordingFolder => _folder('recordingFolder', 'videos');

  Future<void> chooseShotFolder() => _chooseFolder('shotFolder', shotFolder);
  Future<void> chooseRecordingFolder() => _chooseFolder('recordingFolder', recordingFolder);
  Future<void> _chooseFolder(String setting, String now) async {
    final path = await Native.pickFolder(now);
    if (path == null) return;
    _settings[setting] = path;
    _save();
  }

  List<int> busyHotkeys = [];
  List<Hotkey> get hotkeys => [for (final d in Hotkey.defaults) chosenKeys(d)];

  /// What the person chose in place of a default.
  Hotkey chosenKeys(Hotkey d) => switch ((_settings['hotkeys'] as Map<String, dynamic>?)?['${d.id}']) {
        [final int mods, final int key, final bool on] => d.change(mods: mods, key: key, enabled: on),
        _ => d,
      };

  static final _inside = {for (final g in Hotkey.inside.values) for (final k in g) k.id: k};

  /// A shortcut inside Copyleaf.
  Hotkey keyOf(int id) => chosenKeys(_inside[id]!);

  /// The name of a button, with its shortcut.
  String withKeys(String name, int id) => keyOf(id).enabled ? '$name (${keyOf(id).label})' : name;
  String keyLabel(int id) => keyOf(id).enabled ? keyOf(id).label : '';

  /// The shortcut that already uses the keys of [k].
  Hotkey? usedBy(Hotkey k) => [...activeHotkeys, for (final d in _inside.values) chosenKeys(d)].where(k.clashes).firstOrNull;

  Future<void> resetInsideKeys() async {
    (_settings['hotkeys'] as Map?)?.removeWhere((id, _) => int.parse(id as String) > 100);
    _save();
  }

  Future<void> setHotkey(Hotkey k) async {
    (_settings['hotkeys'] ??= <String, dynamic>{})['${k.id}'] = [k.mods, k.key, k.enabled];
    if (!k.isInside) await _applyHotkeys();
    _save();
  }

  // Saving clips

  bool _capturing = false, _again = false;

  Future<void> _captureClipboard() async {
    if (paused) return;
    if (_capturing) {
      _again = true;
      return;
    }
    _capturing = true;
    try {
      do {
        _again = false;
        if (await saveClipboard() case final c?) {
          unawaited(playCopySound());
          _bubbleFor(c);
        }
      } while (_again);
    } on Exception catch (e) {
      debugPrint('capture: $e');
    } finally {
      _capturing = false;
    }
  }

  /// Saves what is on the clipboard now. Returns null when there is nothing to save.
  Future<Clip?> saveClipboard() async {
    final f = await Native.readClipboard();
    if (f.isEmpty) return null;
    return store.clip(await store.add(applyFormatting(f, formatting)));
  }

  static Formats applyFormatting(Formats f, Formatting how) {
    if (how == Formatting.keep || f.containsKey('files') || f.containsKey('png')) return f;
    final html = f['html'];
    if (how == Formatting.simplify && html != null) {
      return {
        'text': ?f['text'],
        'html': utf8.encode(simplifyHtml(utf8.decode(html, allowMalformed: true))),
      };
    }
    final text = Store.textOf(f);
    return text == null || text.isEmpty ? f : textClip(text);
  }

  /// Android only: what the phone saves without a tap.
  bool autoCopy = false, autoShots = false;
  Future<void> _readAuto() async {
    if (!Native.isPhone) return;
    final (copy, shots) = await (Native.copyWatch(), Native.screenshots()).wait;
    if (copy == autoCopy && shots == autoShots) return;
    autoCopy = copy;
    autoShots = shots;
    notifyListeners();
  }

  Future<void> setAutoCopy(bool on) async {
    await Native.setCopyWatch(on);
    if (on) return; // Known when the person comes back from Android's settings.
    autoCopy = false;
    notifyListeners();
  }

  Future<void> setAutoShots(bool on) async {
    autoShots = await Native.setScreenshots(on);
    if (on && !autoShots) say('Allow Copyleaf to see your photos, and try again');
    notifyListeners();
  }

  Future<void> _received(Map<Object?, Object?> m) async {
    try {
      if (m['copied'] case final Map<Object?, Object?> f) {
        final formats = applyFormatting(f.cast<String, Uint8List>(), formatting);
        await store.add(formats);
        unawaited(playCopySound());
        return _scheduleSync(Duration.zero);
      }
      if (m.containsKey('screenshot')) {
        if (m['screenshot'] case final Uint8List png) {
          await store.add({'png': png});
          await Native.writeClipboard({'png': png});
          unawaited(playCopySound());
          say('Screenshot saved');
          _scheduleSync(Duration.zero);
        }
        return;
      }
      if (m['text'] case final String s when s.trim().isNotEmpty) {
        await store.add(textClip(s));
        unawaited(playCopySound());
        say('Saved to Copyleaf');
      } else if (m['image'] case final Uint8List png) {
        await store.add({'png': png});
        unawaited(playCopySound());
        say('Saved to Copyleaf');
      } else if (m['save'] == true) {
        await saveFromPhone();
      } else if (m.containsKey('image')) {
        say("This picture can't be opened.");
      }
      // Leave no wait before the PC gets it.
      _scheduleSync(Duration.zero);
    } on Exception catch (e) {
      say('$e');
    }
  }

  /// The Save button. Android gives the clipboard only to the app in front, and only once
  /// it has the focus.
  Future<void> saveFromPhone() async {
    for (var i = 0; i < 10; i++) {
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) break;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    final saved = await saveClipboard() != null;
    if (saved) unawaited(playCopySound());
    say(saved ? 'Saved' : 'There is nothing on the clipboard to save');
  }

  // Using clips

  Future<Formats> _prepared(Clip c, PasteAs how) async {
    if (how == PasteAs.title) return textClip(c.title.isEmpty ? c.preview : c.title);
    final f = await store.formats(c.id);
    switch (how) {
      case PasteAs.plain:
        final t = Store.textOf(f);
        return t == null || t.isEmpty ? f : textClip(t);
      case PasteAs.file when !f.containsKey('files'):
        return {'files': utf8.encode(await saveAsFile(c))};
      default:
        // HTML and RTF alone paste nothing into a plain text field.
        final t = f.containsKey('png') || f.containsKey('text') || f.containsKey('files') ? null : Store.textOf(f);
        return t == null ? f : {...f, 'text': utf8.encode(t)};
    }
  }

  Future<void> copy(Clip c, {PasteAs how = PasteAs.normal}) async {
    try {
      if (!await Native.writeClipboard(await _prepared(c, how))) {
        say("This clip can't be copied");
        return;
      }
      unawaited(playCopySound());
      say('Copied');
      _bubbleFor(c);
    } on Exception catch (e) {
      say('$e');
    }
  }

  /// The clip after the one that was pasted last, so that a series can be pasted in order.
  String? _lastPasted;
  int pasteStart(List<Clip> clips) {
    final i = clips.indexWhere((c) => c.id == _lastPasted);
    return i < 0 || i + 1 >= clips.length ? 0 : i + 1;
  }

  Future<void> paste(Clip c, {PasteAs how = PasteAs.normal}) async {
    if (!Native.isWindows) return copy(c, how: how);
    try {
      final ok = await Native.writeClipboard(await _prepared(c, how));
      surface = Surface.main;
      notifyListeners();
      if (!ok) return say("This clip can't be copied");
      _lastPasted = c.id;
      await Native.paste();
    } on Exception catch (e) {
      say('$e');
    }
  }

  /// Adds the result of an action and puts it on the clipboard.
  Future<void> addResult(Formats f) async {
    await store.add(f);
    await Native.writeClipboard(f);
    say('Copied the result');
  }

  /// Writes the clip to a temporary file and returns its path.
  Future<String> saveAsFile(Clip c) async {
    final f = await store.formats(c.id);
    final ending = f['png'] == null && f['html'] != null ? 'html' : saveTypes(f).first.ending;
    final dir = Directory(p.join((await getTemporaryDirectory()).path, 'copyleaf'));
    await dir.create(recursive: true);
    final file = File(p.join(dir.path, '${_nameOf(c)}.$ending'));
    await file.writeAsBytes(await contentsAs(f, ending));
    return file.path;
  }

  static String _nameOf(Clip c) =>
      c.title.isEmpty && c.kind == ClipKind.image ? datedName('Picture', DateTime.fromMillisecondsSinceEpoch(c.created)) : fileNameFrom(c.title.isEmpty ? c.preview : c.title);

  /// Asks for a place and saves the clip there: a picture as a picture, text as text, and
  /// copied files and recordings as they are.
  Future<void> saveAs(Clip c) async {
    final f = await store.formats(c.id);
    final types = saveTypes(f);
    if (Native.isPhone) {
      if (types.isEmpty) return say('These files are on ${c.from}');
      final t = types.first;
      final data = Uint8List.fromList(await contentsAs(f, t.ending));
      if (await Native.saveDocument('${_nameOf(c)}.${t.ending}', t.mime, data)) say('Saved');
      return;
    }
    if (types.isNotEmpty) {
      final path = await Native.pickSavePath(_nameOf(c), [for (final t in types) ...[t.name, t.ending]]);
      if (path == null) return;
      await File(path).writeAsBytes(await contentsAs(f, p.extension(path).replaceFirst('.', '')));
      return say('Saved ${p.basename(path)}');
    }
    final paths = utf8.decode(f['files']!).split('\n').where((x) => x.isNotEmpty).toList();
    for (final x in paths) {
      if (await FileSystemEntity.type(x) == FileSystemEntityType.notFound) {
        return say("${p.basename(x)} isn't in its folder any more");
      }
    }
    if (paths.length == 1 && await FileSystemEntity.isFile(paths[0])) {
      final ending = p.extension(paths[0]).replaceFirst('.', '');
      final path = await Native.pickSavePath(
          p.basename(paths[0]), ending.isEmpty ? [] : ['${ending.toUpperCase()} file', ending]);
      if (path == null) return;
      if (!p.equals(path, paths[0])) await File(paths[0]).copy(path);
      return say('Saved ${p.basename(path)}');
    }
    final folder = await Native.pickFolder(p.dirname(paths[0]));
    if (folder == null) return;
    await copyInto(paths, folder);
    say('Saved ${paths.length} ${paths.length == 1 ? 'folder' : 'files'} in ${p.basename(folder)}');
  }

  // The window on Windows

  Surface surface = Surface.main;

  /// The clip that the actions popup is about.
  Clip? actionClip;
  Uint8List? screenshot;
  Map<String, Object?> _shotArea = {};

  OverlayUse overlayFor = OverlayUse.shot;

  /// A clip that the main window should open in the editor.
  final editRequests = StreamController<Clip>.broadcast();

  /// What the translation popup opens with.
  ({String text, Uint8List? png})? toTranslate;

  /// Translates the selection of any program, or the latest clip when there is none.
  Future<void> translateAnything() async {
    if (surface == Surface.translate) return closePopup();
    if (surface != Surface.main || !on(Feature.translation)) return;
    Formats f = {};
    if (await Native.copySelection()) {
      for (var i = 0; i < 4 && f.isEmpty; i++) {
        try {
          f = await Native.readClipboard();
        } on PlatformException {
          // The program still writes it.
          await Future<void>.delayed(const Duration(milliseconds: 80));
        }
      }
    }
    final latest = store.list(const HistoryView()).firstOrNull;
    if ((Store.textOf(f) ?? '').trim().isEmpty && f['png'] == null && latest != null) f = await store.formats(latest.id);
    final text = f['files'] == null ? Store.textOf(f)?.trim() ?? '' : '';
    toTranslate = (text: text, png: text.isEmpty ? f['png'] : null);
    surface = Surface.translate;
    notifyListeners();
    await Native.showPopup(520, 500);
  }

  Future<void> _hotkey(int id) async {
    final history = store.list(const HistoryView());
    switch (id) {
      case Hotkey.pasteMenu:
        if (surface == Surface.pasteMenu) return closePopup();
        surface = Surface.pasteMenu;
        notifyListeners();
        await Native.showPopup(400, 540);
      case Hotkey.actions when history.isNotEmpty:
        actionClip = history.first;
        surface = Surface.actions;
        notifyListeners();
        await Native.showPopup(400, 540);
      case Hotkey.edit when history.isNotEmpty:
        await Native.showMain();
        editRequests.add(history.first);
      case Hotkey.screenshot:
        await takeScreenshot(CaptureArea.area);
      case Hotkey.window:
        await takeScreenshot(CaptureArea.window);
      case Hotkey.screen:
        await takeScreenshot(CaptureArea.screen);
      case Hotkey.extract:
        await extractFromScreen();
      case Hotkey.translate:
        await translateScreen();
      case Hotkey.translateText:
        await translateAnything();
      case Hotkey.recordArea:
        await record(CaptureArea.area);
      case Hotkey.recordWindow:
        await record(CaptureArea.window);
      case Hotkey.recordScreen:
        await record(CaptureArea.screen);
    }
  }

  Future<void> closePopup() async {
    if (surface == Surface.main) return;
    surface = Surface.main;
    if (screenshot case final s?) unawaited(MemoryImage(s).evict()); // It is as large as the screen.
    screenshot = null;
    toTranslate = null;
    notifyListeners();
    await Native.closePopup();
  }

  /// With [fromApp], this window was in front only to choose this, so it steps aside.
  Future<void> takeScreenshot(CaptureArea what, {bool fromApp = false}) async {
    if (surface != Surface.main || !on(Feature.screenshots)) return;
    if (what == CaptureArea.area) return _showOverlay(OverlayUse.shot);
    try {
      if (fromApp) await Native.stepAside();
      final Uint8List? png;
      try {
        png = what == CaptureArea.window ? await Native.captureWindow() : (await Native.capture(overlay: false))?['png'] as Uint8List?;
      } finally {
        if (fromApp) await Native.showMain();
      }
      if (png != null) await finishShot(png);
    } on Exception {
      say(what == CaptureArea.window ? "This window can't be captured" : "The screen can't be captured");
    }
  }

  Future<void> _showOverlay(OverlayUse use, {bool fromApp = false}) async {
    _overlayFromApp = fromApp;
    try {
      final shot = await Native.capture();
      if (shot == null) return;
      screenshot = shot.remove('bmp') as Uint8List;
      _shotArea = shot;
      overlayFor = use;
      surface = Surface.capture;
      notifyListeners();
      await Native.showOverlay(shot);
    } on Exception {
      say("The screen can't be captured");
    }
  }

  /// Copies a screenshot, and keeps or saves it as the person set. Returns its clip when it is kept.
  Future<Clip?> finishShot(Uint8List png, {bool keep = false, bool toFile = false}) async {
    final how = afterShot;
    final clip = keep || toFile || how != AfterShot.copy ? store.clip(await store.add({'png': png})) : null;
    if (!await Native.writeClipboard({'png': png})) say("The screenshot can't be copied");
    unawaited(playCopySound());
    if (toFile || how == AfterShot.file) {
      try {
        final path = await freePath(shotFolder, datedName('Screenshot', DateTime.now()), 'png');
        await File(path).writeAsBytes(png);
        say('Saved ${p.basename(path)}');
        _bubble('Screenshot copied and saved', p.basename(path), path: path);
      } on FileSystemException {
        say("The screenshot can't be saved in $shotFolder");
      }
    } else {
      say('Screenshot copied');
      _bubble('Screenshot copied', 'Ready to paste');
    }
    return clip;
  }

  /// Lets the person mark an area, and copies the text in it.
  Future<void> extractFromScreen() async => surface == Surface.main && on(Feature.extract) ? _showOverlay(OverlayUse.text) : null;

  Future<void> extractText(Uint8List png) async {
    try {
      final text = Native.isPhone ? await Native.recognizeText(png) : await readPicture(await Translator.decode(png), png);
      if (text == null) return;
      final f = textClip(text);
      await store.add(f);
      if (!await Native.writeClipboard(f)) return say("The text can't be copied");
      unawaited(playCopySound());
      say('Text copied');
      _bubble('Text copied', utf8.decode(f['text']!));
    } on Exception catch (e) {
      final why = switch (e) { LangError(:final message) || PlatformException(:final String message) => message, _ => "The text in this picture can't be read." };
      say(why);
      _bubble('No text copied', why);
    }
  }

  // Translating

  Future<Translator>? _translator;

  /// Loaded when it is needed first.
  Future<Translator> get translator => _translator ??= testTranslator != null ? Future.value(testTranslator) : Translator.open(_dir);

  /// Takes the place of the real one.
  Translator? testTranslator;

  /// The translation that runs over the screen.
  late final LiveTranslation live = LiveTranslation(this);

  /// The code of the language to translate to. Text that is already in it goes to [translateOther].
  String get translateTo => _settings['translateTo'] as String? ?? 'en';
  set translateTo(String v) {
    if (v == translateOther) _settings['translateOther'] = translateTo;
    _settings['translateTo'] = v;
    _save();
  }

  String get translateOther => _settings['translateOther'] as String? ?? 'bn';
  set translateOther(String v) {
    if (v == translateTo) _settings['translateTo'] = translateOther;
    _settings['translateOther'] = v;
    _save();
  }

  /// The codes of the languages that pictures are read in.
  List<String> get readLanguages => (_settings['readLanguages'] as List<dynamic>?)?.cast<String>() ?? const ['en', 'bn'];
  set readLanguages(List<String> v) {
    _settings['readLanguages'] = v.isEmpty ? null : v;
    _save();
  }

  /// Whether live translations cover the original. Otherwise they are in the bar below it.
  bool get liveOver => _settings['liveOver'] as bool? ?? true;
  set liveOver(bool v) {
    _settings['liveOver'] = v;
    _save();
  }

  Language targetFor(Languages all, Language from) =>
      all.of(from.code == translateTo ? translateOther : translateTo) ?? (from == all.english ? all.bangla : all.english);

  /// Gets what reads the chosen languages. They were chosen, so this doesn't ask.
  Future<List<Language>> readersFor(Translator t, {Language? only, void Function(double part)? progress}) async {
    final from = [?only, if (only == null) for (final c in readLanguages) ?t.languages.of(c)];
    final missing = t.missingReaders(from);
    if (missing.isNotEmpty) await t.get(missing, progress: progress);
    return from;
  }

  /// The text in a picture, with a line for each line. [png] is the same picture.
  Future<String> readPicture(Pixels picture, Uint8List? png, {Language? only, void Function(double part)? progress}) async {
    LangError? problem;
    var text = '';
    try {
      final t = await translator;
      final lines = await t.read(picture, await readersFor(t, only: only, progress: progress));
      final b = StringBuffer();
      for (final (i, block) in TextBlock.of(lines).indexed) {
        if (i > 0) b.write(block.lines.first.starts ? '\n\n' : '\n');
        b.write(block.lines.map((l) => l.text).join('\n'));
      }
      text = b.toString();
      final others = (only == null ? readLanguages : [only.code]).where((c) => c != 'en' && c != 'bn');
      if (text.isNotEmpty && (others.isNotEmpty || Languages.scriptOf(text) != 'Latin')) return text;
    } on LangError catch (e) {
      problem = e;
    }
    // Windows reads English text itself, a little better.
    if (png != null) {
      try {
        final own = await Native.recognizeText(png);
        if (own != null && own.trim().isNotEmpty) return own;
      } on PlatformException {
        // It has no reader here, or found nothing.
      }
    }
    if (text.isNotEmpty) return text;
    throw problem ?? LangError('No text was found. If it is in a different language, add that one in Settings.');
  }

  /// Lets the person mark an area, and shows its translation there until they close it.
  Future<void> translateScreen({bool fromApp = false}) async {
    if (live.on) return live.stop();
    if (surface == Surface.main && on(Feature.translation)) {
      // The area is behind this window, so it steps aside after the choice.
      await _showOverlay(OverlayUse.translate, fromApp: fromApp || WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed);
    }
  }

  /// [area] is in pixels from the top left of the overlay.
  Future<void> translateArea(Rect? area) async {
    if (_overlayFromApp) await Native.stepAside();
    await live.start({
        'left': (_shotArea['left'] as int? ?? 0) + (area?.left.round() ?? 0),
        'top': (_shotArea['top'] as int? ?? 0) + (area?.top.round() ?? 0),
        'width': area?.width.round() ?? _shotArea['width'],
        'height': area?.height.round() ?? _shotArea['height'],
    });
  }

  /// Translates [text] to the language that is set, and copies the result.
  Future<void> translateAndCopy(String text) async {
    final t = await translator, from = t.languages.detect(text, usual: readLanguages);
    if (from == null) throw LangError('There is nothing to translate.');
    final to = targetFor(t.languages, from), missing = t.missing(from, to);
    if (missing.isNotEmpty) {
      if (!await Native.unmetered()) throw LangError('Open Translate once to get ${from == t.languages.english ? to : from}.');
      say('Getting the language, ${(Translator.sizeOf(missing) / 1e6).ceil()} MB, only once');
      await t.get(missing);
    }
    final result = await t.translate(text, from, to);
    await addResult(textClip(result));
    _bubble('Translation copied', result);
  }

  // Recording

  bool recording = false, _showAfter = false, _overlayFromApp = false;

  /// Starts a recording, or stops the one that runs. [area] is for [CaptureArea.area], in
  /// pixels from the top left of the overlay.
  Future<void> record(CaptureArea what, {Rect? area, bool fromApp = false}) async {
    if (recording) return Native.stopRecording();
    if (!on(Feature.recording)) return;
    if (what == CaptureArea.area && area == null) {
      return surface == Surface.main ? _showOverlay(OverlayUse.record, fromApp: fromApp) : null;
    }
    if (surface != Surface.main) return;
    try {
      final path = await freePath(recordingFolder, datedName('Recording', DateTime.now()), 'mp4');
      recording = await Native.record({
        'kind': what.name,
        'path': path,
        'aside': fromApp || area != null,
        if (area != null) ...{
          'left': (_shotArea['left'] as int? ?? 0) + area.left.round(),
          'top': (_shotArea['top'] as int? ?? 0) + area.top.round(),
          'width': area.width.round(),
          'height': area.height.round(),
        },
      });
      _showAfter = fromApp || area != null && _overlayFromApp;
      if (!recording) say("The recording can't start. Choose a larger area.");
      notifyListeners();
    } on FileSystemException {
      say("Recordings can't be saved in $recordingFolder. Choose a different folder in Settings.");
    } on Exception {
      say("The recording can't start");
    }
  }

  /// What Windows says when a recording ends.
  Future<void> recorded(Map<Object?, Object?> m) async {
    recording = false;
    notifyListeners();
    if (m['saved'] != true) {
      _bubble('The recording failed', 'Check its folder in Settings.');
      return say('The recording failed. Check its folder in Settings.');
    }
    final path = m['path']! as String, f = {'files': utf8.encode(path)};
    try {
      await store.add(f);
      await Native.writeClipboard(f);
      unawaited(playCopySound());
      say(m['whole'] == true ? 'Saved ${p.basename(path)}' : 'The recording stopped early. The first part is saved.');
      _bubble(m['whole'] == true ? 'Recording saved' : 'The recording stopped early', p.basename(path), path: path);
      if (_showAfter) await Native.showMain();
    } on Exception catch (e) {
      say('$e');
    }
  }

  // Sync

  /// Real-time sync with devices on the same network.
  final LanSync lan;

  /// Puts a new clip from another device on this clipboard, ready to paste.
  bool get copyArrivals => _settings['copyArrivals'] as bool? ?? true;
  set copyArrivals(bool v) {
    _settings['copyArrivals'] = v;
    _save();
  }

  /// First connections that wait for this person.
  final asks = StreamController<LanAsk>.broadcast();

  Future<void> _asked(LanAsk ask) async {
    await Native.showMain();
    if (!asks.isClosed) asks.add(ask);
  }

  /// Lets phones and other PCs find this PC.
  bool get findable => !Native.isPhone && (_settings['findable'] as bool? ?? true);
  set findable(bool v) {
    _settings['findable'] = v;
    unawaited(lan.setFindable(v).catchError((Object _) => say("Copyleaf can't use the network here.")));
    _save();
  }

  /// PCs on this network that this device hasn't joined.
  List<LanPlace> nearby = [];
  bool _looking = false;
  Future<void> lookAround() async {
    if (!on(Feature.connect) || _looking || testNetwork) return;
    _looking = true;
    try {
      final now = await lan.nearby();
      if (now.map((p) => p.id).join() != nearby.map((p) => p.id).join()) {
        nearby = now;
        notifyListeners();
      } else {
        nearby = now;
      }
    } finally {
      _looking = false;
    }
  }

  Iterable<LanDevice> get _hubs => !lan.on ? const [] : lan.devices.where((d) => d.isHub && !d.off && !d.rejected);

  String? _runningFor = ''; // Not null, so that the first answer always reaches Android.
  void _lanChanged() {
    notifyListeners();
    files.changed();
    if (!Native.isPhone) return;
    final on = _hubs.where((d) => d.connected).map((d) => d.label).join(', ');
    final text = _hubs.isEmpty
        ? null
        : on.isEmpty
            ? 'Looking for ${_hubs.map((d) => d.label).join(', ')}'
            : 'Connected to $on';
    if (text == _runningFor) return;
    _runningFor = text;
    unawaited(Native.keepRunning(text).catchError((Object e) => debugPrint('background: $e')));
  }

  /// Until the person connects again.
  Future<void> disconnectAll() async {
    for (final d in _hubs.toList()) {
      await lan.setOff(d, true);
    }
  }

  Future<void> _arrived(String id) async {
    final c = store.clip(id);
    if (!copyArrivals || c == null || c.folder != null) return;
    // Old clips also arrive, when a device joins or was away. The clocks may differ a little.
    if ((DateTime.now().millisecondsSinceEpoch - c.created).abs() > 60000) return;
    try {
      if (await Native.writeClipboard(await _prepared(c, PasteAs.normal))) {
        say('Copied from ${c.from}');
        _bubbleFor(c, 'Copied from ${c.from}');
      }
    } on Exception catch (e) {
      debugPrint('arrival: $e');
    }
  }

  SyncEngine? _engine;
  Remote? _remote;
  SyncPlace? syncPlace;
  bool syncing = false;
  DateTime? lastSync;
  String? syncError;
  bool get syncOn => _engine != null;
  bool get anySync => syncOn || lan.devices.isNotEmpty;

  Future<void> _openSync() async {
    final raw = await store.secret('sync');
    if (raw != null) {
      final j = jsonDecode(raw) as Map<String, dynamic>;
      try {
        syncPlace = SyncPlace.values.byName(j['place'] as String);
        final login = _login = (j['login'] as Map).cast<String, String>();
        final key = base64.decode(j['key'] as String);
        _remote = _makeRemote(syncPlace!, login);
        _engine = SyncEngine(store, _remote!, key);
        _scheduleSync(Duration.zero);
      } on SyncError catch (e) {
        syncError = e.message;
      }
    }
    notifyListeners();
  }

  Map<String, String> _login = {};

  /// The WebDAV address in use, to tell the services apart.
  String get syncUrl => _login['url'] ?? '';

  Future<void> _saveLogin(SyncPlace place, Map<String, String> login, Uint8List key) =>
      store.setSecret('sync', jsonEncode({'place': place.name, 'login': login, 'key': base64.encode(key)}));

  Remote _makeRemote(SyncPlace place, Map<String, String> login) => switch (place) {
        SyncPlace.dropbox => DropboxRemote(login['token']!),
        SyncPlace.oneDrive => OneDriveRemote(login['token']!, onNewToken: (t) {
            login['token'] = t;
            // While connecting, the login isn't in use yet and is saved at the end.
            final e = _engine;
            if (identical(login, _login) && e != null) unawaited(_saveLogin(place, login, e.key));
          }),
        SyncPlace.googleDrive => GoogleDriveRemote(login['token']!),
        SyncPlace.webDav => WebDavRemote(login['url']!, login['user']!, login['password']!),
        SyncPlace.folder => FolderRemote(login['path']!),
      };

  Future<void> connectSync(SyncPlace place, Map<String, String> login, String password) async {
    final remote = _makeRemote(place, login);
    try {
      final key = await SyncEngine.unlock(remote, password);
      await _saveLogin(place, login, key);
      _remote?.close();
      _login = login;
      _remote = remote;
      _engine = SyncEngine(store, remote, key);
    } catch (_) {
      remote.close();
      rethrow;
    }
    syncPlace = place;
    syncError = null;
    lastSync = null;
    notifyListeners();
    unawaited(syncNow());
  }

  /// Stops syncing here. The clips stay on this device and in the storage.
  Future<void> disconnectSync() async {
    await store.setSecret('sync', null);
    _timer?.cancel();
    _remote?.close();
    _login = {};
    _remote = _engine = syncPlace = syncError = lastSync = null;
    notifyListeners();
  }

  int _failures = 0;
  void _scheduleSync(Duration wait) {
    if (_engine == null) return;
    _timer?.cancel();
    _timer = Timer(wait, syncNow);
  }

  Future<void> syncNow() async {
    final engine = _engine;
    if (engine == null) return;
    if (syncing) return _scheduleSync(const Duration(seconds: 2));
    _timer?.cancel();
    syncing = true;
    notifyListeners();
    try {
      await engine.run();
      if (engine == _engine) {
        syncError = null;
        lastSync = DateTime.now();
      }
      _failures = 0;
    } catch (e) {
      if (engine == _engine) syncError = e is SyncError ? e.message : "Sync didn't finish. Copyleaf will try again.";
      debugPrint('sync: $e');
      _failures++;
    }
    syncing = false;
    notifyListeners();
    // Look for clips from the other device every half minute, and less often while failing.
    final again = Duration(seconds: 30 << _failures.clamp(0, 5));
    if (_timer?.isActive != true) _scheduleSync(again);
  }

  // Updates

  Updater updater = Updater();
  UpdateStep updateStep = UpdateStep.idle;
  double updatePart = 0;
  String? updateVersion, updateProblem;
  String? _updatePath;
  Timer? _updates, _quiet;
  bool _hidden = false;

  bool get autoUpdate => _settings['autoUpdate'] as bool? ?? true;
  set autoUpdate(bool v) {
    _settings['autoUpdate'] = v;
    _save();
    if (v) unawaited(_updateRound());
  }

  Directory get _updateFolder => Directory(p.join(_dir.path, 'update'));

  void _startUpdates() {
    if (testNetwork || !Native.supported) return;
    // Late enough to not slow the start. The hourly look costs nothing: it compares two times.
    _updates = Timer(const Duration(minutes: 1), () async {
      if (_settings['updateTried'] == appVersion && await _updateFolder.exists()) {
        await _updateFolder.delete(recursive: true).catchError((Object _) => _updateFolder);
      }
      await _updateRound();
      _updates = Timer.periodic(const Duration(hours: 1), (_) => _updateRound());
    });
  }

  Future<void> _updateRound() async {
    if (!autoUpdate || testNetwork) return;
    if (updateStep == UpdateStep.ready || updateStep == UpdateStep.ask) return _updateQuietly();
    final now = DateTime.now().millisecondsSinceEpoch, last = _settings['updateCheck'] as int? ?? 0;
    // A clock that was set back must not stop the checks.
    if ((now - last).abs() < const Duration(hours: 23).inMilliseconds) return;
    if (!await Native.unmetered()) return;
    await checkForUpdate(byHand: false);
    if (updateStep == UpdateStep.ready) await _updateQuietly();
  }

  /// Looks for a new version and downloads it.
  Future<void> checkForUpdate({bool byHand = true}) async {
    if (updateStep == UpdateStep.checking || updateStep == UpdateStep.downloading) return;
    void step(UpdateStep s) {
      updateStep = s;
      notifyListeners();
    }

    updateProblem = null;
    step(UpdateStep.checking);
    try {
      final u = await updater.check(phone: Native.isPhone);
      _settings['updateCheck'] = DateTime.now().millisecondsSinceEpoch;
      _save();
      if (u == null) {
        // Also removes what the last update left.
        if (await _updateFolder.exists()) await _updateFolder.delete(recursive: true).catchError((Object _) => _updateFolder);
        return step(UpdateStep.current);
      }
      updateVersion = u.version;
      updatePart = 0;
      step(UpdateStep.downloading);
      final file = await updater.download(u, _updateFolder, onProgress: (x) {
        if (x - updatePart < 0.01) return;
        updatePart = x;
        notifyListeners();
      });
      _updatePath = Native.isPhone ? file.path : await Updater.unpack(file);
      step(UpdateStep.ready);
    } on Exception catch (e) {
      updateProblem = e is UpdateError ? e.message : "The update can't be saved on this device.";
      step(byHand ? UpdateStep.failed : UpdateStep.idle);
    }
  }

  /// Installs the downloaded version now. On Windows, Copyleaf closes and opens again.
  Future<void> installUpdate({bool quiet = false}) async {
    final path = _updatePath;
    if (path == null || recording || surface != Surface.main) return;
    // Saved first, because this program ends when it works.
    _settings['updateTried'] = updateVersion;
    _save();
    await _writing;
    final r = await Native.applyUpdate(path, quiet: quiet);
    if (r == 'ask') {
      updateStep = UpdateStep.ask;
      _settings.remove('updateTried');
      _save();
    }
    if (r == 'blocked') _updateFailed();
    notifyListeners();
  }

  /// Installs it while nobody uses Copyleaf. Tries each version once, so that a problem
  /// can't make it restart again and again.
  Future<void> _updateQuietly() async {
    if (!autoUpdate || recording || surface != Surface.main || _updatePath == null) return;
    if (_settings['updateTried'] == updateVersion) return;
    if (!(Native.isWindows ? await Native.hidden() : _hidden)) return;
    await installUpdate(quiet: true);
  }

  void _updateFailed() {
    updateStep = UpdateStep.failed;
    updateProblem = "Version $updateVersion can't be installed here. Download it instead.";
    notifyListeners();
  }

  bool _told = false;
  void _nowHidden(bool v) {
    _hidden = v;
    if (!v && !_told && (updateStep == UpdateStep.ready || updateStep == UpdateStep.ask)) {
      _told = true;
      say('Version $updateVersion is ready. Open Settings to install it.');
    }
    _quiet?.cancel();
    if (v && _updatePath != null) _quiet = Timer(Duration(seconds: Native.isPhone ? 5 : 120), _updateQuietly);
  }

  Timer? _rest;

  /// While Copyleaf waits in the tray, it gives back the memory that only the window needs.
  void onHide() {
    _nowHidden(true);
    if (!Native.isWindows) return;
    _rest?.cancel();
    _rest = Timer(const Duration(seconds: 20), () {
      PaintingBinding.instance.imageCache
        ..clear()
        ..clearLiveImages();
      Native.rest().catchError((Object _) {});
    });
  }

  void onShow() {
    _nowHidden(false);
    _rest?.cancel();
  }

  void onResume() {
    if (Native.isPhone) {
      lan.resume();
      unawaited(_readAuto().catchError((Object _) {}));
      unawaited(_updateRound());
    }
    _scheduleSync(Duration.zero);
  }

  /// Without a connected PC, Android stops background work.
  void onPause() {
    if (!Native.isPhone) return;
    _timer?.cancel();
    if (_hubs.isEmpty) lan.pause();
  }
}

/// Gives the widgets below it access to the model, and rebuilds them when it changes.
class AppScope extends InheritedNotifier<AppModel> {
  const AppScope({super.key, required AppModel model, required super.child}) : super(notifier: model);
  static AppModel of(BuildContext c) => c.dependOnInheritedWidgetOfExactType<AppScope>()!.notifier!;
  static AppModel read(BuildContext c) => c.getInheritedWidgetOfExactType<AppScope>()!.notifier!;
}
