import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' show RootIsolateToken;

import 'package:flutter/services.dart' show BackgroundIsolateBinaryMessenger;
import 'package:path/path.dart' as p;

import '../core/vault_crypto.dart' show newId;
import '../platform/windows_info.dart';
import 'budget.dart';
import 'copier.dart';
import 'disk.dart';
import 'fast.dart';
import 'folder_sync.dart';
import 'index.dart';
import 'names.dart';
import 'server.dart';
import 'wire.dart';

enum JobState { queued, running, paused, waiting, done, failed }

/// A copy or a move that goes on in the background.
class Job {
  Job({required this.id, required this.from, required this.to, required this.items, required this.folder, required this.move, required this.policy});
  Job.fromJson(Map<Object?, Object?> j)
      : id = j['id']! as String,
        from = j['from'] as String?,
        to = j['to'] as String?,
        folder = j['folder']! as String,
        items = [for (final i in (j['items']! as List).cast<Map<Object?, Object?>>()) (from: i['from']! as String, to: i['to']! as String)],
        move = j['move'] == true,
        policy = IfExists.values.byName(j['policy']! as String),
        state = JobState.values.byName(j['state']! as String),
        speed = j['speed'] as int? ?? 0,
        direct = j['direct'] == true,
        problem = j['problem'] as String? ?? '',
        at = j['at'] as int? ?? 0 {
    tally.take(j['tally']! as Map);
  }

  Map<String, Object?> toJson() => {
        'id': id, 'from': from, 'to': to, 'folder': folder, 'items': [for (final i in items) {'from': i.from, 'to': i.to}], 'move': move, //
        'policy': policy.name, 'state': state.name, 'tally': tally.toJson(), 'speed': speed, 'problem': problem, 'direct': direct, 'at': at,
      };

  final String id;

  /// The ids of the devices. Null is this one.
  final String? from, to;
  final List<Item> items;

  /// Where things go, for the person.
  final String folder;
  final bool move;
  final IfExists policy;
  JobState state = JobState.queued;
  final tally = Tally();

  /// Bytes in a second.
  int speed = 0;

  /// Files go straight from one other device to the other.
  bool direct = false;
  String problem = '';
  int at = DateTime.now().millisecondsSinceEpoch;
  Stop? _stop;
  bool get over => state == JobState.done || state == JobState.failed;
  String get title {
    final first = items.isEmpty ? folder : items.first.to.split(RegExp(r'[/\\]')).last;
    return items.length < 2 ? first : '$first and ${items.length - 1} more';
  }
}

/// Does all the work with files, away from the window so that it never waits. It talks with
/// the app only in messages, and starts when the first feature needs it.
class FileEngine {
  FileEngine(this._tell, this._host, {required this.dir, this.localOnly = false, int port = FileServer.defaultPort, Fast? fast, List<String> volumes = const []}) {
    disk = Disk(fast: fast, volumes: volumes, spaceOf: _space)
      ..onBins = _save
      ..onWritten = _written;
    _local = LocalPlace(disk);
    server = FileServer(disk, localOnly: localOnly, port: port, gate: null, runJob: _jobForOther, thumb: (path, size) async {
      final b = await _host('thumb', {'path': path, 'size': size});
      return b == null ? null : base64.decode(b as String);
    });
  }

  final void Function(Map<String, Object?> m) _tell;

  /// Asks the app for what only Android or the window can do.
  final Future<Object?> Function(String what, Map<String, Object?> a) _host;
  final String dir;
  final bool localOnly;
  late final Disk disk;
  late final LocalPlace _local;
  late final FileServer server;
  final _background = Gate();
  Budget _budget = const Budget();

  final _peers = <String, Peer>{};
  final _places = <String, RemotePlace>{};
  final jobs = <Job>[];
  final syncs = <SyncPair>[];
  final _syncStops = <String, Stop>{};
  final _calls = <int, Stop>{};
  bool _check = true, _indexOn = false, _syncOn = false, _closed = false;
  int _binDays = 30;
  FileIndex? _index;
  Timer? _minute;

