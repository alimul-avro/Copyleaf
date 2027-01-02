import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show PaintingBinding;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../app_model.dart';
import '../core/features.dart';
import '../core/vault_crypto.dart' show newId;
import '../platform/native.dart';
import '../platform/windows_info.dart';
import '../sync/lan_sync.dart';
import 'budget.dart';
import 'disk.dart' show Args, Disk, IfExists;
import 'engine.dart';
import 'folder_sync.dart';
import 'names.dart';
import 'server.dart';
import 'wire.dart' show Peer;

/// A folder on a device. Null is this device, and an empty path is the list of its drives or
/// shared folders.
typedef Spot = ({String? device, String path});

/// A drive, a usual folder, or a folder that another device shares.
class Root {
  const Root(this.name, this.path, {this.free, this.total, this.write = true, this.usual = false});
  final String name, path;
  final int? free, total;

  /// Whether things can be changed in it.
  final bool write;

  /// Such as Downloads, which is inside a drive.
  final bool usual;
}

/// Files that wait to be pasted in another folder.
class Held {
  const Held(this.from, this.paths, {required this.move});
  final Spot from;
  final List<({String path, String name, bool dir})> paths;
  final bool move;
}

class _Call {
  _Call(this.progress);
  final answer = Completer<Object?>();
  final void Function(Map<Object?, Object?> now)? progress;
}

/// The files of all devices, for the screens. It starts the engine when something needs it, and
/// ends it when nothing does.
class FilesHub extends ChangeNotifier {
  FilesHub(this.m);
  final AppModel m;

  EngineLink? _engine;
  Future<EngineLink>? _starting;
  Future<void> _ending = Future.value();
  Timer? _idle, _watch;
  final _calls = <int, _Call>{};
  int _n = 0, _users = 0;
  bool _closed = false;
  String _setup = '', _peers = '';
  List<String> _volumes = [];

  /// These change often, so they have listeners of their own.
  final jobs = ValueNotifier<List<Job>>([]);
  final syncs = ValueNotifier<List<SyncPair>>([]);

  /// The last transfer that ended, for lists that show its target.
  final ended = ValueNotifier<Job?>(null);
  final held = ValueNotifier<Held?>(null);

  bool get running => _engine != null;

  // Settings

  final _governor = Governor();
  Budget budget = const Budget();

  Preset get preset => Preset.values.asNameMap()[m.setting('preset')] ?? Preset.auto;
  set preset(Preset v) {
    if (v == Preset.custom && m.setting('budget') == null) m.set('budget', budget.because('').toJson());
    m.set('preset', v.name);
    changed();
  }

  Budget get custom => m.setting('budget') is Map ? Budget.fromJson(m.setting('budget')! as Map) : const Budget();
  void change(Map<String, Object?> parts) {
    m.set('budget', {...custom.toJson(), ...parts});
    changed();
  }

  /// Whether copies are read back and compared.
  bool get check => m.setting('checkCopies') != false;
  set check(bool v) {
    m.set('checkCopies', v);
    changed();
  }

  int get binDays => m.setting('binDays') as int? ?? 30;
  set binDays(int v) {
    m.set('binDays', v);
    changed();
  }

  late final List<Share> shares = [
    for (final s in m.setting('shares') as List? ?? const <Object?>[]) Share.fromJson(s as Map),
  ];

  void saveShares() {
    m.set('shares', [for (final s in shares) s.toJson()]);
    changed();
  }

  /// Whether the devices of this person see every drive, or only the picked [shares].
  bool get shareAll => m.setting('shareAll') == true;

  /// Opens this device to the others.
  Future<void> shareThis({required bool all}) async {
    m.set('shareAll', all);
    if (all) await _findDrives();
    await m.turn(Feature.sharing, true);
  }

  /// What a device may do on all drives: null is nothing, false is to look and copy.
  bool? access(String device) => switch ((m.setting('shareAccess') as Map?)?[device]) { 0 => null, 2 => true, _ => false };
  void setAccess(String device, bool? change) {
    m.set('shareAccess', {...?(m.setting('shareAccess') as Map?)?.cast<String, Object?>(), device: switch (change) { null => 0, false => 1, true => 2 }});
    changed();
  }

  List<({String path, String name})> _open = [];
  List<({String path, String name})> get openDrives => _open;

