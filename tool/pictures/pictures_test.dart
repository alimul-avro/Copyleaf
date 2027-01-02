// Makes the pictures for the README and the website from the real interface, with sample clips:
//   SHOTS=build/pictures flutter test tool/pictures/pictures_test.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:copyleaf/app_model.dart';
import 'package:copyleaf/core/features.dart';
import 'package:copyleaf/core/store.dart';
import 'package:copyleaf/core/vault_crypto.dart';
import 'package:copyleaf/files/hub.dart';
import 'package:copyleaf/files/pane.dart';
import 'package:copyleaf/main.dart';
import 'package:copyleaf/platform/native.dart';
import 'package:copyleaf/sync/lan_sync.dart';
import 'package:copyleaf/ui/files/browser.dart';
import 'package:copyleaf/ui/files/storage.dart';
import 'package:copyleaf/ui/timeline.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Clip, View;

final shots = Platform.environment['SHOTS'] ?? 'build/pictures';
final _boundary = GlobalKey();
final poster = File('tool/pictures/poster.png').readAsBytesSync();
final desk = File('tool/pictures/desk.png').readAsBytesSync();

Future<void> settle(WidgetTester t, [int n = 5]) async {
  for (var i = 0; i < n; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
    await t.pump(const Duration(milliseconds: 300));
  }
}

Future<void> shoot(WidgetTester t, String name) async {
  await settle(t, 8);
  debugDisableShadows = false;
  void dirty(RenderObject o) {
    o.markNeedsPaint();
    o.visitChildren(dirty);
  }

  t.binding.rootElement!.renderObject!.visitChildren(dirty);
  await t.pump();
  await t.runAsync(() async {
    final i = await (_boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage(pixelRatio: 2);
    final d = await i.toByteData(format: ui.ImageByteFormat.png);
    File('$shots/$name.png')
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(d!.buffer.asUint8List());
  });
  debugDisableShadows = true;
}

Future<AppModel> start(WidgetTester t, {bool phone = false, bool dark = false, Map<String, Object?> answers = const {}}) async {
  // ignore: invalid_use_of_visible_for_testing_member
  ClipPicture.startOver();
  imageCache
    ..clear()
    ..clearLiveImages();
  Native.isPhone = phone;
  Native.isWindows = !phone;
  Native.supported = true;
  const channel = MethodChannel('copyleaf/native');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (c) async => c.method == 'writeClipboard' ? true : answers[c.method]);
  addTearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    Native.supported = false;
  });
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = phone ? const Size(400, 860) : const Size(1280, 800);
  addTearDown(t.view.reset);
  final m = (await t.runAsync(() async {
    final here = await Store.open(':memory:', randomBytes(32), deviceName: phone ? 'Pixel' : 'Office PC', isPhone: phone);
    final there = await Store.open(':memory:', randomBytes(32), deviceName: phone ? 'Office PC' : 'Pixel', isPhone: !phone);
    final snippets = await here.addFolder('Replies'), links = await here.addFolder('Research');
    final steps = await here.addFolder('Welcome email', isList: true);
    for (final (title, s) in [
      ('Order shipped', 'Thanks for your order. It ships on Monday and arrives in three to five days.'),
      ('Opening hours', 'We are open Monday to Friday, 9 am to 5 pm.'),
      ('Refund', 'Your refund is on its way. It can take up to five working days.'),
    ]) {
      await here.add(textClip(s), folder: snippets, title: title);
    }
    await here.add(textClip('https://docs.flutter.dev/get-started'), folder: links, title: 'Flutter guide');
    for (final (title, s) in [
      ('1. Greeting', 'Hello and welcome to the garden club!'),
      ('2. Date and place', 'Our next workshop is on Saturday, 10 am, at the north gate.'),
      ('3. Sign-off', 'See you there, the workshop team'),
    ]) {
      await here.add(textClip(s), folder: steps, title: title);
    }
    Future<void> add(bool other, Formats f, {bool pin = false}) async {
      final s = other ? there : here, id = await s.add(f);
      if (pin) await s.setPinned(id, true);
      if (other) await here.importRecord((await s.exportRecord('c$id'))!);
      await Future<void>.delayed(const Duration(milliseconds: 3));
    }

    await add(false, textClip('Total: 48.50 + 12.25 + 7.90'));
    await add(true, textClip('Pick up: 12 clay pots, tomato seeds, labels'));
    await add(false, {
      'text': utf8.encode('Warm regards, the workshop team'),
      'html': utf8.encode('<b>Warm regards</b>, the workshop team'),
    }, pin: true);
    if (!phone) {
      await add(false, {'files': utf8.encode('D:\\Garden\\Workshop plan.pdf')});
    }
    await add(false, textClip('git commit -m "Add the workshop page"'));
    await add(true, textClip('https://docs.flutter.dev/get-started'));
    await add(false, {'png': poster});
    await add(true, textClip('Meeting moved to 3:30 pm, room 204. Bring the printed samples.'));
    return AppModel(here, Directory.systemTemp.createTempSync('copyleaf'), {
      'theme': dark ? 'dark' : 'light',
      'shotFolder': 'D:\\Pictures\\Copyleaf',
      'recordingFolder': 'D:\\Videos\\Copyleaf',
    }, testNetwork: true);
  }))!;
  addTearDown(m.dispose);
  await t.pumpWidget(RepaintBoundary(key: _boundary, child: CopyleafApp(m)));
  await settle(t);
  return m;
}