  Future<({int free, int total})?> _space(String path) async {
    if (Platform.isWindows) return WindowsInfo.space(p.rootPrefix(path).isEmpty ? path : p.rootPrefix(path));
    final v = await _host('space', {'path': path});
    return v is List ? (free: v[0] as int, total: v[1] as int) : null;
  }

  File get _file => File(p.join(dir, 'files.json'));
  Future<void> _writing = Future.value();
  void _save() {
    final text = jsonEncode({'bins': disk.bins.toList(), 'jobs': [for (final j in jobs) if (j.state != JobState.done) j.toJson()], 'syncs': [for (final s in syncs) s.toJson()]});
    _writing = _writing.then((_) async {
      final tmp = File('${_file.path}.tmp');
      await tmp.writeAsString(text, flush: true);
      await tmp.rename(_file.path);
    }).catchError((Object _) {});
  }

  Future<void> start() async {
    await Directory(dir).create(recursive: true);
    try {
      final j = jsonDecode(await _file.readAsString()) as Map<String, dynamic>;
      disk.bins.addAll((j['bins'] as List).cast());
      for (final x in j['jobs'] as List) {
        final job = Job.fromJson(x as Map);
        if (job.state == JobState.running || job.state == JobState.queued) job.state = JobState.waiting;
        jobs.add(job);
      }
      for (final x in j['syncs'] as List) {
        syncs.add(SyncPair.fromJson(x as Map)..running = false);
      }
    } on Object {
      // First start, or a damaged file.
    }
    _minute = Timer.periodic(const Duration(minutes: 1), (_) => _tick());
    _sayJobs(now: true);
    _saySyncs();
    unawaited(disk.tidyBins(Duration(days: _binDays)).catchError((Object _) {}));
    Timer(const Duration(seconds: 20), _tick);
  }

  Future<void> close() async {
    _closed = true;
    _minute?.cancel();
    _jobsLater?.cancel();
    server.stop();
    for (final s in [..._calls.values, ..._syncStops.values, for (final j in jobs) ?j._stop, ?_indexing]) {
      s();
    }
    for (final x in _places.values) {
      x.close();
    }
    _background.open = true;
    await Future<void>.delayed(const Duration(milliseconds: 50));
    _index?.close();
    _index = null;
    await _writing;
  }

  Place place(String? device) => device == null
      ? _local
      : _places.putIfAbsent(device, () => RemotePlace(() async {
            final x = _peers[device];
            if (x == null || !x.here) throw FileProblem('${x?.name ?? 'This device'} is not connected, or has its file sharing turned off.', kind: 'away');
            return FileWire.dial(x.host!, x.port!, x.id, x.key, fast: disk.fast);
          }));

  /// A message from the app.
  Future<void> take(Map<Object?, Object?> m) async {
    switch (m['t']) {
      case 'call':
        await _call(m);
      case 'cancel':
        _calls[m['id']]?.call();
      case 'setup':
        await _setup(m);
      case 'peers':
        _setPeers([for (final x in m['all']! as List) Peer.fromJson(x as Map)]);
      case 'job':
        final j = jobs.where((j) => j.id == m['id']).firstOrNull;
        if (j != null) await _steer(j, m['do']! as String);
      case 'clearJobs':
        jobs.removeWhere((j) => j.over);
        _sayJobs(now: true);
        _save();
      case 'sync':
        await _steerSync(m);
    }
  }

