import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart' hide Clip, View;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'core/html_tools.dart';
import 'core/store.dart';
import 'core/vault_crypto.dart';
import 'platform/native.dart';
import 'sync/dropbox.dart';
import 'sync/google_drive.dart';
import 'sync/lan_sync.dart';
import 'sync/onedrive.dart';
import 'sync/remote.dart';
import 'sync/sync_engine.dart';
import 'sync/webdav.dart';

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

enum SyncPlace { googleDrive, oneDrive, dropbox, webDav, folder }

/// What the window shows now. Everything but [main] is Windows only.
enum Surface { main, pasteMenu, actions, capture }

class AppModel extends ChangeNotifier {
  AppModel(this.store, this._dir, this._settings, {this.testNetwork = false})
      : lan = LanSync(store, (s) => store.setSecret('lan', s), localOnly: testNetwork, port: testNetwork ? 0 : LanSync.defaultPort) {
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
    final store = await Store.open(db, key, deviceName: await Native.deviceName(), isPhone: Native.isPhone);
    final m = AppModel(store, dir, settings);
    await m._start();
    return m;
  }

  Future<void> _start() async {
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
    await Native.setPaused(paused);
    busyHotkeys = await Native.setHotkeys(hotkeys);
    final first = await Native.ready();
    if (first != null) _received(first);
    try {
      await lan.open(await store.secret('lan'));
      if (findable) await lan.setFindable(true);
      _lanChanged();
    } on Exception catch (e) {
      debugPrint('lan: $e');
    }
    await _openSync();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _sub.cancel();
    messages.close();
    asks.close();
    _remote?.close();
    lan.close();
    store.close();
    super.dispose();
  }

  void say(String s) {
    if (!messages.isClosed) messages.add(s);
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

  List<int> busyHotkeys = [];
  List<Hotkey> get hotkeys {
    final saved = _settings['hotkeys'] as Map<String, dynamic>? ?? {};
    return [
      for (final d in Hotkey.defaults)
        switch (saved['${d.id}']) {
          [final int mods, final int key, final bool on] => d.change(mods: mods, key: key, enabled: on),
          _ => d,
        }
    ];
  }

  Future<void> setHotkey(Hotkey k) async {
    (_settings['hotkeys'] ??= <String, dynamic>{})['${k.id}'] = [k.mods, k.key, k.enabled];
    busyHotkeys = await Native.setHotkeys(hotkeys);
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
        if (await saveClipboard()) unawaited(playCopySound());
      } while (_again);
    } on Exception catch (e) {
      debugPrint('capture: $e');
    } finally {
      _capturing = false;
    }
  }

  /// Saves what is on the clipboard now. Returns false when there is nothing to save.
  Future<bool> saveClipboard() async {
    final f = await Native.readClipboard();
    if (f.isEmpty) return false;
    await store.add(applyFormatting(f, formatting));
    return true;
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

  Future<void> _received(Map<Object?, Object?> m) async {
    try {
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
    final saved = await saveClipboard();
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

  /// Writes the clip to a file and returns its path.
  Future<String> saveAsFile(Clip c, {String? folder}) async {
    final f = await store.formats(c.id);
    final (ending, data) = f['png'] != null
        ? ('png', f['png']!)
        : f['html'] != null
            ? ('html', f['html']!)
            : ('txt', utf8.encode(Store.textOf(f) ?? ''));
    final dir = Directory(folder ?? p.join((await getTemporaryDirectory()).path, 'copyleaf'));
    await dir.create(recursive: true);
    final wanted = (c.title.isEmpty ? c.preview : c.title).replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), ' ').trim();
    final short = wanted.length > 60 ? wanted.substring(0, 60) : wanted;
    var name = short.replaceAll(RegExp(r'[ .]+$'), '');
    if (name.isEmpty) name = 'Clip';
    var file = File(p.join(dir.path, '$name.$ending'));
    for (var i = 2; folder != null && await file.exists(); i++) {
      file = File(p.join(dir.path, '$name $i.$ending'));
    }
    await file.writeAsBytes(data);
    return file.path;
  }

  // The window on Windows

  Surface surface = Surface.main;

  /// The clip that the actions popup is about.
  Clip? actionClip;
  Uint8List? screenshot;

  /// A clip that the main window should open in the editor.
  final editRequests = StreamController<Clip>.broadcast();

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
        await takeScreenshot();
      case Hotkey.window:
        await captureWindow();
    }
  }

  Future<void> closePopup() async {
    if (surface == Surface.main) return;
    surface = Surface.main;
    screenshot = null;
    notifyListeners();
    await Native.closePopup();
  }

  Future<void> takeScreenshot({Duration delay = Duration.zero}) async {
    if (surface == Surface.capture) return;
    await Future<void>.delayed(delay);
    try {
      final shot = await Native.capture();
      if (shot == null) return;
      screenshot = shot['png'] as Uint8List;
      surface = Surface.capture;
      notifyListeners();
      await Native.showOverlay(shot);
    } on Exception {
      say("The screen can't be captured");
    }
  }

  /// Saves a picture of the window in front and puts it on the clipboard.
  Future<void> captureWindow() async {
    if (surface != Surface.main) return;
    try {
      final png = await Native.captureWindow();
      if (png == null) return;
      await store.add({'png': png});
      await Native.writeClipboard({'png': png});
      unawaited(playCopySound());
      say('Window copied');
    } on Exception {
      say("This window can't be captured");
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
    if (_looking || testNetwork) return;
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

  Iterable<LanDevice> get _hubs => lan.devices.where((d) => d.isHub && !d.off && !d.rejected);

  String? _runningFor = ''; // Not null, so that the first answer always reaches Android.
  void _lanChanged() {
    notifyListeners();
    if (!Native.isPhone) return;
    final on = _hubs.where((d) => d.connected).map((d) => d.name).join(', ');
    final text = _hubs.isEmpty
        ? null
        : on.isEmpty
            ? 'Looking for ${_hubs.map((d) => d.name).join(', ')}'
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
      if (await Native.writeClipboard(await _prepared(c, PasteAs.normal))) say('Copied from ${c.device}');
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

  void onResume() {
    if (Native.isPhone) lan.resume();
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
