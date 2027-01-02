import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../core/vault_crypto.dart' show newId, randomBytes;
import '../sync/lan_sync.dart' show LanSync;
import 'disk.dart';
import 'names.dart';
import 'wire.dart';

/// A folder that the person opened for some of their devices.
class Share {
  Share({required this.id, required this.name, required this.path, this.whole = false, Map<String, bool>? access}) : access = access ?? {};
  Share.fromJson(Map<Object?, Object?> j)
      : id = j['id']! as String,
        name = j['name']! as String,
        path = j['path']! as String,
        whole = j['whole'] == true,
        access = (j['access']! as Map).cast<String, bool>();
  Map<String, Object?> toJson() => {'id': id, 'name': name, 'path': path, 'access': access, if (whole) 'whole': true};
  final String id;
  String name;
  final String path;

  /// A drive. The list of names for searches leaves it out, because it would never be finished.
  final bool whole;

  /// By the id of a device: false to look, true to also change things. Others see nothing.
  final Map<String, bool> access;
}

/// Lets one device read a few files of another one that it isn't connected to. A third device
/// that is allowed to read them makes it, so that files go directly between the two.
class _Ticket {
  _Ticket(this.key, this.owner, this.paths);
  final Uint8List key;
  final String owner;
  final List<String> paths;
  final ends = DateTime.now().add(const Duration(hours: 12));
}

/// Answers the devices that this person connected, and only about the folders that are shared
/// with each of them.
class FileServer {
  FileServer(this.disk, {this.localOnly = false, this.port = defaultPort, this.runJob, this.thumb, this.gate});
  static const defaultPort = 47824;
  static const _mostWires = 48;

  final Disk disk;
  final bool localOnly;
  final int port;
  final Gate? gate;

  /// Copies files from a third device to this one.
  final Future<Object?> Function(Args job, Progress progress, Stop stop)? runJob;
  final Future<Uint8List?> Function(String path, int size)? thumb;

  List<Share> shares = [];

  /// Where Copyleaf keeps its clips and keys. Nobody gets in, even when the whole drive is shared.
  String private = '';

  /// By the id of the pair.
  Map<String, Peer> _peers = {};
  final _tickets = <String, _Ticket>{};
  final _wires = <(FileWire, String)>{};
  ServerSocket? _server;
  int? get listening => _server?.port;

  set peers(Map<String, Peer> v) {
    _peers = v;
    // A device that was removed or disconnected loses its access at once.
    for (final (w, id) in _wires.toList()) {
      if (!v.containsKey(_tickets[id]?.owner ?? id)) w.close();
    }
  }

  Future<void> start() async {
    if (_server != null) return;
    final any = localOnly ? InternetAddress.loopbackIPv4 : InternetAddress.anyIPv4;
    try {
      _server = await ServerSocket.bind(any, port);
    } on SocketException {
      _server = await ServerSocket.bind(any, 0);
    }
    _server!.listen((s) => unawaited(_accept(s)), onError: (Object _) {});
  }

  void stop() {
    _server?.close();
    _server = null;
    for (final (w, _) in _wires.toList()) {
      w.close();
    }
  }

  Future<void> _accept(Socket s) async {
    if (_wires.length >= _mostWires || !LanSync.isLocalAddress(s.remoteAddress.address)) return s.destroy();
    final r = await FileWire.accept(s, (id) {
      if (_peers[id] case final p?) return p.key;
      final t = _tickets[id];
      return t == null || DateTime.now().isAfter(t.ends) || !_peers.containsKey(t.owner) ? null : t.key;
    }, fast: disk.fast);
    if (r == null) return;
    final (w, id) = r;
    _wires.add(r);
    try {
      while (_server != null) {
        final m = await w.next(wait: const Duration(minutes: 2));
        // Says that this device is still at work.
        final pulse = Timer.periodic(const Duration(seconds: 5), (_) => w.alive());
        final stop = Stop();
        final gone = w.ended(stop.call);
        try {
          await _answer(w, id, m.json, stop);
        } on SocketException {
          rethrow;
        } on Object catch (e) {
          final f = FileProblem.from(e);
          await w.send({'err': f.message, 'kind': f.kind});
          if (m.json['t'] == 'put') {
            // The other device may still be sending.
            while ((await w.next()).piece != null) {}
            return;
          }
        } finally {
          pulse.cancel();
          gone();
        }
      }
    } on Object {
      // The other device left.
    } finally {
      _wires.remove(r);
      w.close();
    }
  }