  Future<void> _call(Map<Object?, Object?> m) async {
    final id = m['id']! as int, stop = _calls[id] = Stop();
    try {
      final op = m['op']! as String, device = m['device'] as String?, a = (m['args']! as Map).cast<String, Object?>();
      final Object? r = switch (op) {
        'addJob' => await _addJob(a),
        'addSync' => _addSync(a),
        'fetch' => await _fetch(device!, a, stop),
        'clearIndex' => _clearIndex(),
        'indexed' => _index == null ? null : {for (final s in server.shares) s.path: _index!.made(s.path)?.millisecondsSinceEpoch},
        _ => await place(device).call(op, a,
            stop: stop, gate: m['background'] == true ? _background : null, progress: (now) => _tell({'t': 'progress', 'id': id, 'now': now})),
      };
      _tell({'t': 'answer', 'id': id, 'ok': r});
    } on Object catch (e) {
      final f = FileProblem.from(e);
      _tell({'t': 'answer', 'id': id, 'err': f.message, 'kind': f.kind});
    } finally {
      _calls.remove(id);
    }
  }

  Future<void> _setup(Map<Object?, Object?> m) async {
    _budget = Budget.fromJson(m['budget']! as Map);
    _background
      ..rest = Duration(milliseconds: _budget.rest)
      ..open = _budget.why.isEmpty;
    disk
      ..cacheSize = _budget.cache
      ..volumes = (m['volumes']! as List).cast();
    _check = m['check'] == true;
    _syncOn = m['syncOn'] == true;
    _binDays = m['binDays']! as int;
    server
      ..private = m['private'] as String? ?? ''
      ..shares = [for (final s in m['shares']! as List) Share.fromJson(s as Map)];
    final serve = server.shares.any((s) => s.access.isNotEmpty), was = server.listening;
    if (serve) {
      await server.start();
    } else {
      server.stop();
    }
    if (server.listening != was) _tell({'t': 'port', 'port': server.listening});
    _indexOn = m['index'] == true && _budget.index;
    if (_indexOn) {
      try {
        _index ??= FileIndex(p.join(dir, 'names.db'));
        _index!.keepOnly({for (final s in server.shares) if (!s.whole) s.path});
      } on Object {
        _index = null; // Search works without it.
      }
    } else if (m['index'] != true) {
      _indexing?.call();
      await _clearIndex();
    }
    disk.lookup = _index == null ? null : (path, a) => _index?.search(path, a);
    _next();
  }

  Future<void> _clearIndex() async {
    _indexing?.call();
    _index?.close();
    _index = null;
    for (final e in ['', '-wal', '-shm']) {
      final f = File('${p.join(dir, 'names.db')}$e');
      if (await f.exists()) await f.delete().catchError((Object _) => f);
    }
    disk.lookup = null;
  }

  void _setPeers(List<Peer> all) {
    final old = {..._peers};
    _peers
      ..clear()
      ..addAll({for (final x in all) x.peer: x});
    server.peers = {for (final x in all) x.id: x};
    for (final x in all) {
      final before = old[x.peer];
      if (before?.host != x.host || before?.port != x.port || before?.id != x.id) _places.remove(x.peer)?.close();
      if (x.here && !(before?.here ?? false)) {
        // Back again: go on with what waited for it.
        for (final j in jobs) {
          if (j.state == JobState.waiting && (j.from == x.peer || j.to == x.peer)) j.state = JobState.queued;
        }
        Timer(const Duration(seconds: 2), () => _syncDue(only: x.peer));
      }
    }
    for (final gone in old.keys.where((k) => !_peers.containsKey(k))) {
      _places.remove(gone)?.close();
    }
    _next();
  }

  // What the phone's gallery should know about

  final _arrived = <String>{};
  Timer? _arrivedLater;
  void _written(String path) {
    if (!Platform.isAndroid) return;
    _arrived.add(path);
    _arrivedLater ??= Timer(const Duration(seconds: 1), () {
      _arrivedLater = null;
      unawaited(_host('scan', {'paths': _arrived.toList()}).catchError((Object _) => null));
      _arrived.clear();
    });
  }

  // Transfers