  Future<List<({String path, String name})>> drives() async => sampleDrives != null
      ? [for (final r in sampleDrives!) if (!r.usual) (path: r.path, name: r.name)]
      : Native.isPhone
      ? [for (final v in await Native.volumes()) (path: v.path, name: v.name.isEmpty ? 'Phone storage' : v.name)]
      : Platform.isWindows
          ? [for (final d in WindowsInfo.drives()) (path: d.path, name: d.name.isEmpty ? 'Drive ${_letter(d.path)}' : '${d.name} (${_letter(d.path)})')]
          : [(path: '/', name: 'Files')];

  Future<void> _findDrives() async {
    try {
      _open = await drives();
    } on Exception catch (e) {
      debugPrint('drives: $e');
    }
  }

  /// What others can open now.
  List<Share> get _served {
    if (!m.on(Feature.sharing)) return const [];
    if (!shareAll) return shares;
    final who = {
      for (final d in devices)
        d.peerId ?? d.id: ?access(d.peerId ?? d.id),
    };
    // The id stays the same, so that a copy that was interrupted can go on.
    return [for (final d in _open) Share(id: 'drive-${d.path.toLowerCase().replaceAll(RegExp('[^a-z0-9]+'), '-')}', name: d.name, path: d.path, whole: true, access: who)];
  }

  /// The devices that are connected now may look at it. The person can change that.
  Share? addShare(String path, String name) {
    final old = shares.where((s) => p.equals(s.path, path)).firstOrNull;
    if (old != null) return old;
    final s = Share(id: newId(), name: name, path: path, access: {for (final d in devices) d.peerId ?? d.id: false}, whole: p.equals(p.rootPrefix(path), path) || _open.any((d) => p.equals(d.path, path)));
    shares.add(s);
    saveShares();
    return s;
  }

  /// [change] is null for no access.
  void allow(Share s, String device, bool? change) {
    change == null ? s.access.remove(device) : s.access[device] = change;
    saveShares();
  }

  // The engine

  bool get _sharing => m.on(Feature.sharing) && (shareAll ? devices.any((d) => access(d.peerId ?? d.id) != null) : shares.any((s) => s.access.isNotEmpty));
  bool get _wanted =>
      m.on(Feature.files) &&
      (_users > 0 ||
          _calls.isNotEmpty ||
          _sharing ||
          (m.on(Feature.folderSync) && m.setting('hasSyncs') == true) ||
          m.setting('hasJobs') == true);

  /// Called once after the start, and after every change of settings and connections.
  void changed() {
    if (_closed) return;
    if (!m.on(Feature.files)) {
      unawaited(_end());
    } else if (_engine != null) {
      _tell();
    } else if (_wanted) {
      unawaited(_ensure().then((_) {}, onError: (Object e) => debugPrint('files: $e')));
    }
    _rest();
    notifyListeners();
  }

  /// A screen that shows files is open, until [leave].
  void enter() {
    _users++;
    changed();
  }

  void leave() {
    _users--;
    _rest();
  }

  /// Ends the engine a while after it was needed last.
  void _rest() {
    _idle?.cancel();
    if (_engine == null || _wanted) return;
    _idle = Timer(const Duration(seconds: 45), () => _wanted ? null : unawaited(_end()));
  }

  Future<EngineLink> _ensure() {
    if (!m.on(Feature.files)) return Future.error(FileProblem('The file manager is turned off in Settings.'));
    return _starting ??= () async {
      try {
        await _ending;
        await _look();
        final e = await EngineLink.start(
            init: {'dir': p.join(m.folder.path, 'files'), 'localOnly': m.testNetwork, if (m.testNetwork) 'port': 0}, onMessage: _take, host: _host);
        if (shareAll) await _findDrives();
        if (Native.isPhone) _volumes = [for (final v in await Native.volumes()) v.path];
        _engine = e;
        _setup = _peers = '';
        _tell();
        _watch = Timer.periodic(const Duration(seconds: 30), (_) async {
          await _look();
          // A USB drive may have come or gone.
          if (shareAll && m.on(Feature.sharing)) await _findDrives();
          _tell();
        });
        return e;
      } catch (_) {
        _starting = null;
        rethrow;
      }
    }();
  }

  Future<void> _end() async {
    final e = _engine;
    if (e == null) return;
    _idle?.cancel();
    _watch?.cancel();
    _engine = _starting = null;
    m.lan.filesPort = null;
    for (final c in _calls.values) {
      c.answer.completeError(FileProblem('Stopped.', kind: 'stopped'));
    }
    _calls.clear();
    jobs.value = [];
    syncs.value = [];
    await (_ending = e.close());
  }

