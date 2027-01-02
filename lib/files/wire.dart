import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../core/vault_crypto.dart' show randomBytes;
import 'disk.dart';
import 'fast.dart';
import 'names.dart';

/// A device that files can come from or go to, as the clip connection knows it.
class Peer {
  Peer({required this.id, required this.peer, required this.name, required this.key, required this.phone, this.host, this.port});
  Peer.fromJson(Map<Object?, Object?> j)
      : id = j['id']! as String,
        peer = j['peer']! as String,
        name = j['name']! as String,
        key = base64.decode(j['key']! as String),
        phone = j['phone'] == true,
        host = j['host'] as String?,
        port = j['port'] as int?;
  Map<String, Object?> toJson() =>
      {'id': id, 'peer': peer, 'name': name, 'key': base64.encode(key), 'phone': phone, 'host': host, 'port': port};

  /// The id of the pair of devices, which both know.
  final String id;

  /// The id of the other device itself.
  final String peer;
  final String name;

  /// Only for files. It is made from the key of the pair.
  final Uint8List key;
  final bool phone;

  /// Where its files can be reached now. Null when it isn't connected, or shares nothing.
  final String? host;
  final int? port;
  bool get here => host != null && port != null;
}

/// One connection for files. Like the one for clips, every connection has keys of its own, made
/// from the key of the pair and a new number of each side. Every message is encrypted, counted
/// and checked, so it can't be read, changed, repeated or moved.
class FileWire {
  FileWire._(this._socket, this._fast) {
    _socket.setOption(SocketOption.tcpNoDelay, true);
    _in = StreamIterator(_socket);
    unawaited(_socket.done.catchError((Object _) {}));
  }

  final Socket _socket;
  final Fast _fast;
  late final StreamIterator<Uint8List> _in;
  Uint8List _have = Uint8List(0);
  int _at = 0;
  Uint8List? _sendKey, _readKey;
  int _sent = 0, _read = 0;
  bool closed = false;
  Future<void> _writing = Future.value();

  static const _plainLimit = 1024;

  /// A piece of a file, or a list of 500 long names.
  static const _limit = 4 * pieceSize;
  static const _first = Duration(seconds: 5);

  /// How long to wait for a device that is at work. It says something every five seconds.
  static const patience = Duration(seconds: 40);

  /// Connects to a device that waits for connections.
  static Future<FileWire> dial(String host, int port, String id, Uint8List key, {Fast? fast}) async {
    final w = FileWire._(await Socket.connect(host, port, timeout: const Duration(seconds: 4)), fast ?? Fast.system);
    try {
      final mine = randomBytes(16);
      await w._write(utf8.encode(jsonEncode({'v': 1, 'id': id, 'n': base64.encode(mine)})));
      final r = jsonDecode(utf8.decode(await w._frame(_plainLimit, _first))) as Map<String, dynamic>;
      w._secure(key, mine, base64.decode(r['n'] as String), client: true);
      await w.send({'t': 'hi'});
      if ((await w.next(wait: _first)).json['t'] != 'hi') throw const SocketException('refused');
      return w;
    } on Object catch (e) {
      w.close();
      if (e is SocketException || e is TimeoutException) rethrow;
      throw const SocketException('refused');
    }
  }

  /// The other side. [keyOf] knows the key for an id, or null for strangers.
  static Future<(FileWire, String)?> accept(Socket socket, Uint8List? Function(String id) keyOf, {Fast? fast}) async {
    final w = FileWire._(socket, fast ?? Fast.system);
    try {
      final hello = jsonDecode(utf8.decode(await w._frame(_plainLimit, _first))) as Map<String, dynamic>;
      final id = hello['id'] as String, key = hello['v'] == 1 ? keyOf(id) : null;
      if (key == null) throw const FormatException();
      final mine = randomBytes(16);
      await w._write(utf8.encode(jsonEncode({'n': base64.encode(mine)})));
      w._secure(key, base64.decode(hello['n'] as String), mine, client: false);
      // Only a device with the key gets past this line.
      if ((await w.next(wait: _first, limit: _plainLimit)).json['t'] != 'hi') throw const FormatException();
      await w.send({'t': 'hi'});
      return (w, id);
    } on Object {
      w.close(); // Strangers can send anything.
      return null;
    }
  }