  Future<Object?> _addJob(Args a) async {
    final from = a['from'] as String?, to = a['to'] as String?, folder = a['folder']! as String;
    final paths = (a['paths']! as List).cast<Map<Object?, Object?>>(), policy = IfExists.values.byName(a['policy']! as String);
    final move = a['move'] == true, dest = place(to);
    String norm(String s) => from == null ? p.canonicalize(s) : s;
    for (final x in paths) {
      final source = x['path']! as String;
      if (from == to && x['dir'] == true && (norm(folder) == norm(source) || (from == null ? p.isWithin(source, folder) : folder.startsWith('$source/')))) {
        throw FileProblem("A folder can't be copied into itself.");
      }
    }
    if (to != null && folder.isEmpty) throw FileProblem('Open a shared folder first.');
    final plan = await dest.call('plan', {
      'path': folder,
      'names': [for (final x in paths) '${x['name']}${x['dir'] == true ? '/' : ''}'],
      'policy': policy.name,
    }) as Map;
    final names = (plan['names']! as List).cast<String?>();
    final job = Job(id: newId(), from: from, to: to, folder: a['label'] as String? ?? folder, move: move, policy: policy, items: [
      for (final (i, x) in paths.indexed)
        if (names[i] case final n?)
          if (from != to || dest.below(folder, n) != x['path']) (from: x['path']! as String, to: dest.below(folder, n)),
    ]);
    if (job.items.isEmpty) return {'skipped': paths.length};
    _windows[job.id] = plan['windows'] == true;
    jobs.add(job);
    _save();
    _next();
    return {'id': job.id};
  }

  final _windows = <String, bool>{};

  void _next() {
    if (_closed) return;
    final running = jobs.where((j) => j.state == JobState.running).length;
    for (final j in jobs.where((j) => j.state == JobState.queued).take(2 - running).toList()) {
      unawaited(_run(j));
    }
    _sayJobs(now: true);
  }

  Future<void> _run(Job j) async {
    j
      ..state = JobState.running
      ..problem = ''
      ..speed = 0;
    j.tally.problems.clear();
    final stop = j._stop = Stop();
    _hold();
    // The speed of the last few seconds.
    var last = j.tally.bytes;
    final meter = Timer.periodic(const Duration(seconds: 1), (_) {
      final now = j.tally.bytes, d = now > last ? now - last : 0;
      j.speed = j.speed == 0 ? d : (j.speed * 2 + d) ~/ 3;
      last = now;
      _sayJobs();
    });
    try {
      await _copy(j, stop);
      j.state = j.tally.problems.isEmpty ? JobState.done : JobState.failed;
      if (j.state == JobState.failed) j.problem = j.tally.problems.length == 1 ? j.tally.problems.single : "${j.tally.problems.length} files couldn't be copied.";
      _tell({'t': 'jobDone', 'job': j.toJson()});
    } on Object catch (e) {
      final f = FileProblem.from(e);
      if (stop.stopped) {
        if (j.state == JobState.running) j.state = JobState.paused;
      } else if (f.kind == 'away') {
        j
          ..state = JobState.waiting
          ..problem = f.message;
      } else {
        j
          ..state = JobState.failed
          ..problem = f.message;
        _tell({'t': 'jobDone', 'job': j.toJson()});
      }
    } finally {
      meter.cancel();
      j
        ..speed = 0
        .._stop = null;
      _save();
      _hold();
      _next();
    }
  }