  Future<void> close() async {
    _closed = true;
    await _end();
  }

  /// Asks for the state of the device, only when the choice depends on it.
  Future<void> _look() async {
    _governor
      ..preset = preset
      ..custom = custom
      ..phone = Native.isPhone;
    if (preset == Preset.auto || preset == Preset.saver) {
      try {
        final j = Platform.isWindows ? WindowsInfo.condition() : await Native.condition();
        if (j != null) _governor.now = Condition.fromJson(j);
      } on Exception catch (e) {
        debugPrint('condition: $e');
      }
    }
  }

  void _decide() {
    _governor
      ..preset = preset
      ..custom = custom;
    final was = budget;
    budget = _governor.decide();
    PaintingBinding.instance.imageCache.maximumSizeBytes = _governor.pictureBytes;
    if (was.why != budget.why && !_closed) notifyListeners();
  }

  /// Tells the engine what changed since the last time.
  void _tell() {
    _decide();
    final e = _engine;
    if (e == null) return;
    final setup = {
      't': 'setup', 'budget': budget.toJson(), 'volumes': _volumes, 'check': check, 'syncOn': m.on(Feature.folderSync), 'binDays': binDays, //
      'index': m.on(Feature.quickSearch), 'shares': [for (final s in _served) s.toJson()], 'private': m.folder.path,
    };
    if (jsonEncode(setup) case final now when now != _setup) {
      _setup = now;
      e.send(setup);
    }
    final all = [
      if (m.on(Feature.connect))
        for (final d in m.lan.pairs)
          Peer(id: d.id, peer: d.peerId ?? d.id, name: d.label, key: LanSync.filesKey(d), phone: d.isPhone, host: d.connected ? d.host : null, port: d.filesPort)
              .toJson(),
    ];
    if (jsonEncode(all) case final now when now != _peers) {
      _peers = now;
      e.send({'t': 'peers', 'all': all});
    }
  }

  void _take(Map<Object?, Object?> x) {
    if (_closed) return;
    switch (x['t']) {
      case 'answer':
        final c = _calls.remove(x['id']);
        if (c == null) return;
        x.containsKey('err') ? c.answer.completeError(FileProblem(x['err']! as String, kind: x['kind']! as String)) : c.answer.complete(x['ok']);
        _rest();
      case 'progress':
        _calls[x['id']]?.progress?.call(x['now']! as Map);
      case 'jobs':
        jobs.value = [for (final j in x['all']! as List) Job.fromJson(j as Map)];
        _remember('hasJobs', jobs.value.any((j) => const {JobState.queued, JobState.running, JobState.waiting}.contains(j.state)));
      case 'jobDone':
        final j = Job.fromJson(x['job']! as Map);
        ended.value = j;
        m.transferEnded(j);
      case 'syncs':
        syncs.value = [for (final s in x['all']! as List) SyncPair.fromJson(s as Map)];
        _remember('hasSyncs', syncs.value.any((s) => s.on));
      case 'port':
        m.lan.filesPort = x['port'] as int?;
    }
  }

  void _remember(String what, bool v) {
    if ((m.setting(what) == true) != v) m.set(what, v);
    _rest();
  }

  Future<Object?> _host(String what, Map<Object?, Object?> a) async {
    switch (what) {
      case 'space':
        return Native.space(a['path']! as String);
      case 'thumb':
        if (!m.on(Feature.previews)) return null;
        final b = await makeThumb(a['path']! as String, (a['size']! as int).clamp(32, 2000));
        return b == null ? null : base64.encode(b);
      case 'scan':
        await Native.scan((a['paths']! as List).cast());
      case 'hold':
        await Native.hold(a['on'] == true);
    }
    return null;
  }

  // Questions

  /// Asks this or another device. [stop] ends the work there too.
  Future<Object?> call(String? device, String op, Args args, {void Function(Map<Object?, Object?> now)? progress, Stop? stop, bool background = false}) async {
    final e = await _ensure(), id = ++_n, c = _Call(progress);
    stop?.check();
    _calls[id] = c;
    void end() => _engine?.send({'t': 'cancel', 'id': id});
    stop?.add(end);
    try {
      e.send({'t': 'call', 'id': id, 'device': device, 'op': op, 'args': args, 'background': background});
      return await c.answer.future;
    } finally {
      stop?.remove(end);
    }
  }