  // What a device may see

  bool? _right(Share s, String peer) => s.access[peer];

  /// The real path of `/share/folder/file`, after checking that [peer] may use it. With [all],
  /// everything in it is used too.
  Future<String> _real(String path, String peer, {bool change = false, bool inside = false, bool all = false}) async {
    final parts = path.split('/');
    if (parts.length < 2 || parts.first.isNotEmpty) throw FileProblem("This isn't shared with you.", kind: 'denied');
    final share = shares.where((s) => s.id == parts[1]).firstOrNull, right = share == null ? null : _right(share, peer);
    if (share == null || right == null) throw FileProblem("This folder isn't shared with this device any more.", kind: 'denied');
    if (change && !right) throw FileProblem('You can look at "${share.name}", but not change it.', kind: 'denied');
    final rel = parts.skip(2).toList();
    if (inside && rel.isEmpty) throw FileProblem('The shared folder itself stays as it is.', kind: 'denied');
    for (final n in rel) {
      // On a phone, every name that exists is fine. On Windows, names such as "a:b" reach other things.
      if (n.isEmpty || n == '.' || n == '..' || n.contains('\x00') || Platform.isWindows && badName(n) != null || n.toLowerCase() == binFolder) {
        throw FileProblem("This name can't be used.", kind: 'denied');
      }
    }
    final real = p.joinAll([share.path, ...rel]);
    await _stay(share, real, all: all);
    return real;
  }

  /// A link inside the folder must not lead out of it.
  Future<void> _stay(Share share, String real, {bool all = false}) async {
    final root = await Directory(share.path).resolveSymbolicLinks().onError<FileSystemException>(
        (_, _) => throw FileProblem('"${share.name}" isn\'t there any more.', kind: 'gone'));
    var at = real;
    while (true) {
      final type = await FileSystemEntity.type(at, followLinks: false);
      if (type != FileSystemEntityType.notFound) break;
      if (p.equals(at, share.path)) break;
      at = p.dirname(at);
    }
    final String full;
    try {
      full = await File(at).resolveSymbolicLinks();
    } on FileSystemException {
      throw FileProblem("This can't be opened from here.", kind: 'denied');
    }
    final inRoot = p.equals(root, full) || p.isWithin(root, full);
    if (!inRoot || p.split(p.relative(full, from: root)).any((n) => n.toLowerCase() == binFolder)) {
      throw FileProblem("This leads out of the shared folder.", kind: 'denied');
    }
    if (private.isEmpty) return;
    final own = await Directory(private).resolveSymbolicLinks().onError<FileSystemException>((_, _) => private);
    if (p.equals(own, full) || p.isWithin(own, full) || all && p.isWithin(full, own)) {
      throw FileProblem('Copyleaf keeps its own files closed.', kind: 'denied');
    }
  }

  /// `/share/rel` for a real path, if [peer] may see it.
  String? _virtual(String real, String peer, {bool change = false}) {
    for (final s in shares) {
      final right = _right(s, peer);
      if (right == null || change && !right || !p.isWithin(s.path, real)) continue;
      return '/${s.id}/${p.split(p.relative(real, from: s.path)).join('/')}';
    }
    return null;
  }

  static const _reading = {'list', 'stat', 'size', 'walk', 'search', 'analyze', 'branch', 'dupes', 'hash', 'space', 'text'};
  static const _changing = {'mkdir', 'new', 'part', 'partHash', 'unpart', 'plan'};