  Future<void> _copy(Job j, Stop stop) async {
    final from = place(j.from), to = place(j.to);
    if (j.move && j.from == j.to) {
      // On one drive this takes no time.
      for (final i in j.items.toList()) {
        try {
          await from.call('move', {'path': i.from, 'to': i.to}, stop: stop);
          j.items.remove(i);
          j.tally
            ..files += 1
            ..allFiles = j.tally.files + j.items.length;
        } on FileProblem catch (e) {
          if (!const {'cross', 'exists'}.contains(e.kind)) rethrow;
        }
      }
      if (j.items.isEmpty) return;
    }
    final check = _check || j.move; // Nothing is deleted before its copy is proven.
    final List<String> whole;
    if (j.from != null && j.to != null) {
      whole = await _between(j, from, to, check, stop);
    } else {
      whole = await Copier(
          from: from, to: to, policy: j.policy, check: check, stop: stop, tally: j.tally, onProgress: _sayJobs, //
          lanes: j.from == j.to ? 1 : _budget.lanes, windows: _windows[j.id] ?? true).run(j.items);
    }
    if (!j.move) return;
    for (final x in whole) {
      await from.call('delete', {'path': x, 'forever': true}, stop: stop);
    }
  }

  /// Both ends are other devices. The one that gets the files fetches them itself.
  Future<List<String>> _between(Job j, Place from, Place to, bool check, Stop stop) async {
    final a = _peers[j.from], same = j.from == j.to;
    if (a == null || !a.here) throw FileProblem('${a?.name ?? 'A device'} is not connected.', kind: 'away');
    final args = <String, Object?>{
      'items': [for (final i in j.items) {'from': i.from, 'to': i.to}], 'policy': j.policy.name, 'check': check, 'lanes': _budget.lanes, 'move': j.move, //
    };
    if (!same) {
      final t = await from.call('ticket', {'paths': [for (final i in j.items) i.from]}, stop: stop) as Map;
      args['ticket'] = {...t, 'host': a.host, 'port': a.port};
    }
    j.direct = true;
    try {
      final r = await to.call('job', args, stop: stop, progress: (now) {
        j.tally.take(now);
        _sayJobs();
      }) as Map;
      j.tally.take(r['tally']! as Map);
      return (r['whole']! as List).cast();
    } on FileProblem catch (e) {
      stop.check();
      // They may be on parts of the network that don't see each other.
      if (same || e.kind != 'apart') rethrow;
    }
    j.direct = false;
    return Copier(from: from, to: to, policy: j.policy, check: check, lanes: _budget.lanes, stop: stop, tally: j.tally, onProgress: _sayJobs, windows: _windows[j.id] ?? true)
        .run(j.items);
  }

  int _forOthers = 0;

  /// Another device asked this one to fetch files, or to copy its own. The server has checked
  /// that it may write to every target.
  Future<Object?> _jobForOther(Args m, Progress progress, Stop stop) async {
    final tally = Tally(), t = m['ticket'] as Map?;
    RemotePlace? far;
    if (t != null) {
      final host = t['host'] as String, port = t['port'] as int, id = t['id'] as String, key = base64.decode(t['key'] as String);
      try {
        (await FileWire.dial(host, port, id, key, fast: disk.fast)).close();
      } on Object {
        throw FileProblem("The two devices can't reach each other.", kind: 'apart');
      }
      far = RemotePlace(() => FileWire.dial(host, port, id, key, fast: disk.fast));
    }
    _forOthers++;
    _hold();
    var last = DateTime.now();
    try {
      final whole = await Copier(
          from: far ?? _local, to: _local, policy: IfExists.values.byName(m['policy']! as String), check: m['check'] != false, //
          lanes: (m['lanes'] as int? ?? 1).clamp(1, _budget.lanes), stop: stop, tally: tally, windows: Platform.isWindows,
          onProgress: () {
            final now = DateTime.now();
            if (now.difference(last).inMilliseconds < 300) return;
            last = now;
            progress(tally.toJson());
          }).run([for (final i in (m['items']! as List).cast<Map<String, Object?>>()) (from: (i['real'] ?? i['from']) as String, to: i['to']! as String)]);
      // For files of this device, the other one knows only the paths it sent.
      final names = {for (final i in (m['items']! as List).cast<Map<String, Object?>>()) i['real'] ?? i['from']: i['from']};
      return {'whole': [for (final w in whole) names[w]], 'tally': tally.toJson()};
    } finally {
      _forOthers--;
      _hold();
      far?.close();
    }
  }