  Future<List<FileEntry>> list(Spot s) async => [for (final j in await call(s.device, 'list', {'path': s.path}) as List) FileEntry.fromJson(j as Map)];

  void steer(Job j, String what) => _engine?.send({'t': 'job', 'id': j.id, 'do': what});
  void clearJobs() => _engine?.send({'t': 'clearJobs'});
  void steerSync(SyncPair s, String what) => _engine?.send({'t': 'sync', 'id': s.id, 'do': what});

  /// Starts to copy or move [what] into [to]. Returns false when everything was skipped.
  Future<bool> send(Held what, Spot to, IfExists policy) async {
    final r = await call(null, 'addJob', {
      'from': what.from.device, 'to': to.device, 'folder': to.path, 'label': nameOf(to), 'policy': policy.name, 'move': what.move, //
      'paths': [for (final x in what.paths) {'path': x.path, 'name': x.name, 'dir': x.dir}],
    }) as Map;
    return r['id'] != null;
  }

  // Devices and places

  List<LanDevice> get devices => m.on(Feature.connect) ? m.lan.devices : const [];
  LanDevice? device(String? id) => id == null ? null : devices.where((d) => (d.peerId ?? d.id) == id).firstOrNull;
  String deviceName(String? id) => id == null ? (Native.isPhone ? 'This phone' : 'This PC') : device(id)?.label ?? 'Device';

  /// The drives on the pictures for the README, in place of those of the computer that makes them.
  static List<Root>? sampleDrives;

  final _shared = <String, Root>{};
  List<({String path, String name})> _drives = [];

  Future<List<Root>> roots(String? device) async {
    if (device != null) {
      final out = [
        for (final s in (await call(device, 'shares', {}) as List).cast<Map<Object?, Object?>>())
          Root(s['name']! as String, '/${s['id']}', write: s['write'] == true, free: (s['space'] as Map?)?['free'] as int?, total: (s['space'] as Map?)?['total'] as int?),
      ];
      for (final r in out) {
        _shared['$device${r.path}'] = r;
      }
      return out;
    }
    final phone = Native.isPhone;
    _drives = phone
        ? [for (final v in await Native.volumes()) (path: v.path, name: v.name.isEmpty ? 'Phone storage' : v.name)]
        : Platform.isWindows
            ? WindowsInfo.drives()
            : [(path: '/', name: 'Files')];
    if (sampleDrives case final r?) return r;
    final usual = <Root>[];
    if (phone) {
      for (final (name, folder) in const [
        ('Downloads', 'Download'), ('Camera', 'DCIM'), ('Pictures', 'Pictures'), ('Videos', 'Movies'), ('Documents', 'Documents'), ('Music', 'Music'), //
      ]) {
        final path = _drives.isEmpty ? '' : p.join(_drives.first.path, folder);
        if (path.isNotEmpty && await Directory(path).exists()) usual.add(Root(name, path, usual: true));
      }
    } else {
      const names = {'desktop': 'Desktop', 'downloads': 'Downloads', 'documents': 'Documents', 'pictures': 'Pictures', 'videos': 'Videos', 'music': 'Music'};
      for (final MapEntry(:key, :value) in names.entries) {
        final path = m.ownFolders[key];
        if (path != null && path.isNotEmpty) usual.add(Root(value, path, usual: true));
      }
    }
    final out = [...usual];
    for (final d in _drives) {
      final v = await call(null, 'space', {'path': d.path}).timeout(const Duration(seconds: 3)).catchError((Object _) => null) as Map?;
      out.add(Root(phone || d.name.isEmpty ? (d.name.isEmpty ? 'Drive ${_letter(d.path)}' : d.name) : '${d.name} (${_letter(d.path)})', d.path,
          free: v?['free'] as int?, total: v?['total'] as int?));
    }
    return out;
  }