void changed(AppModel m) {
  // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
  m.notifyListeners();
}

Future<void> tap(WidgetTester t, Finder f) async {
  await t.tap(f);
  await settle(t);
}

/// Waits for the file engine, which works in real time.
Future<void> until(WidgetTester t, bool Function() done) async {
  for (var i = 0; i < 100 && !done(); i++) {
    await settle(t, 1);
  }
  expect(done(), isTrue);
}

/// Sample files in a folder with a short path, because the pictures show it.
final garden = Directory(r'C:\Garden');
void plant() {
  if (garden.existsSync()) throw StateError('${garden.path} exists already');
  void file(String path, int size, int minutes) {
    final f = File('${garden.path}/$path')..parent.createSync(recursive: true);
    if (path.endsWith('.png')) {
      f.writeAsBytesSync(path.contains('desk') ? desk : poster);
    } else {
      f.openSync(mode: FileMode.write)
        ..truncateSync(size)
        ..closeSync();
    }
    f.setLastModifiedSync(DateTime(2026, 12, 30, 9, 15).add(Duration(minutes: minutes)));
  }

  const mb = 1 << 20;
  file('Videos/Planting day.mp4', 212 * mb, 10);
  file('Videos/Pruning roses.mp4', 96 * mb, 200);
  file('Photos/Spring/North gate.png', 0, 30);
  file('Photos/Spring/Tulips.jpg', 6 * mb, 31);
  file('Photos/Spring/Greenhouse.jpg', 5 * mb, 32);
  file('Photos/Summer/Tomatoes.jpg', 7 * mb, 900);
  file('Photos/Summer/Sunflowers.jpg', 31 * mb, 901);
  file('Plans/Workshop plan.pdf', 3 * mb, 1200);
  file('Plans/Beds and paths.pdf', 9 * mb, 1201);
  file('Music/Morning birds.mp3', 14 * mb, 1300);
  file('Poster.png', 0, 1400);
  file('Seed list.xlsx', 42 * 1024, 1500);
  file('Shopping.txt', 900, 1600);
  for (final (i, s) in ['10.05.09', '11.20.41', '14.02.33'].indexed) {
    file('Captures/Screenshot 2026-12-31 $s${i == 1 ? ' desk' : ''}.png', 0, 1700 + i);
  }
  file('Captures/Recording 2026-12-31 15.10.00.mp4', 18 * mb, 1800);
  file('Captures/Recording 2026-12-31 16.45.12.mp4', 7 * mb, 1900);
}