  bool _holding = false;
  void _hold() {
    final on = _forOthers > 0 || jobs.any((j) => j.state == JobState.running) || syncs.any((s) => s.running);
    if (on == _holding) return;
    _holding = on;
    unawaited(_host('hold', {'on': on}).catchError((Object _) => null));
  }

  Future<void> _steer(Job j, String what) async {
    switch (what) {
      case 'pause' when !j.over:
        j.state = JobState.paused;
        j._stop?.call();
      case 'resume' when j.state != JobState.running && j.state != JobState.done:
        j.state = JobState.queued;
      case 'cancel':
        final to = place(j.to);
        jobs.remove(j);
        j.state = JobState.paused;
        j._stop?.call();
        // Only what is half done goes away.
        Timer(const Duration(milliseconds: 600), () {
          for (final i in j.items) {
            unawaited(to.call('unpart', {'path': i.to}).catchError((Object _) => null));
          }
        });
    }
    _save();
    _next();
  }

  Timer? _jobsLater;
  void _sayJobs({bool now = false}) {
    void say() {
      _jobsLater?.cancel();
      _jobsLater = null;
      if (!_closed) _tell({'t': 'jobs', 'all': [for (final j in jobs) j.toJson()]});
    }

    now ? say() : _jobsLater ??= Timer(const Duration(milliseconds: 250), say);
  }

  /// Gets one file of another device to look at it here.
  Future<Object?> _fetch(String device, Args a, Stop stop) async {
    final to = a['to']! as String, tally = Tally();
    await Copier(from: place(device), to: _local, policy: IfExists.replace, check: false, lanes: 1, stop: stop, tally: tally).run([(from: a['path']! as String, to: to)]);
    if (tally.problems.isNotEmpty) throw FileProblem(tally.problems.first);
    return to;
  }

  // Background work

  Stop? _indexing;

  void _tick() {
    if (_closed) return;
    for (final j in jobs) {
      // Connections can come back without the device being away in between.
      if (j.state == JobState.waiting && (j.from == null || (_peers[j.from]?.here ?? false)) && (j.to == null || (_peers[j.to]?.here ?? false))) j.state = JobState.queued;
    }
    _next();
    _syncDue();
    unawaited(_indexDue());
  }

  Future<void> _indexDue() async {
    final index = _index;
    if (!_indexOn || index == null || _indexing != null || !_background.open) return;
    for (final s in server.shares.where((s) => !s.whole).toList()) {
      final made = index.made(s.path);
      if (made != null && DateTime.now().difference(made).inHours < _budget.indexHours) continue;
      final stop = _indexing = Stop();
      try {
        await index.build(s.path, disk, gate: _background, stop: stop);
      } on Object {
        // The next round tries again.
      } finally {
        _indexing = null;
      }
      if (_closed || _index != index) return;
    }
  }

  Object? _addSync(Args a) {
    final s = SyncPair.fromJson({...a, 'id': newId(), 'on': true});
    syncs.add(s);
    _save();
    _saySyncs();
    unawaited(_sync(s));
    return null;
  }

  Future<void> _steerSync(Map<Object?, Object?> m) async {
    final s = syncs.where((s) => s.id == m['id']).firstOrNull;
    if (s == null) return;
    switch (m['do']) {
      case 'now':
        unawaited(_sync(s));
      case 'sure':
        unawaited(_sync(s, sure: true));
      case 'on':
        s.on = true;
        unawaited(_sync(s));
      case 'off':
        s.on = false;
        _syncStops[s.id]?.call();
      case 'remove':
        syncs.remove(s);
        _syncStops[s.id]?.call();
        final f = File(p.join(dir, 'sync-${s.id}.json'));
        if (await f.exists()) await f.delete();
    }
    _save();
    _saySyncs();
  }