  Future<void> _answer(FileWire w, String id, Map<String, Object?> m, Stop stop) async {
    final op = m['t'], ticket = _tickets[id], peer = _peers[ticket?.owner ?? id]?.peer;
    if (peer == null) throw FileProblem('This device is not connected any more.', kind: 'denied');
    final path = m['path'] as String? ?? '';
    if (ticket != null) {
      final ok = {'stat', 'walk', 'get', 'hash'}.contains(op) && ticket.paths.any((x) => path == x || path.startsWith('$x/'));
      if (!ok) throw FileProblem("This isn't shared with you.", kind: 'denied');
    }
    Future<void> ok(Object? v) => w.send({'ok': v});
    void progress(Map<String, Object?> now) => w.send({'p': now}).catchError((Object _) => stop());

    switch (op) {
      case 'shares':
        return ok([
          for (final s in shares)
            if (_right(s, peer) case final right?)
              {'id': s.id, 'name': s.name, 'write': right, 'space': await disk.call('space', {'path': s.path}).catchError((Object _) => null)}
        ]);
      case 'get':
        final real = await _real(path, peer);
        final r = await disk.read(real, m['from']! as int, check: m['check'] != false, stop: stop);
        await ok({'size': r.size, 'modified': r.modified});
        await for (final b in r.pieces) {
          await w.sendPiece(b);
        }
        final root = await r.root();
        return ok({'root': root == null ? null : base64.encode(root)});
      case 'put':
        final real = await _real(path, peer, change: true, inside: true);
        final policy = IfExists.values.byName(m['policy']! as String);
        await ok(null);
        final root = Completer<Uint8List?>();
        root.future.ignore();
        Stream<Uint8List> pieces() async* {
          while (true) {
            final x = await w.next();
            if (x.piece case final b?) {
              yield b;
            } else {
              final r = x.json['root'] as String?;
              root.complete(r == null ? null : base64.decode(r));
              return;
            }
          }
        }

        final done = await disk.write(real, Reading(m['size']! as int, m['modified']! as int, pieces(), () => root.future), m['from']! as int, policy, stop: stop);
        return ok(done);
      case 'rename':
        return ok(await disk.call('rename', {'path': await _real(path, peer, change: true, inside: true, all: true), 'name': m['name']}));
      case 'delete':
        return ok(await disk.call('delete', {'path': await _real(path, peer, change: true, inside: true, all: true), 'forever': m['forever']}));
      case 'move':
        final from = await _real(path, peer, change: true, inside: true, all: true);
        return ok(await disk.call('move', {'path': from, 'to': await _real(m['to']! as String, peer, change: true, inside: true)}));
      case 'thumb':
        final b = await thumb?.call(await _real(path, peer), m['size'] as int? ?? 256);
        return ok(b == null ? null : base64.encode(b));
      case 'bin':
        return ok([
          for (final b in await disk.binned())
            if (_virtual(b.from, peer) case final v?) {'id': b.id, 'path': v, 'at': b.at, 'entry': b.entry.toJson()}
        ]);
      case 'restore' || 'erase':
        for (final b in await disk.binned()) {
          if (!(m['ids']! as List).contains(b.id) || _virtual(b.from, peer, change: true) == null) continue;
          op == 'erase' ? await disk.eraseBinned(b) : await disk.restore(b);
        }
        return ok(null);
      case 'ticket':
        final paths = (m['paths']! as List).cast<String>();
        for (final x in paths) {
          await _real(x, peer);
        }
        _tickets.removeWhere((_, t) => DateTime.now().isAfter(t.ends));
        final t = _Ticket(randomBytes(32), id, paths), name = newId();
        _tickets[name] = t;
        return ok({'id': name, 'key': base64.encode(t.key)});
      case 'job':
        // Everything that it writes stays below a folder that this device may change.
        final job = {...m};
        job['items'] = [
          for (final i in (m['items']! as List).cast<Map<String, dynamic>>())
            {
              'from': i['from'],
              'to': await _real(i['to'] as String, peer, change: true, inside: true),
              if (m['ticket'] == null) 'real': await _real(i['from'] as String, peer, change: m['move'] == true, inside: m['move'] == true, all: true),
            }
        ];
        return ok(await runJob!(job, progress, stop));
      case final String o when _reading.contains(o):
        return ok(await disk.call(o, {...m, 'path': await _real(path, peer)}, progress: progress, stop: stop, gate: gate));
      case final String o when _changing.contains(o):
        return ok(await disk.call(o, {...m, 'path': await _real(path, peer, change: true)}, progress: progress, stop: stop));
    }
    throw FileProblem('Update Copyleaf on both devices.');
  }
}
