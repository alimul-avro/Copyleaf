import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:copyleaf/core/store.dart';
import 'package:copyleaf/core/vault_crypto.dart';
import 'package:copyleaf/sync/lan_sync.dart';
import 'package:copyleaf/sync/remote.dart';
import 'package:flutter_test/flutter_test.dart';

class Box {
  Box(this.name, this.phone, this.port, [this.ports]);
  final List<int>? ports;
  final String name;
  final bool phone;
  final int port;
  late Store store;
  late LanSync lan;
  String? saved;
  final fresh = <String>[];

  Future<void> open() async {
    store = await Store.open(':memory:', randomBytes(32), deviceName: name, isPhone: phone);
    await start();
  }

  Future<void> start() async {
    lan = LanSync(store, (s) async => saved = s, port: port, localOnly: true, searchPorts: ports, onNewClip: fresh.add);
    await lan.open(saved);
  }

  List<String> get clips => store.list(const EverythingView()).map((c) => c.preview).toList()..sort();
}

Future<void> until(bool Function() ok, [int seconds = 8]) async {
  final end = DateTime.now().add(Duration(seconds: seconds));
  while (!ok()) {
    if (DateTime.now().isAfter(end)) fail('timed out');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

Future<int> freePort() async {
  final s = await ServerSocket.bind('127.0.0.1', 0);
  final p = s.port;
  await s.close();
  return p;
}

void main() {
  late Box pc, phone, tablet;
  setUp(() async {
    final port = await freePort();
    pc = Box('PC', false, port);
    phone = Box('Phone', true, port);
    tablet = Box('Tablet', true, port);
    for (final b in [pc, phone, tablet]) {
      await b.open();
    }
  });
  tearDown(() {
    for (final b in [pc, phone, tablet]) {
      b.lan.close();
      b.store.close();
    }
  });

  test('three devices stay equal in real time', () async {
    await pc.store.add(textClip('before pairing'));
    await phone.lan.join(await pc.lan.pairingCode());
    await tablet.lan.join(await pc.lan.pairingCode());
    await until(() => phone.clips.length == 1 && tablet.clips.length == 1);

    final watch = Stopwatch()..start();
    final id = await phone.store.add(textClip('from the phone'));
    await until(() => pc.clips.length == 2 && tablet.clips.length == 2);
    expect(watch.elapsedMilliseconds, lessThan(2000));
    expect(tablet.store.clip(id)!.onPhone, isTrue);
    expect(pc.fresh, [id]);

    final picture = randomBytes(3 * 1024 * 1024);
    final png = await pc.store.add({'png': picture});
    await until(() => phone.store.clip(png) != null && tablet.store.clip(png) != null);
    expect((await tablet.store.formats(png))['png'], picture);

    final folder = await tablet.store.addFolder('Bank');
    await tablet.store.add(textClip('iban 123'), folder: folder);
    await tablet.store.protectFolder(folder, 'pw');
    await until(() => phone.store.folder(folder)?.locked ?? false);
    await until(() => pc.store.folder(folder)?.locked ?? false);
    await phone.store.unlockFolder(folder, 'pw');
    expect(phone.store.list(FolderView(folder)).single.preview, 'iban 123');

    phone.store.delete([id]);
    await until(() => tablet.store.clip(id) == null && pc.store.clip(id) == null);
  });

  test('a device catches up after a break, also when the PC restarts', () async {
    await phone.lan.join(await pc.lan.pairingCode());
    phone.lan.pause();
    await until(() => !pc.lan.devices.single.connected);
    await pc.store.add(textClip('while away'));
    await phone.store.add(textClip('offline on the phone'));
    phone.lan.resume();
    await until(() => phone.clips.length == 2 && pc.clips.length == 2);

    pc.lan.close();
    await pc.start();
    await pc.store.add(textClip('after the restart'));
    await until(() => phone.clips.length == 3, 15);
  });

  test('a code works once, and a removed device is refused', () async {
    final code = await pc.lan.pairingCode();
    await phone.lan.join(code);
    await expectLater(tablet.lan.join(code), throwsA(isA<SyncError>()));
    await until(() => pc.lan.devices.single.connected);
    await pc.lan.remove(pc.lan.devices.single);
    await pc.store.add(textClip('secret'));
    await pc.lan.pairingCode(); // Listens again.
    phone.lan.resume();
    await until(() => phone.lan.devices.single.rejected, 15);
    expect(phone.clips, isEmpty);
  });

  test('only codes for the local network are accepted', () async {
    final code = Uri.parse(await pc.lan.pairingCode());
    final away = code.replace(queryParameters: {...code.queryParameters, 'h': '8.8.8.8,example.com'});
    await expectLater(phone.lan.join('$away'), throwsA(isA<SyncError>()));
    await expectLater(phone.lan.join('https://example.com'), throwsA(isA<SyncError>()));
    await expectLater(pc.lan.join('$code'), throwsA(isA<SyncError>()));
    expect([for (final a in ['192.168.1.4', '10.0.0.1', '172.20.1.1', '172.32.0.1', '11.1.1.1']) LanSync.isLocalAddress(a)],
        [true, true, true, false, false]);
  });

  test('nothing readable crosses the network, and strangers get nothing', () async {
    // A listener between the phone and the PC.
    final seen = BytesBuilder();
    final code = Uri.parse(await pc.lan.pairingCode());
    final tap = await ServerSocket.bind('127.0.0.1', 0);
    tap.listen((a) async {
      final b = await Socket.connect('127.0.0.1', int.parse(code.queryParameters['p']!));
      a.listen((d) {
        seen.add(d);
        b.add(d);
      }, onDone: b.destroy, onError: (Object _) => b.destroy());
      b.listen((d) {
        seen.add(d);
        a.add(d);
      }, onDone: a.destroy, onError: (Object _) => a.destroy());
    });
    await phone.lan.join('${code.replace(queryParameters: {...code.queryParameters, 'p': '${tap.port}'})}');
    await pc.store.add(textClip('very private words'));
    await until(() => phone.clips.length == 1);
    final all = latin1.decode(seen.toBytes());
    expect(all.contains('private') || all.contains('Phone') || all.contains('paired'), isFalse);
    await tap.close();

    // Someone who knows the device's number, but not its key.
    final s = await Socket.connect('127.0.0.1', int.parse(code.queryParameters['p']!));
    void frame(List<int> d) => s
      ..add((ByteData(4)..setUint32(0, d.length)).buffer.asUint8List())
      ..add(d);
    frame(utf8.encode(jsonEncode({'v': 1, 'id': pc.lan.devices.single.id, 'n': base64.encode(randomBytes(16))})));
    frame(randomBytes(80));
    final answer = await s.fold(BytesBuilder(), (b, d) => b..add(d));
    expect(answer.length, lessThan(60)); // Only the PC's random number.
    expect(pc.lan.devices.single.connected, isTrue);
  });

  /// Both people press Allow. Returns the numbers that both saw.
  Future<(String, String)> connect(Box from, Box to, {bool yes = true}) async {
    var seen = '';
    to.lan.onAsk = (a) {
      seen = a.number;
      yes ? a.allow() : a.refuse();
    };
    final place = (await from.lan.nearby()).singleWhere((p) => p.name == to.name);
    var mine = '';
    await from.lan.ask(place, (a) async {
      mine = a.number;
      return true;
    });
    return (mine, seen);
  }

  test('a phone finds the PC and joins after both allow it', () async {
    expect(await phone.lan.nearby(), isEmpty);
    await pc.lan.setFindable(true);
    final (a, b) = await connect(phone, pc);
    expect(a, matches(RegExp(r'^\d{3} \d{3}$')));
    expect(a, b);
    await pc.store.add(textClip('hello'));
    await until(() => phone.clips.length == 1);
    expect(await phone.lan.nearby(), isEmpty); // Already joined.

    await expectLater(connect(tablet, pc, yes: false), throwsA(isA<SyncError>()));
    expect(tablet.lan.devices, isEmpty);
    expect(pc.lan.devices.length, 1);
    pc.lan.onAsk = (_) => fail('asked again right after a refusal');
    final place = (await tablet.lan.nearby()).single;
    await expectLater(tablet.lan.ask(place, (_) async => true), throwsA(isA<SyncError>()));
  });

  test('nobody joins when the phone says no', () async {
    await pc.lan.setFindable(true);
    LanAsk? there;
    pc.lan.onAsk = (a) {
      there = a;
      a.allow();
    };
    final place = (await phone.lan.nearby()).single;
    await expectLater(
        phone.lan.ask(place, (_) async {
          await until(() => there != null);
          return false;
        }),
        throwsA(isA<SyncError>()));
    await there!.over.timeout(const Duration(seconds: 3));
    expect(pc.lan.devices, isEmpty);
  });

  test('someone in between makes the numbers differ', () async {
    await pc.lan.setFindable(true);
    final place = (await phone.lan.nearby()).single;
    // Talks to both sides with keys of its own, as a second phone and a second PC would.
    final evil = Box('Evil', false, await freePort());
    await evil.open();
    await evil.lan.setFindable(true);
    var atPc = '', atPhone = '';
    evil.lan.onAsk = (_) {};
    pc.lan.onAsk = (a) {
      atPc = a.number;
      a.refuse();
    };
    final port = Uri.parse(await evil.lan.pairingCode()).queryParameters['p']!;
    unawaited(phone.lan.ask((id: place.id, name: 'PC', host: '127.0.0.1', port: int.parse(port)), (a) async {
      atPhone = a.number;
      return false;
    }).then((_) {}, onError: (Object _) {}));
    await expectLater(tablet.lan.ask(place, (_) async => true), throwsA(isA<SyncError>()));
    await until(() => atPhone.isNotEmpty && atPc.isNotEmpty);
    expect(atPhone, isNot(atPc));
    evil.lan.close();
    evil.store.close();
  });

  test('disconnected stays disconnected until connected again, also after a restart', () async {
    await phone.lan.join(await pc.lan.pairingCode());
    await until(() => pc.lan.devices.single.connected);
    await phone.lan.setOff(phone.lan.devices.single, true);
    await until(() => !pc.lan.devices.single.connected);
    phone.lan.close();
    await phone.start();
    await pc.store.add(textClip('later'));
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(phone.clips, isEmpty);
    await phone.lan.setOff(phone.lan.devices.single, false);
    await until(() => phone.clips.length == 1);

    await pc.lan.setOff(pc.lan.devices.single, true); // From the other side.
    await until(() => phone.lan.devices.single.offThere);
    await pc.store.add(textClip('later still'));
    await pc.lan.setOff(pc.lan.devices.single, false);
    phone.lan.resume();
    await until(() => phone.clips.length == 2, 25);
  });

  test('a search reaches every PC, also right after another message', () async {
    final ports = [pc.port, await freePort()];
    final laptop = Box('Laptop', false, ports[1], ports), mobile = Box('Mobile', true, ports[0], ports);
    await laptop.open();
    await mobile.open();
    await pc.lan.setFindable(true);
    await laptop.lan.setFindable(true);
    for (var i = 0; i < 6; i++) {
      expect((await mobile.lan.nearby()).map((p) => p.name).toSet(), {'PC', 'Laptop'});
    }
    for (final b in [laptop, mobile]) {
      b.lan.close();
      b.store.close();
    }
  });

  test('two PCs and a phone: allowed once, connected directly, and one PC can be off', () async {
    final ports = [pc.port, await freePort()];
    final laptop = Box('Laptop', false, ports[1], ports);
    await laptop.open();
    final mobile = Box('Mobile', true, ports[0], ports);
    await mobile.open();
    await pc.lan.setFindable(true);
    await laptop.lan.setFindable(true);
    await connect(laptop, pc);
    await connect(mobile, pc);
    // The PC introduces the phone and the laptop, which nobody has to allow again.
    await until(() => mobile.lan.devices.length == 2 && mobile.lan.devices.every((d) => d.connected), 15);
    expect(laptop.lan.devices.map((d) => d.name).toSet(), {'PC', 'Mobile'});

    pc.lan.close();
    await until(() => !mobile.lan.devices.singleWhere((d) => d.name == 'PC').connected);
    await laptop.store.add(textClip('the PC is off'));
    await until(() => mobile.clips.length == 1);
    await mobile.store.add(textClip('and back'));
    await until(() => laptop.clips.length == 2);

    await pc.start();
    await pc.lan.setFindable(true);
    await until(() => pc.clips.length == 2, 25);
    await until(() => pc.lan.devices.length == 2 && pc.lan.devices.every((d) => d.connected), 25);

    // Removing the phone on the PC also ends what the PC introduced.
    await pc.lan.remove(pc.lan.devices.singleWhere((d) => d.name == 'Mobile'));
    await until(() => laptop.lan.devices.length == 1, 15);
    await until(() => !mobile.lan.devices.any((d) => d.connected), 15);
    await laptop.store.add(textClip('not for the phone'));
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(mobile.clips.length, 2);
    for (final b in [laptop, mobile]) {
      b.lan.close();
      b.store.close();
    }
  });
}