  void _secure(Uint8List key, List<int> clientNumber, List<int> serverNumber, {required bool client}) {
    if (clientNumber.length != 16 || serverNumber.length != 16) throw const FormatException();
    Uint8List make(String to) =>
        Uint8List.fromList(Hmac(sha256, key).convert([...utf8.encode('copyleaf-files-1 $to'), ...clientNumber, ...serverNumber]).bytes);
    _sendKey = make(client ? 'server' : 'client');
    _readKey = make(client ? 'client' : 'server');
  }

  Future<Uint8List> _bytes(int n, Duration wait) async {
    final out = Uint8List(n);
    for (var got = 0; got < n;) {
      if (_at == _have.length) {
        if (!await _in.moveNext().timeout(wait)) throw const SocketException('closed');
        _have = _in.current;
        _at = 0;
      }
      final take = n - got < _have.length - _at ? n - got : _have.length - _at;
      out.setRange(got, got + take, _have, _at);
      got += take;
      _at += take;
    }
    return out;
  }

  Future<Uint8List> _frame(int limit, Duration wait) async {
    final n = ByteData.sublistView(await _bytes(4, wait)).getUint32(0);
    if (n > limit) throw const SocketException('too long');
    return _bytes(n, wait);
  }

  Future<void> _write(Uint8List data) async {
    if (closed) throw const SocketException('closed');
    _socket
      ..add((ByteData(4)..setUint32(0, data.length)).buffer.asUint8List())
      ..add(data);
    await _socket.flush();
  }

  /// The next message that isn't only a sign of life.
  Future<Message> next({Duration wait = patience, int limit = _limit}) async {
    while (true) {
      final Uint8List d;
      try {
        d = await _fast.unseal(_readKey!, _read, await _frame(limit, wait));
      } on ChangedData {
        close();
        throw const SocketException('damaged');
      }
      _read++;
      if (d.isEmpty) continue;
      if (d[0] == 1) return Message(const {}, Uint8List.sublistView(d, 1));
      return Message((jsonDecode(utf8.decode(Uint8List.sublistView(d, 1))) as Map).cast(), null);
    }
  }

  Future<void> _sendBytes(Uint8List m) {
    final job = _writing.then((_) async => _write(await _fast.seal(_sendKey!, _sent++, m)));
    _writing = job.catchError((Object _) {});
    return job;
  }

  Future<void> send(Map<String, Object?> m) => _sendBytes(Uint8List.fromList([0, ...utf8.encode(jsonEncode(m))]));
  Future<void> sendPiece(Uint8List b) => _sendBytes(Uint8List(b.length + 1)
    ..[0] = 1
    ..setAll(1, b));

  /// Tells the other side that the work goes on.
  Future<void> alive() => _sendBytes(Uint8List(0)).catchError((Object _) => close());

  final _ends = <void Function()>{};

  /// Calls [then] when this connection ends. Returns what takes that back.
  void Function() ended(void Function() then) {
    _ends.add(then);
    return () => _ends.remove(then);
  }

  void close() {
    if (closed) return;
    closed = true;
    _socket.destroy();
    for (final f in _ends.toList()) {
      f();
    }
  }
}

class Message {
  const Message(this.json, this.piece);
  final Map<String, Object?> json;

  /// A piece of a file.
  final Uint8List? piece;
}

/// A device whose files can be listed, read and changed: this one, or another.
abstract class Place {
  Future<Object?> call(String op, Args a, {Progress? progress, Stop? stop, Gate? gate});
  Future<Reading> read(String path, int from, {required bool check, Stop? stop});
  Future<String> write(String path, Reading r, int from, IfExists policy, {Stop? stop, void Function(int bytes)? wrote});

  /// A path below [base], from one with `/` between its parts.
  String below(String base, String rel);
}

/// The files of another device, over its [FileWire].
class RemotePlace extends Place {
  RemotePlace(this._dial);
  final Future<FileWire> Function() _dial;
  final _idle = <(FileWire, DateTime)>[];
  bool _closed = false;

  static const _safeTwice = {'shares', 'list', 'stat', 'size', 'space', 'hash', 'part', 'partHash', 'text', 'thumb', 'bin'};

