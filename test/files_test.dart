import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:copyleaf/core/vault_crypto.dart';
import 'package:copyleaf/files/budget.dart';
import 'package:copyleaf/files/disk.dart';
import 'package:copyleaf/files/engine.dart';
import 'package:copyleaf/files/fast.dart';
import 'package:copyleaf/files/names.dart';
import 'package:copyleaf/files/wire.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// A device with its own folder, in this process.
class Box {
  Box(this.name);
  final String name;
  late final Directory home = Directory.systemTemp.createTempSync('copyleaf-$name');
  late final Directory open = Directory(p.join(home.path, 'open'))..createSync();
  late FileEngine engine;
  int? port;
  List<Job> jobs = [];
  List<Map<Object?, Object?>> syncs = [];
  final _asked = <int, Completer<Object?>>{};
  final progress = <Map<Object?, Object?>>[];
  final shares = <Map<String, Object?>>[];
  final access = <String, bool>{};
  Map<String, Object?> extra = {};
  int _n = 0;

  Future<void> start() async {
    engine = FileEngine(_take, (what, a) async => null, dir: p.join(home.path, 'app'), localOnly: true, port: 0);
    await engine.start();
    await setup();
  }

  Future<void> setup({Budget budget = const Budget(rest: 0)}) => engine.take({
        't': 'setup', 'budget': budget.toJson(), 'volumes': <String>[], 'check': true, 'syncOn': true, 'binDays': 30, 'index': false, //
        'shares': [if (access.isNotEmpty) {'id': 'open', 'name': 'Open', 'path': open.path, 'access': access}], ...extra,
      });

  void _take(Map<String, Object?> m) {
    switch (m['t']) {
      case 'port':
        port = m['port'] as int?;
      case 'jobs':
        jobs = [for (final j in m['all']! as List) Job.fromJson(jsonDecode(jsonEncode(j)) as Map)];
      case 'syncs':
        syncs = (m['all']! as List).cast();
      case 'progress':
        progress.add(m['now']! as Map);
      case 'answer':
        final c = _asked.remove(m['id'])!;
        m.containsKey('err') ? c.completeError(FileProblem(m['err']! as String, kind: m['kind']! as String)) : c.complete(m['ok']);
    }
  }

  Future<Object?> call(String? device, String op, Map<String, Object?> args) {
    final c = _asked[++_n] = Completer();
    unawaited(engine.take({'t': 'call', 'id': _n, 'device': device, 'op': op, 'args': args}));
    return c.future;
  }

  Future<List<String>> names(String? device, String path) async =>
      [for (final j in await call(device, 'list', {'path': path}) as List) (j as Map)['n'] as String]..sort();

  Future<void> copy({String? from, String? to, required List<(String, bool)> paths, required String folder, bool move = false, IfExists policy = IfExists.keepBoth}) =>
      call(null, 'addJob', {
        'from': from, 'to': to, 'folder': folder, 'move': move, 'policy': policy.name, //
        'paths': [for (final (x, dir) in paths) {'path': x, 'name': x.split(RegExp(r'[/\\]')).last, 'dir': dir}],
      });

  File file(String rel, [List<int>? data]) {
    final f = File(p.join(open.path, rel));
    if (data != null) {
      f
        ..createSync(recursive: true)
        ..writeAsBytesSync(data);
    }
    return f;
  }

  Future<void> stop() async {
    await engine.close();
    home.deleteSync(recursive: true);
  }
}