  static String _letter(String path) => path.replaceAll(r'\', '');

  Spot below(Spot s, String rel) => (device: s.device, path: s.device == null ? Disk.below(s.path, rel) : rel.isEmpty ? s.path : '${s.path}/$rel');

  String _top(Spot s) {
    if (s.device != null) return '/${s.path.split('/').elementAtOrNull(1) ?? ''}';
    for (final d in _drives) {
      if (p.equals(d.path, s.path) || p.isWithin(d.path, s.path)) return d.path;
    }
    return p.rootPrefix(s.path);
  }

  Spot? parentOf(Spot s) {
    if (s.path.isEmpty) return null;
    final top = _top(s);
    if (s.device != null) return (device: s.device, path: s.path == top ? '' : s.path.substring(0, s.path.lastIndexOf('/')));
    return (device: null, path: p.equals(s.path, top) ? '' : p.dirname(s.path));
  }

  String nameOf(Spot s) {
    if (s.path.isEmpty) return deviceName(s.device);
    final top = _top(s);
    if (s.device != null) return s.path == top ? _shared['${s.device}$top']?.name ?? 'Shared folder' : s.path.split('/').last;
    if (!p.equals(s.path, top)) return p.basename(s.path);
    final d = _drives.where((d) => p.equals(d.path, top)).firstOrNull;
    return d == null || d.name.isEmpty ? _letter(top) : Native.isPhone ? d.name : '${d.name} (${_letter(d.path)})';
  }

  /// From the device down to [s].
  List<Spot> crumbs(Spot s) {
    final out = [s];
    for (var up = parentOf(s); up != null; up = parentOf(up)) {
      out.insert(0, up);
    }
    return out;
  }

  /// A path as the person knows it.
  String wayTo(Spot s) => s.device == null && s.path.isNotEmpty && !Native.isPhone ? s.path : crumbs(s).map(nameOf).join(' › ');

  bool canChange(Spot s) => s.path.isNotEmpty && (s.device == null || (_shared['${s.device}${_top(s)}']?.write ?? false));

  // Looking at files

  static const _thumbsKept = 300;
  final _thumbs = <String, Uint8List?>{};
  final _thumbLine = <Completer<void>>[];
  int _thumbing = 0;

  /// A small picture of a file on another device, or of a video here.
  Future<Uint8List?> thumb(Spot s, FileEntry e, int size) async {
    final key = '${s.device}|${s.path}|${e.modified}|$size';
    if (_thumbs.containsKey(key)) return _thumbs[key];
    if (_thumbing >= 3) {
      // The newest one first: that is what the person looks at now.
      final turn = Completer<void>();
      _thumbLine.add(turn);
      if (_thumbLine.length > 60) _thumbLine.removeAt(0).completeError(Stopped());
      await turn.future;
    }
    _thumbing++;
    try {
      final Uint8List? b;
      if (s.device == null) {
        b = await makeThumb(s.path, size);
      } else {
        final r = await call(s.device, 'thumb', {'path': s.path, 'size': size}) as String?;
        b = r == null ? null : base64.decode(r);
      }
      if (_thumbs.length >= _thumbsKept) _thumbs.remove(_thumbs.keys.first);
      return _thumbs[key] = b;
    } finally {
      _thumbing--;
      if (_thumbLine.isNotEmpty) _thumbLine.removeLast().complete();
    }
  }

  static Future<Uint8List?> makeThumb(String path, int size) async {
    try {
      switch (FileKind.of(path)) {
        case FileKind.video:
          return await Native.videoThumb(path, size);
        case FileKind.picture:
          final d = await ui.ImageDescriptor.encoded(await ui.ImmutableBuffer.fromFilePath(path));
          final wide = d.width >= d.height, small = d.width <= size && d.height <= size;
          final codec = await d.instantiateCodec(targetWidth: small || !wide ? null : size, targetHeight: small || wide ? null : size);
          final image = (await codec.getNextFrame()).image;
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          image.dispose();
          codec.dispose();
          d.dispose();
          return data?.buffer.asUint8List();
        default:
          return null;
      }
    } on Object {
      return null; // Damaged, or a kind that this device can't show.
    }
  }

  void forgetThumbs() => _thumbs.clear();

  /// Where files of other devices are kept while they are looked at.
  static Future<Directory> openFolder() async => Directory(p.join((await getTemporaryDirectory()).path, 'copyleaf-open'));

  /// The path of a file on this device. Gets it first when it is on another one.
  Future<String> here(Spot s, FileEntry e, {Stop? stop}) async {
    if (s.device == null) return s.path;
    final folder = p.join((await openFolder()).path, '${Object.hash(s.device, s.path, e.modified, e.size)}'.replaceAll('-', 'm'));
    final to = p.join(folder, cleanName(e.name.split('/').last));
    final f = File(to);
    if (await f.exists() && await f.length() == e.size) return to;
    return await call(s.device, 'fetch', {'path': s.path, 'to': to}, stop: stop) as String;
  }
}