  Future<T> _use<T>(bool again, Stop? stop, Future<T> Function(FileWire w) work) async {
    stop?.check();
    FileWire? w;
    while (_idle.isNotEmpty && w == null) {
      final (old, since) = _idle.removeLast();
      if (!old.closed && DateTime.now().difference(since).inSeconds < 50) {
        w = old;
      } else {
        old.close();
      }
    }
    final used = w != null;
    try {
      w ??= await _dial();
    } on Object catch (e) {
      throw FileProblem.from(e);
    }
    final wire = w;
    stop?.add(wire.close);
    try {
      final r = await work(wire);
      _closed || _idle.length >= 8 ? wire.close() : _idle.add((wire, DateTime.now()));
      return r;
    } on _Refused catch (e) {
      // The device answered, so the connection is still good.
      _closed || _idle.length >= 8 ? wire.close() : _idle.add((wire, DateTime.now()));
      throw e.problem;
    } on Object catch (e) {
      wire.close();
      stop?.check();
      // A connection that waited may have ended while nobody looked.
      if (used && again && e is! FileProblem) return await _use(false, stop, work);
      throw FileProblem.from(e);
    } finally {
      stop?.remove(wire.close);
    }
  }

  static Map<String, Object?> _ok(Message m) {
    if (m.json['err'] case final String e) throw _Refused(FileProblem(e, kind: m.json['kind'] as String? ?? ''));
    return m.json;
  }

  @override
  Future<Object?> call(String op, Args a, {Progress? progress, Stop? stop, Gate? gate}) => _use(_safeTwice.contains(op), stop, (w) async {
        await w.send({...a, 't': op});
        while (true) {
          final m = _ok(await w.next());
          if (m['p'] case final Map<Object?, Object?> now) {
            progress?.call(now.cast());
            continue;
          }
          return m['ok'];
        }
      });

  @override
  Future<Reading> read(String path, int from, {required bool check, Stop? stop}) async {
    // The connection belongs to this file until its end.
    final ready = Completer<Reading>();
    final out = StreamController<Uint8List>(sync: true);
    final root = Completer<Uint8List?>();
    root.future.ignore();
    Completer<void>? paused;
    out
      ..onPause = (() => paused ??= Completer<void>())
      ..onResume = (() {
        paused?.complete();
        paused = null;
      })
      ..onCancel = () {
        paused?.complete();
        paused = null;
      };
    unawaited(_use(true, stop, (w) async {
      await w.send({'t': 'get', 'path': path, 'from': from, 'check': check});
      final head = _ok(await w.next())['ok']! as Map;
      final started = Completer<void>();
      out.onListen = started.complete;
      ready.complete(Reading(head['size'] as int, head['modified'] as int, out.stream, () => root.future));
      await started.future.timeout(const Duration(seconds: 30));
      while (true) {
        final m = await w.next();
        if (m.piece case final b?) {
          if (!out.hasListener) throw Stopped();
          out.add(b);
          if (paused case final p?) await p.future;
        } else {
          final r = (_ok(m)['ok']! as Map)['root'] as String?;
          root.complete(r == null ? null : base64.decode(r));
          return;
        }
      }
    }).then((_) => out.close(), onError: (Object e) {
      if (!ready.isCompleted) return ready.completeError(e);
      if (!root.isCompleted) root.completeError(e);
      if (out.hasListener) out.addError(e);
      unawaited(out.close());
    }));
    return ready.future;
  }

  @override
  Future<String> write(String path, Reading r, int from, IfExists policy, {Stop? stop, void Function(int bytes)? wrote}) => _use(false, stop, (w) async {
        await w.send({'t': 'put', 'path': path, 'from': from, 'size': r.size, 'modified': r.modified, 'policy': policy.name});
        _ok(await w.next());
        // The other side can stop at any time, such as when its drive is full.
        Object? problem;
        final answer = w.next(wait: const Duration(days: 1)).then(_ok)..ignore();
        unawaited(answer.then((_) {}, onError: (Object e) => problem = e));
        try {
          await for (final b in r.pieces) {
            if (problem != null) break;
            await w.sendPiece(b);
            wrote?.call(b.length);
          }
          if (problem == null) {
            final root = await r.root();
            await w.send({'t': 'end', 'root': root == null ? null : base64.encode(root)});
          }
        } on _Refused {
          w.close();
          rethrow;
        } on SocketException {
          // Its reason may have arrived just before the connection ended.
          await answer.timeout(const Duration(seconds: 1));
          rethrow;
        }
        try {
          return (await answer)['ok']! as String;
        } on _Refused {
          w.close(); // The other side still throws away what was on its way.
          rethrow;
        }
      });

  @override
  String below(String base, String rel) => rel.isEmpty ? base : '$base/$rel';

  void close() {
    _closed = true;
    for (final (w, _) in _idle) {
      w.close();
    }
    _idle.clear();
  }
}

class _Refused implements Exception {
  _Refused(this.problem);
  final FileProblem problem;
}