List<Root> sampleDrives(bool phone) => phone
    ? [Root('Downloads', '${garden.path}/Plans', usual: true), Root('Camera', '${garden.path}/Photos', usual: true), Root('Phone storage', garden.path, free: 61 << 30, total: 128 << 30)]
    : [Root('Documents', r'C:\Garden\Plans', usual: true), Root('Pictures', r'C:\Garden\Photos', usual: true), Root('Drive C:', r'C:\', free: 142 << 30, total: 476 << 30), Root('Archive (E:)', r'E:\', free: 610 << 30, total: 931 << 30)];

/// A connected device with the name [name].
Future<LanSync> connect(WidgetTester t, AppModel m, String name, {bool phone = true}) async => (await t.runAsync(() async {
      final code = await m.lan.pairingCode();
      final s = await Store.open(':memory:', randomBytes(32), deviceName: name, isPhone: phone);
      final lan = LanSync(s, (_) async {}, localOnly: true);
      await lan.join(code);
      return lan;
    }))!;

void main() {
  tearDown(() => FilesHub.sampleDrives = null);
  setUpAll(() async {
    for (final (name, file) in [
      ('Instrument Sans', 'assets/fonts/InstrumentSans.ttf'),
      ('IBM Plex Mono', 'assets/fonts/IBMPlexMono-Regular.ttf'),
      ('MaterialIcons', '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf'),
    ]) {
      final data = File(file).readAsBytesSync();
      await (FontLoader(name)..addFont(Future.value(ByteData.sublistView(data)))).load();
    }
  });

  for (final dark in [false, true]) {
    final tone = dark ? 'dark' : 'light';
    testWidgets('PC, $tone', (t) async {
      final m = await start(t, dark: dark);
      await shoot(t, 'history-$tone');
      m.surface = Surface.pasteMenu;
      t.view.physicalSize = const Size(400, 540);
      changed(m);
      await shoot(t, 'paste-menu-$tone');
    });
    testWidgets('Phone, $tone', (t) async {
      await start(t, phone: true, dark: dark);
      await shoot(t, 'phone-history-$tone');
      await tap(t, find.textContaining('Meeting moved'));
      await shoot(t, 'phone-clip-$tone');
    });
  }

  testWidgets('Search and folders', (t) async {
    await start(t);
    await t.enterText(find.byType(TextField).first, 'workshop');
    await shoot(t, 'search');
    await t.enterText(find.byType(TextField).first, '');
    await tap(t, find.text('Folders'));
    await tap(t, find.text('Replies'));
    await shoot(t, 'folders');
    await tap(t, find.text('Lists'));
    await tap(t, find.text('Welcome email'));
    await shoot(t, 'lists');
  });

  testWidgets('Actions and capture', (t) async {
    await start(t);
    await tap(t, find.text('All actions'));
    await shoot(t, 'actions');
    await t.tapAt(const Offset(20, 780));
    await settle(t);
    await tap(t, find.text('Capture'));
    await shoot(t, 'capture-menu');
  });

  testWidgets('Editors', (t) async {
    await start(t);
    await tap(t, find.byIcon(Icons.edit_outlined).last);
    await shoot(t, 'text-editor');
    await tap(t, find.byType(BackButton));
    await tap(t, find.textContaining('Image').first);
    await shoot(t, 'picture-clip');
    await tap(t, find.byIcon(Icons.edit_outlined).last);
    await settle(t);
    await tap(t, find.byTooltip('Arrow'));
    await t.dragFrom(const Offset(380, 560), const Offset(-80, -120));
    await settle(t);
    await tap(t, find.byTooltip('Box'));
    await t.dragFrom(const Offset(170, 215), const Offset(410, 215));
    await shoot(t, 'picture-editor');
  });

  for (final use in OverlayUse.values.take(3)) {
    testWidgets('Overlay, ${use.name}', (t) async {
      final m = await start(t);
      m.screenshot = desk;
      m.overlayFor = use;
      m.surface = Surface.capture;
      changed(m);
      await t.runAsync(() => precacheImage(MemoryImage(desk), _boundary.currentContext!));
      await settle(t);
      final (from, by) = switch (use) {
        OverlayUse.text => (const Offset(138, 430), const Offset(450, 142)),
        _ => (const Offset(110, 106), const Offset(700, 300)),
      };
      final g = await t.startGesture(from);
      await g.moveBy(by / 2);
      await g.moveBy(by / 2);
      if (use != OverlayUse.text) await g.up();
      await shoot(t, 'overlay-${use.name}');
      if (use == OverlayUse.text) await g.cancel();
    });
  }

  testWidgets('Settings', (t) async {
    final m = await start(t);
    await tap(t, find.text('Settings'));
    await tap(t, find.byIcon(Icons.info_outline).at(2));
    await shoot(t, 'tips');
    await t.tapAt(const Offset(500, 5));
    await settle(t);
    await tap(t, find.text('Leaf (default)'));
    await shoot(t, 'sounds');
    await t.tapAt(const Offset(20, 780));
    await settle(t);
    await t.scrollUntilVisible(find.text('After a screenshot'), 200, scrollable: find.byType(Scrollable).last);
    await Scrollable.ensureVisible(t.element(find.text('Screenshots and recordings')), alignment: 0.03);
    await settle(t);
    await shoot(t, 'presets');
    m.updateVersion = '0.4.1';
    m.updateStep = UpdateStep.ready;
    changed(m);
    await t.scrollUntilVisible(find.text('Update automatically'), 200, scrollable: find.byType(Scrollable).last);
    await shoot(t, 'updates');
  });

  testWidgets('Sync on the PC', (t) async {
    final m = await start(t);
    await t.runAsync(m.lan.pairingCode);
    await tap(t, find.text('Set up sync'));
    await tap(t, find.text('Show code'));
    await shoot(t, 'sync-code');
    final phone = (await t.runAsync(() async {
      final code = await m.lan.pairingCode();
      final s = await Store.open(':memory:', randomBytes(32), deviceName: 'Pixel', isPhone: true);
      final lan = LanSync(s, (_) async {}, localOnly: true);
      await lan.join(code);
      return lan;
    }))!;
    await settle(t);
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(seconds: 3));
    }
    await shoot(t, 'sync-devices');
    phone.close();
    m.lan.close();
    await settle(t);
  });

  testWidgets('The PC asks', (t) async {
    final m = await start(t);
    final phone = (await t.runAsync(() async {
      final s = await Store.open(':memory:', randomBytes(32), deviceName: 'Pixel', isPhone: true);
      final lan = LanSync(s, (_) async {}, localOnly: true);
      await m.lan.setFindable(true);
      final port = Uri.parse(await m.lan.pairingCode()).queryParameters['p']!;
      unawaited(
        lan
            .ask((id: '', name: 'Office PC', host: '127.0.0.1', port: int.parse(port)), (_) async => true)
            .then((_) {}, onError: (Object _) {}),
      );
      return lan;
    }))!;
    await shoot(t, 'sync-ask');
    await tap(t, find.text('Allow'));
    phone.close();
    m.lan.close();
    await settle(t);
  });

  testWidgets('More of the phone', (t) async {
    final m = await start(t, phone: true, answers: {'screenshots': true, 'copyWatch': false});
    m.nearby = [(id: 'a' * 32, name: 'Office PC', host: '127.0.0.1', port: 1)];
    changed(m);
    await shoot(t, 'phone-nearby');
    await tap(t, find.textContaining('Image').first);
    await shoot(t, 'phone-picture');
    await t.tapAt(const Offset(200, 20));
    await settle(t);
    await tap(t, find.byTooltip('Set up sync'));
    await shoot(t, 'phone-sync');
    await tap(t, find.byType(BackButton));
    await tap(t, find.text('Folders'));
    await shoot(t, 'phone-folders');
    await tap(t, find.text('Settings'));
    await t.scrollUntilVisible(find.text('Quick tile'), 200, scrollable: find.byType(Scrollable).last);
    await shoot(t, 'phone-settings');
  });

  testWidgets('Files on the PC', (t) async {
    plant();
    addTearDown(() => garden.deleteSync(recursive: true));
    FilesHub.sampleDrives = sampleDrives(false);
    final m = await start(t);
    final lan = await connect(t, m, 'Pixel');
    await tap(t, find.text('Files'));
    await until(t, () => find.byType(Browser).evaluate().isNotEmpty);
    Pane pane(int i) => t.widget<Browser>(find.byType(Browser).at(i)).pane;
    unawaited(pane(0).go((device: null, path: garden.path)));
    await until(t, () => pane(0).entries.length == 8 && pane(0).sizes.values.nonNulls.length == 5);
    await shoot(t, 'files');
    await tap(t, find.byTooltip('Two lists side by side'));
    unawaited(pane(1).go((device: null, path: '${garden.path}\\Photos\\Spring')));
    await until(t, () => pane(1).entries.length == 3);
    await shoot(t, 'files-two');
    await tap(t, find.byTooltip('One list').first);
    m.tabs = false;
    await settle(t);
    await tap(t, find.text('Storage'));
    final view = t.state<StorageViewState>(find.byType(StorageView));
    unawaited(view.start((device: null, path: garden.path)));
    await until(t, () => find.text('Videos').evaluate().isNotEmpty);
    await tap(t, find.byTooltip('Open').at(1));
    await until(t, () => find.text('Summer').evaluate().isNotEmpty);
    await shoot(t, 'storage');
    await tap(t, find.text('Sharing'));
    await tap(t, find.byType(Switch));
    await shoot(t, 'share-ask');
    await tap(t, find.text('Share all drives'));
    await until(t, () => m.on(Feature.sharing));
    await shoot(t, 'sharing');
    await t.runAsync(() => m.turn(Feature.files, false));
    lan.close();
    m.lan.close();
    await settle(t);
  });

  testWidgets('Captures and clean-up', (t) async {
    plant();
    addTearDown(() => garden.deleteSync(recursive: true));
    final m = await start(t);
    m
      ..set('shotFolder', r'C:\Garden\Captures')
      ..set('recordingFolder', r'C:\Garden\Captures');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'), (_) async => Directory.systemTemp.createTempSync('none').path);
    m.tabs = false;
    await tap(t, find.text('Capture'));
    await tap(t, find.text('See all captures'));
    await until(t, () => find.textContaining('18.0 MB').evaluate().isNotEmpty);
    await settle(t, 20);
    await shoot(t, 'captures');
    await tap(t, find.byType(BackButton));
    await tap(t, find.text('Settings'));
    await shoot(t, 'features');
    Finder row(String name) => find.ancestor(of: find.text(name), matching: find.byWidgetPredicate((w) => '${w.runtimeType}' == '_Row'));
    Future<void> to(String name) async {
      await t.scrollUntilVisible(find.text(name), 200, scrollable: find.byType(Scrollable).last);
      await Scrollable.ensureVisible(t.element(find.text(name)), alignment: 0.15);
      await settle(t);
    }

    await to('Speed and battery');
    await shoot(t, 'speed');
    await to('Shortcuts inside Copyleaf');
    await tap(t, find.descendant(of: row('Shortcuts inside Copyleaf'), matching: find.text('Change')));
    await shoot(t, 'keys');
    await tap(t, find.byType(BackButton));
    await to('Clean up');
    await tap(t, find.descendant(of: row('Clean up'), matching: find.text('Open')));
    await until(t, () => find.textContaining('Delete everything').evaluate().isNotEmpty);
    await tap(t, find.byType(Checkbox).first);
    await shoot(t, 'cleanup');
    await t.runAsync(() => m.turn(Feature.files, false));
    await settle(t);
  });

  testWidgets('Files on the phone', (t) async {
    plant();
    addTearDown(() => garden.deleteSync(recursive: true));
    FilesHub.sampleDrives = sampleDrives(true);
    final m = await start(t, phone: true, answers: {
      'filesAllowed': true,
      'volumes': [{'path': garden.path, 'name': 'Phone storage'}],
    });
    await tap(t, find.text('Files'));
    await until(t, () => find.text('Phone storage').evaluate().isNotEmpty);
    await shoot(t, 'phone-places');
    await tap(t, find.text('Phone storage'));
    await until(t, () => find.text('Videos').evaluate().isNotEmpty);
    await settle(t, 10);
    await shoot(t, 'phone-files');
    await t.runAsync(() => m.turn(Feature.files, false));
    await settle(t);
  });

  testWidgets('Rename a device', (t) async {
    await start(t);
    await tap(t, find.byTooltip('Rename this device').first);
    await shoot(t, 'rename');
  });
}