Future<void> until(bool Function() ok, {String Function()? why}) async {
  final end = DateTime.now().add(const Duration(seconds: 20));
  while (!ok()) {
    if (DateTime.now().isAfter(end)) fail('timed out ${why?.call() ?? ''}');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

Matcher problem(String kind) => throwsA(isA<FileProblem>().having((e) => e.kind, 'kind', kind));
Uint8List noise(int n, [int seed = 1]) {
  final r = Random(seed), b = Uint8List(n);
  for (var i = 0; i < n; i++) {
    b[i] = r.nextInt(256);
  }
  return b;
}

void main() {
  late Box pc, phone, tablet;
  final keys = <String, Uint8List>{};

  /// What the clip connection would tell each one about the others.
  Future<void> meet(List<Box> all, {Set<String> away = const {}}) async {
    for (final a in all) {
      await a.engine.take({
        't': 'peers',
        'all': [
          for (final b in all)
            if (a != b)
              Peer(
                      id: ([a.name, b.name]..sort()).join('-'),
                      peer: b.name,
                      name: b.name,
                      key: keys.putIfAbsent(([a.name, b.name]..sort()).join('-'), () => randomBytes(32)),
                      phone: false,
                      host: away.contains(b.name) || away.contains(a.name) ? null : '127.0.0.1',
                      port: b.port)
                  .toJson()
        ]
      });
    }
  }

  setUp(() async {
    pc = Box('pc');
    phone = Box('phone');
    tablet = Box('tablet');
    phone.access['pc'] = true;
    tablet.access['pc'] = true;
    pc.access['phone'] = false; // The phone may look, but not change.
    for (final b in [pc, phone, tablet]) {
      await b.start();
    }
    await meet([pc, phone, tablet]);
  });
  tearDown(() async {
    for (final b in [pc, phone, tablet]) {
      await b.stop();
    }
  });

  test('encryption and hashes are the same everywhere', () async {
    final key = randomBytes(32), data = noise(100000), a = Fast.system, b = DartFast();
    expect(await b.unseal(key, 7, await a.seal(key, 7, data)), data);
    expect(await a.unseal(key, 7, await b.seal(key, 7, data)), data);
    expect(await a.sha(data), await b.sha(data));
    expect(await a.unseal(key, 0, await a.seal(key, 0, Uint8List(0))), isEmpty);
    final bad = await a.seal(key, 7, data);
    bad[500] ^= 1;
    await expectLater(a.unseal(key, 7, bad), throwsA(isA<ChangedData>()));
    bad[500] ^= 1;
    await expectLater(a.unseal(key, 8, bad), throwsA(isA<ChangedData>()));
  });

  test('a device sees only what is shared with it', () async {
    phone.file('a.txt', [1, 2, 3]);
    final list = await pc.call('phone', 'shares', {}) as List;
    expect((list.single as Map)['name'], 'Open');
    expect(await pc.names('phone', '/open'), ['a.txt']);
    for (final path in ['', '/', '/other', '/open/..', '/open/../app', '/open/./a.txt', '/open//a.txt', '/open/$binFolder', phone.home.path]) {
      await expectLater(pc.call('phone', 'list', {'path': path}), problem('denied'), reason: path);
    }
    // Not connected with the phone, or not allowed to change.
    await expectLater(tablet.call('phone', 'list', {'path': '/open'}), problem('denied'));
    expect(await tablet.call('phone', 'shares', {}), isEmpty);
    pc.file('b.txt', [1]);
    expect(await phone.names('pc', '/open'), ['b.txt']);
    for (final (op, a) in <(String, Map<String, Object?>)>[
      ('delete', {'path': '/open/b.txt'}),
      ('rename', {'path': '/open/b.txt', 'name': 'c.txt'}),
      ('new', {'path': '/open', 'name': 'x'}),
      ('mkdir', {'path': '/open/x'}),
      ('move', {'path': '/open/b.txt', 'to': '/open/c.txt'}),
    ]) {
      await expectLater(phone.call('pc', op, a), problem('denied'), reason: op);
    }
    await expectLater(phone.copy(to: 'pc', paths: [(phone.file('a.txt').path, false)], folder: '/open'), problem('denied'));
    expect(pc.open.listSync(), hasLength(1));
  });

  test('a whole drive is open, but not what Copyleaf keeps', () async {
    final app = p.join(phone.home.path, 'app'), root = p.rootPrefix(phone.home.path);
    String at(String real) => '/drive/${p.split(p.relative(real, from: root)).join('/')}';
    phone.file('a.txt', [1, 2, 3]);
    File(p.join(app, 'key.bin')).writeAsStringSync('secret');
    phone.extra = {
      'private': app,
      'shares': [{'id': 'drive', 'name': 'Drive', 'path': root, 'whole': true, 'access': {'pc': true}}],
    };
    await phone.setup();
    expect(await pc.names('phone', '/drive'), isNotEmpty);
    expect(await pc.names('phone', at(phone.open.path)), ['a.txt']);
    await expectLater(pc.call('phone', 'list', {'path': at(app)}), problem('denied'));
    await expectLater(pc.call('phone', 'text', {'path': at(p.join(app, 'key.bin'))}), problem('denied'));
    await expectLater(pc.call('phone', 'delete', {'path': at(app)}), problem('denied'));
    await expectLater(pc.call('phone', 'delete', {'path': at(phone.home.path)}), problem('denied'));
    await expectLater(pc.call('phone', 'rename', {'path': at(phone.home.path), 'name': 'x'}), problem('denied'));
    await pc.call('phone', 'rename', {'path': at(p.join(phone.open.path, 'a.txt')), 'name': 'b.txt'});
    expect(phone.file('b.txt').existsSync(), isTrue);
    await expectLater(tablet.call('phone', 'list', {'path': '/drive'}), problem('denied'));
  });

  test('a link does not lead out of a shared folder', () async {
    Directory(p.join(phone.home.path, 'secret')).createSync();
    File(p.join(phone.home.path, 'secret', 's.txt')).writeAsStringSync('s');
    final link = p.join(phone.open.path, 'way');
    if (Platform.isWindows) {
      Process.runSync('cmd', ['/c', 'mklink', '/J', link, p.join(phone.home.path, 'secret')]);
    } else {
      Link(link).createSync(p.join(phone.home.path, 'secret'));
    }
    expect(FileSystemEntity.isLinkSync(link), isTrue);
    await expectLater(pc.call('phone', 'list', {'path': '/open/way'}), problem('denied'));
    await expectLater(pc.call('phone', 'text', {'path': '/open/way/s.txt'}), problem('denied'));
    await expectLater(pc.call('phone', 'mkdir', {'path': '/open/way/new'}), problem('denied'));
    final size = await pc.call('phone', 'size', {'path': '/open'}) as Map;
    expect(size['files'], 0);
    if (Platform.isWindows) Process.runSync('cmd', ['/c', 'rmdir', link]);
  });

  test('strangers and wrong keys get nothing', () async {
    final port = phone.port!;
    await expectLater(FileWire.dial('127.0.0.1', port, 'pc-phone', randomBytes(32)), throwsA(isA<SocketException>()));
    await expectLater(FileWire.dial('127.0.0.1', port, 'nobody', randomBytes(32)), throwsA(isA<SocketException>()));
    // A device that is removed loses its open connections too.
    await pc.names('phone', '/open');
    await phone.engine.take({'t': 'peers', 'all': <Object?>[]});
    await expectLater(pc.names('phone', '/open'), problem('away'));
  });

  test('folders are copied both ways, with dates and hashes', () async {
    final big = noise(5 * 1024 * 1024 + 77);
    phone
      ..file('trip/one.jpg', big)
      ..file('trip/deep/two.txt', utf8.encode('two'))
      ..file('trip/zero.txt', []);
    Directory(p.join(phone.open.path, 'trip', 'empty')).createSync();
    final when = DateTime(2020, 5, 6, 7, 8, 10);
    phone.file('trip/one.jpg').setLastModifiedSync(when);

    await pc.copy(from: 'phone', paths: [('/open/trip', true)], folder: pc.open.path);
    await until(() => pc.jobs.singleOrNull?.state == JobState.done, why: () => '${pc.jobs.map((j) => j.toJson())}');
    expect(pc.file('trip/one.jpg').readAsBytesSync(), big);
    expect(pc.file('trip/one.jpg').lastModifiedSync(), when);
    expect(pc.file('trip/deep/two.txt').readAsStringSync(), 'two');
    expect(pc.file('trip/zero.txt').lengthSync(), 0);
    expect(Directory(p.join(pc.open.path, 'trip', 'empty')).existsSync(), isTrue);
    expect(pc.jobs.single.tally.bytes, big.length + 3);

    // Back again beside the first one, and then as a move.
    await pc.copy(to: 'phone', paths: [(p.join(pc.open.path, 'trip'), true)], folder: '/open');
    await until(() => pc.jobs.length == 2 && pc.jobs.last.state == JobState.done);
    expect(phone.file('trip 2/one.jpg').readAsBytesSync(), big);
    await pc.copy(from: 'phone', paths: [('/open/trip 2', true)], folder: p.join(pc.home.path, 'moved'), move: true);
    await until(() => pc.jobs.length == 3 && pc.jobs.last.state == JobState.done);
    expect(Directory(p.join(phone.open.path, 'trip 2')).existsSync(), isFalse);
    expect(File(p.join(pc.home.path, 'moved', 'trip 2', 'one.jpg')).lengthSync(), big.length);
    await expectLater(pc.copy(paths: [(p.join(pc.open.path, 'trip'), true)], folder: p.join(pc.open.path, 'trip', 'deep')), throwsA(isA<FileProblem>()));
    expect(pc.home.listSync(recursive: true).where((e) => e.path.endsWith(partEnding)), isEmpty);
  });

  test('what happens with a file that is there already', () async {
    phone.file('a.txt', utf8.encode('new'));
    pc.file('a.txt', utf8.encode('older'));
    Future<void> get(IfExists policy, int n) async {
      await pc.copy(from: 'phone', paths: [('/open/a.txt', false)], folder: pc.open.path, policy: policy);
      await until(() => pc.jobs.length == n && pc.jobs.every((j) => j.state == JobState.done));
    }

    await get(IfExists.skip, 0);
    expect(pc.file('a.txt').readAsStringSync(), 'older');
    await get(IfExists.keepBoth, 1);
    expect(pc.file('a 2.txt').readAsStringSync(), 'new');
    await get(IfExists.replace, 2);
    expect(pc.file('a.txt').readAsStringSync(), 'new');
    final bin = await pc.call(null, 'bin', {}) as List;
    final mine = bin.cast<Map<Object?, Object?>>().where((b) => p.equals(b['path']! as String, pc.file('a.txt').path)).toList();
    expect(mine, hasLength(1));
    await pc.call(null, 'erase', {'ids': [mine.single['id']]});
  });

  test('files go straight from one device to the other', () async {
    final data = noise(3 * 1024 * 1024);
    phone.file('v/film.mp4', data);
    await pc.copy(from: 'phone', to: 'tablet', paths: [('/open/v', true)], folder: '/open');
    await until(() => pc.jobs.singleOrNull?.state == JobState.done, why: () => '${pc.jobs.map((j) => j.toJson())}');
    expect(pc.jobs.single.direct, isTrue);
    expect(tablet.file('v/film.mp4').readAsBytesSync(), data);
    expect(pc.jobs.single.tally.bytes, data.length);
    // The tablet still can't look around on the phone.
    await expectLater(tablet.names('phone', '/open'), problem('denied'));

    await pc.copy(from: 'phone', to: 'phone', paths: [('/open/v', true)], folder: '/open');
    await until(() => pc.jobs.length == 2 && pc.jobs.last.state == JobState.done, why: () => '${pc.jobs.last.toJson()}');
    expect(phone.file('v 2/film.mp4').readAsBytesSync(), data);
    await pc.copy(from: 'phone', to: 'tablet', paths: [('/open/v 2', true)], folder: '/open', move: true);
    await until(() => pc.jobs.length == 3 && pc.jobs.last.state == JobState.done, why: () => '${pc.jobs.last.toJson()}');
    expect(phone.file('v 2/film.mp4').existsSync(), isFalse);
    expect(tablet.file('v 2/film.mp4').readAsBytesSync(), data);
  });

  test('a transfer goes on after a break, where it stopped', () async {
    final data = noise(60 * 1024 * 1024);
    phone.file('big.bin', data);
    await pc.copy(from: 'phone', paths: [('/open/big.bin', false)], folder: pc.open.path);
    final part = File('${pc.file('big.bin').path}$partEnding');
    await until(() => part.existsSync() && part.lengthSync() > 8 << 20);
    phone.engine.server.stop(); // As when the phone leaves the Wi-Fi.
    await meet([pc, phone, tablet], away: {'phone'});
    await until(() => pc.jobs.single.state == JobState.waiting, why: () => '${pc.jobs.single.toJson()}');
    final had = part.lengthSync();
    expect(had, lessThan(data.length));
    expect(pc.file('big.bin').existsSync(), isFalse);
    await phone.engine.server.start();
    phone.port = phone.engine.server.listening;
    await meet([pc, phone, tablet]);
    await until(() => pc.jobs.single.state == JobState.done, why: () => '${pc.jobs.single.toJson()}');
    expect(pc.file('big.bin').readAsBytesSync(), data);
    expect(part.existsSync(), isFalse);

    // Cancel leaves nothing half done.
    await pc.copy(to: 'phone', paths: [(pc.file('big.bin').path, false)], folder: '/open');
    final there = File('${phone.file('big 2.bin').path}$partEnding');
    await until(() => there.existsSync() && there.lengthSync() > 1 << 20);
    await pc.engine.take({'t': 'job', 'id': pc.jobs.last.id, 'do': 'cancel'});
    await until(() => !there.existsSync());
    expect(phone.file('big 2.bin').existsSync(), isFalse);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('an unfinished file with other contents is not trusted', () async {
    final data = noise(6 * 1024 * 1024);
    phone.file('x.bin', data);
    File('${pc.file('x.bin').path}$partEnding').writeAsBytesSync(noise(3 * 1024 * 1024, 9));
    await pc.copy(from: 'phone', paths: [('/open/x.bin', false)], folder: pc.open.path);
    await until(() => pc.jobs.single.state == JobState.done);
    expect(pc.file('x.bin').readAsBytesSync(), data);
  });

  test('deleted things come back from the bin', () async {
    phone.file('note.txt', utf8.encode('keep me'));
    await pc.call('phone', 'delete', {'path': '/open/note.txt'});
    expect(phone.file('note.txt').existsSync(), isFalse);
    final bin = (await pc.call('phone', 'bin', {}) as List).cast<Map<Object?, Object?>>().where((b) => b['path'] == '/open/note.txt');
    expect(bin, hasLength(1));
    // One that only may look can't see others' things, nor put them back.
    expect((await tablet.call('phone', 'bin', {}) as List), isEmpty);
    await pc.call('phone', 'restore', {'ids': [bin.single['id']]});
    expect(phone.file('note.txt').readAsStringSync(), 'keep me');
    await expectLater(pc.call('phone', 'delete', {'path': '/open'}), problem('denied'));
    await pc.call('phone', 'delete', {'path': '/open/note.txt', 'forever': true});
    expect((await pc.call('phone', 'bin', {}) as List).where((b) => (b as Map)['path'] == '/open/note.txt'), isEmpty);
  });

  test('sizes, search, storage and duplicates', () async {
    final same = noise(200000);
    phone
      ..file('a/one.jpg', same)
      ..file('b/copy of one.jpg', same)
      ..file('b/other.jpg', noise(200000, 5))
      ..file('b/Holiday Plan.pdf', noise(1000));
    final size = await pc.call('phone', 'size', {'path': '/open'}) as Map;
    expect((size['size'], size['files'], size['folders']), (601000, 4, 2));
    final found = (await pc.call('phone', 'search', {'path': '/open', 'text': 'plan holi'}) as Map)['found'] as List;
    expect((found.single as Map)['n'], 'b/Holiday Plan.pdf');
    final use = await pc.call('phone', 'analyze', {'path': '/open'}) as Map;
    expect((use['kinds'] as Map)['picture'], [600000, 3]);
    final branch = await pc.call('phone', 'branch', {'path': '/open'}) as Map;
    expect({for (final e in (branch['entries'] as List).cast<Map<Object?, Object?>>()) if (e['d'] == true) e['n']: e['s']}, {'b': 401000, 'a': 200000});
    final groups = (await pc.call('phone', 'dupes', {'path': '/open'}) as Map)['groups'] as List;
    expect([for (final f in (groups.single as Map)['files'] as List) (f as Map)['n']]..sort(), ['a/one.jpg', 'b/copy of one.jpg']);

    // The same search from the index.
    phone.extra = {'index': true};
    await phone.setup();
    await phone.engine.disk.list(phone.open.path);
    final index = phone.engine;
    index.disk.lookup = (path, a) => null;
    expect((await pc.call('phone', 'search', {'path': '/open', 'kind': 'picture'}) as Map)['found'], hasLength(3));
  });

  test('two folders stay the same, and deletions go to the bin', () async {
    Future<String> sync([String what = 'now']) async {
      await pc.engine.take({'t': 'sync', 'id': pc.syncs.single['id'], 'do': what});
      await until(() => pc.syncs.single['running'] != true);
      return pc.syncs.single['note']! as String;
    }

    pc.file('s/here.txt', utf8.encode('here'));
    phone.file('s/there.txt', utf8.encode('there'));
    await pc.call(null, 'addSync', {'local': p.join(pc.open.path, 's'), 'device': 'phone', 'remote': '/open/s', 'remoteName': 'Open', 'way': 'both'});
    await until(() => pc.syncs.isNotEmpty && pc.syncs.single['running'] != true && pc.syncs.single['note'] != 'Syncing');
    expect(pc.file('s/there.txt').readAsStringSync(), 'there');
    expect(phone.file('s/here.txt').readAsStringSync(), 'here');
    expect(await sync(), startsWith('Up to date'));

    phone.file('s/here.txt').deleteSync();
    pc.file('s/there.txt').writeAsStringSync('changed here');
    pc.file('s/new/n.txt', utf8.encode('n'));
    await sync();
    expect(pc.file('s/here.txt').existsSync(), isFalse);
    expect(phone.file('s/there.txt').readAsStringSync(), 'changed here');
    expect(phone.file('s/new/n.txt').readAsStringSync(), 'n');

    // Both sides changed: the newer one wins, and the older one stays.
    pc.file('s/there.txt').writeAsStringSync('from the pc');
    phone.file('s/there.txt').writeAsStringSync('phone, later');
    phone.file('s/there.txt').setLastModifiedSync(DateTime.now().add(const Duration(seconds: 10)));
    await sync();
    await sync();
    expect(pc.file('s/there.txt').readAsStringSync(), 'phone, later');
    final older = Directory(p.join(phone.open.path, 's')).listSync().whereType<File>().where((f) => f.path.contains('older copy'));
    expect(older.single.readAsStringSync(), 'from the pc');

    // Very many deletions wait for the person.
    for (var i = 0; i < 20; i++) {
      pc.file('s/many/$i.txt', [i]);
    }
    await sync();
    expect(phone.file('s/many/19.txt').existsSync(), isTrue);
    Directory(p.join(phone.open.path, 's', 'many')).deleteSync(recursive: true);
    expect(await sync(), contains('20 files were deleted'));
    expect(pc.file('s/many/3.txt').existsSync(), isTrue);
    await sync('sure');
    expect(pc.file('s/many/3.txt').existsSync(), isFalse);
  });

  test('names are made safe for Windows', () {
    expect(cleanName('a:b?.txt', windows: true), 'a_b_.txt');
    expect(cleanName('con', windows: true), '_con');
    expect(cleanName('end. ', windows: true), 'end');
    expect(cleanName('a:b', windows: false), 'a:b');
    expect(badName('../x'), isNotNull);
    expect(numbered('a.tar.gz', 2, dir: false), 'a.tar 2.gz');
    expect(numbered('v1.5', 2, dir: true), 'v1.5 2');
  });

  test('Auto pauses background work, and goes on when things are better', () {
    final g = Governor();
    Budget at(Condition c) => (g..now = c).decide();
    expect(at(const Condition(cores: 8, memory: 16 << 30)).lanes, Budget.high.lanes);
    expect(at(const Condition(cores: 2, memory: 4 << 30)).thumbs, isFalse);
    expect(at(const Condition(battery: 15, charging: false)).why, contains('battery'));
    expect(at(const Condition(battery: 22, charging: false)).why, isNotEmpty); // Not clearly better yet.
    expect(at(const Condition(battery: 30, charging: false)).why, isEmpty);
    expect(at(const Condition(battery: 15)).why, isEmpty);
    expect(at(const Condition(busy: .95)).why, isNotEmpty);
    expect(at(const Condition(busy: .2)).why, isEmpty);
    g.preset = Preset.high;
    expect(at(const Condition(battery: 5, charging: false)).why, isEmpty);
    g
      ..preset = Preset.custom
      ..custom = const Budget(lanes: 7);
    expect(at(const Condition()).lanes, 7);
  });

  test('speed over this machine', () async {
    final f = phone.file('speed.bin'), out = f.openSync(mode: FileMode.write), piece = noise(1 << 20);
    for (var i = 0; i < 300; i++) {
      out.writeFromSync(piece);
    }
    out.closeSync();
    final w = Stopwatch()..start();
    await pc.copy(from: 'phone', paths: [('/open/speed.bin', false)], folder: pc.open.path);
    await until(() => pc.jobs.single.state == JobState.done);
    // ignore: avoid_print
    print('${(300000 / w.elapsedMilliseconds).round()} MB/s, both ends in one isolate, checked');
  });
}