  void _syncDue({String? only}) {
    if (!_syncOn || !_background.open || _closed) return;
    for (final s in syncs) {
      if (!s.on || s.asks > 0 || (only != null && s.device != only) || !(_peers[s.device]?.here ?? false)) continue;
      final age = DateTime.now().millisecondsSinceEpoch - s.last;
      if (only != null ? age > 60000 : _budget.syncMinutes > 0 && age > _budget.syncMinutes * 60000) unawaited(_sync(s));
    }
  }

  Future<void> _sync(SyncPair s, {bool sure = false}) async {
    if (s.running) return;
    final stop = _syncStops[s.id] = Stop();
    s
      ..running = true
      ..note = 'Syncing';
    _hold();
    _saySyncs();
    try {
      s.note = await FolderSync(s, _local, place(s.device), File(p.join(dir, 'sync-${s.id}.json')),
              otherName: _peers[s.device]?.name ?? '', gate: _background, stop: stop, lanes: _budget.lanes)
          .run(sure: sure);
      s.last = DateTime.now().millisecondsSinceEpoch;
    } on Object catch (e) {
      s.note = stop.stopped ? 'Stopped' : '${FileProblem.from(e)}';
    } finally {
      s.running = false;
      _hold();
      _save();
      _saySyncs();
    }
  }

  void _saySyncs() {
    if (!_closed) _tell({'t': 'syncs', 'all': [for (final s in syncs) s.toJson()]});
  }
}

/// The engine in an isolate of its own, seen from the app.
class EngineLink {
  EngineLink._(this._isolate, this._port, this._in);
  final Isolate _isolate;
  final SendPort _port;
  final ReceivePort _in;

  static Future<EngineLink> start({
    required Map<String, Object?> init,
    required void Function(Map<Object?, Object?> m) onMessage,
    required Future<Object?> Function(String what, Map<Object?, Object?> a) host,
  }) async {
    final from = ReceivePort(), ready = Completer<SendPort>();
    final isolate = await Isolate.spawn(_main, (from.sendPort, init, RootIsolateToken.instance), debugName: 'files', errorsAreFatal: false);
    from.listen((m) {
      if (m is SendPort) return ready.complete(m);
      final x = m as Map<Object?, Object?>;
      if (x['t'] == 'host') {
        unawaited(host(x['what']! as String, x['args']! as Map).catchError((Object _) => null).then((r) async => (await ready.future).send({'t': 'hosted', 'id': x['id'], 'r': r})));
      } else {
        onMessage(x);
      }
    });
    return EngineLink._(isolate, await ready.future, from);
  }

  void send(Map<String, Object?> m) => _port.send(m);

  Future<void> close() async {
    _port.send({'t': 'close'});
    await Future<void>.delayed(const Duration(milliseconds: 400));
    _isolate.kill();
    _in.close();
  }

  static Future<void> _main((SendPort, Map<String, Object?>, RootIsolateToken?) a) async {
    final (out, init, token) = a;
    if (token != null) BackgroundIsolateBinaryMessenger.ensureInitialized(token);
    final inbox = ReceivePort(), asked = <int, Completer<Object?>>{};
    var n = 0;
    final engine = FileEngine(out.send, (what, args) {
      final c = asked[++n] = Completer<Object?>();
      out.send({'t': 'host', 'id': n, 'what': what, 'args': args});
      return c.future;
    }, dir: init['dir']! as String, localOnly: init['localOnly'] == true, port: init['port'] as int? ?? FileServer.defaultPort);
    await engine.start();
    inbox.listen((m) {
      final x = m as Map<Object?, Object?>;
      if (x['t'] == 'hosted') {
        asked.remove(x['id'])?.complete(x['r']);
      } else if (x['t'] == 'close') {
        unawaited(engine.close());
      } else {
        unawaited(engine.take(x));
      }
    });
    out.send(inbox.sendPort);
  }
}
