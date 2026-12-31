import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:copyleaf/app_model.dart';
import 'package:copyleaf/core/store.dart';
import 'package:copyleaf/core/vault_crypto.dart';
import 'package:copyleaf/main.dart';
import 'package:copyleaf/platform/native.dart';
import 'package:copyleaf/sync/lan_sync.dart';
import 'package:copyleaf/ui/popups.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart' hide Clip, View;

/// Set SHOTS to a folder to save a picture of every screen.
final shots = Platform.environment['SHOTS'];
final _boundary = GlobalKey();

Future<void> settle(WidgetTester t) async {
  for (var i = 0; i < 4; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
    await t.pump(const Duration(milliseconds: 300));
  }
}

Future<void> shoot(WidgetTester t, String name) async {
  if (shots == null) return;
  await settle(t);
  await t.runAsync(() async {
    final i = await (_boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage(pixelRatio: 1.5);
    final d = await i.toByteData(format: ui.ImageByteFormat.png);
    await File('$shots/$name.png').writeAsBytes(d!.buffer.asUint8List());
  });
}

Future<AppModel> start(WidgetTester t, {required bool phone, bool dark = false, bool clips = true}) async {
  Native.isPhone = phone;
  Native.isWindows = !phone;
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = phone ? const Size(400, 860) : const Size(1280, 800);
  addTearDown(t.view.reset);
  final m = (await t.runAsync(() async {
    final s = await Store.open(':memory:', randomBytes(32), deviceName: phone ? 'Pixel' : 'Office PC', isPhone: phone);
    if (clips) {
      final pic = img.Image(width: 320, height: 160)..clear(img.ColorRgb8(180, 220, 210));
      for (final f in <Formats>[
        textClip('Thanks for your order. It ships on Monday and arrives in three to five days.'),
        textClip('git commit -m "Add cloud sync"'),
        {'png': img.encodePng(pic)},
        {'text': utf8.encode('Warm regards, the support team'), 'html': utf8.encode('<b>Warm regards</b>, the support team')},
        textClip('https://docs.flutter.dev/get-started'),
        textClip('Meeting moved to 3:30 pm, room 204. Bring the printed samples.'),
      ]) {
        await s.add(f);
      }
    }
    return AppModel(s, Directory.systemTemp.createTempSync('copyleaf'), {'theme': dark ? 'dark' : 'light'}, testNetwork: true);
  }))!;
  addTearDown(m.dispose);
  await t.pumpWidget(RepaintBoundary(key: _boundary, child: CopyleafApp(m)));
  await settle(t);
  return m;
}

void main() {
  setUpAll(() async {
    for (final (name, file) in [
      ('Instrument Sans', 'assets/fonts/InstrumentSans.ttf'),
      ('IBM Plex Mono', 'assets/fonts/IBMPlexMono-Regular.ttf'),
      ('MaterialIcons', '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf'),
    ]) {
      if (!File(file).existsSync()) continue;
      final data = File(file).readAsBytesSync();
      await (FontLoader(name)..addFont(Future.value(ByteData.sublistView(data)))).load();
    }
  });

  // On a Windows host the app calls the real channel, which has no other side in a test.
  setUp(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('copyleaf/native'), (call) async => call.method == 'writeClipboard' ? true : null));

  for (final dark in [false, true]) {
    final tone = dark ? 'dark' : 'light';
    testWidgets('PC window, $tone', (t) async {
      final m = await start(t, phone: false, dark: dark);
      expect(find.text('Last hour'), findsOneWidget);
      await shoot(t, 'pc-clips-$tone');
      await t.enterText(find.byType(TextField).first, 'git');
      await settle(t);
      expect(find.text('https://docs.flutter.dev/get-started'), findsNothing);
      await t.enterText(find.byType(TextField).first, '');
      await t.runAsync(() async {
        final f = await m.store.addFolder('Work');
        await m.store.add(textClip('Office door code'), folder: f);
      });
      await t.tap(find.text('Folders'));
      await settle(t);
      await t.tap(find.text('Work'));
      await settle(t);
      expect(find.text('Office door code'), findsWidgets);
      await shoot(t, 'pc-folders-$tone');
      await t.tap(find.text('Settings'));
      await settle(t);
      await shoot(t, 'pc-settings-$tone');
    });

    testWidgets('Phone screens, $tone', (t) async {
      await start(t, phone: true, dark: dark);
      expect(find.text('Save what you just copied'), findsOneWidget);
      await shoot(t, 'phone-clips-$tone');
      await t.tap(find.textContaining('Meeting moved'));
      await settle(t);
      expect(find.text('Copy'), findsOneWidget);
      await shoot(t, 'phone-sheet-$tone');
      await t.tap(find.text('All actions'));
      await settle(t);
      await shoot(t, 'phone-actions-$tone');
      await t.tapAt(const Offset(200, 20));
      await settle(t);
      await t.tap(find.text('Folders'));
      await settle(t);
      await shoot(t, 'phone-folders-$tone');
      await t.tap(find.text('Settings'));
      await settle(t);
      await t.tap(find.text('Set up'));
      await settle(t);
      await shoot(t, 'phone-sync-$tone');
      await t.ensureVisible(find.text('Connect').at(1));
      await t.tap(find.text('Connect').at(1));
      await settle(t);
      await shoot(t, 'phone-connect-$tone');
    });

    testWidgets('Paste menu, $tone', (t) async {
      final m = await start(t, phone: false, dark: dark);
      t.view.physicalSize = const Size(400, 540);
      m.surface = Surface.pasteMenu;
      // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
      m.notifyListeners();
      await settle(t);
      expect(find.byType(PasteMenu), findsOneWidget);
      await shoot(t, 'paste-menu-$tone');
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(t);
      expect(m.surface, Surface.main);
      expect(m.pasteStart(m.store.list(const HistoryView())), 2);
    });
  }

  testWidgets('An action adds a clip', (t) async {
    final m = await start(t, phone: false);
    await t.tap(find.text('Change case'));
    await settle(t);
    await shoot(t, 'pc-actions-light');
    await t.tap(find.text('UPPERCASE').first);
    await settle(t);
    expect(m.store.list(const HistoryView()).first.preview, startsWith('MEETING MOVED'));
  });

  testWidgets('The copy sound can be changed and turned off', (t) async {
    final m = await start(t, phone: false);
    expect(m.copySound, CopySound.leaf);
    await t.tap(find.text('Settings'));
    await settle(t);
    await t.tap(find.text('Leaf (default)'));
    await settle(t);
    expect(find.text('Choose a file…').hitTestable(), findsOneWidget);
    await shoot(t, 'pc-sound-light');
    await t.tap(find.text('Chime').last);
    await settle(t);
    expect(m.copySound, CopySound.chime);
    m.copySound = CopySound.off;
    await settle(t);
    expect(find.text('Off'), findsWidgets);
  });

  testWidgets('The PC shows a code, and lists who joined', (t) async {
    final m = await start(t, phone: false);
    // Starts to listen outside the test's own clock.
    await t.runAsync(m.lan.pairingCode);
    await t.tap(find.text('Set up sync'));
    await settle(t);
    await t.tap(find.text('Show code'));
    await settle(t);
    await shoot(t, 'pc-pairing-light');
    final phone = (await t.runAsync(() async {
      final code = await m.lan.pairingCode();
      final s = await Store.open(':memory:', randomBytes(32), deviceName: 'Pixel', isPhone: true);
      final lan = LanSync(s, (_) async {}, localOnly: true);
      await lan.join(code);
      return lan;
    }))!;
    await settle(t);
    expect(find.text('Connect with a code'), findsNothing); // The dialog closed.
    expect(find.text('Pixel'), findsOneWidget);
    expect(find.text('Connected, in real time'), findsOneWidget);
    await shoot(t, 'pc-devices-light');
    phone.close();
    m.lan.close();
    await settle(t);
  });

  testWidgets('A phone offers the PC that it found, and both show the number', (t) async {
    final m = await start(t, phone: true);
    final place = (id: 'a' * 32, name: 'Office PC', host: '127.0.0.1', port: 1);
    m.nearby = [place];
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    m.notifyListeners();
    await settle(t);
    expect(find.text('Office PC is nearby'), findsOneWidget);
    await shoot(t, 'phone-nearby-light');
    await t.tap(find.byTooltip('Set up sync'));
    await settle(t);
    expect(find.text('Found on this network'), findsOneWidget);
    await shoot(t, 'phone-found-light');
  });

  testWidgets('The PC asks before a phone joins', (t) async {
    final m = await start(t, phone: false);
    final (phone, done) = (await t.runAsync(() async {
      final s = await Store.open(':memory:', randomBytes(32), deviceName: 'Pixel', isPhone: true);
      final lan = LanSync(s, (_) async {}, localOnly: true);
      await m.lan.setFindable(true);
      final port = Uri.parse(await m.lan.pairingCode()).queryParameters['p']!;
      // ignore: unnecessary_cast
      return (lan, lan.ask((id: '', name: 'Office PC', host: '127.0.0.1', port: int.parse(port)), (_) async => true) as Future<LanDevice>);
    }))!;
    unawaited(done.then((_) {}, onError: (Object _) {})); // Its made-up id is refused at the end.
    await settle(t);
    expect(find.text('Connect Pixel?'), findsOneWidget);
    expect(find.textContaining(RegExp(r'^\d{3} \d{3}$')), findsOneWidget);
    await shoot(t, 'pc-ask-light');
    await t.tap(find.text('Allow'));
    await settle(t);
    expect(find.text('Connect Pixel?'), findsNothing);
    expect(m.lan.devices.single.name, 'Pixel');
    phone.close();
    m.lan.close();
    await settle(t);
  });

  testWidgets('A shortcut copies the window in front', (t) async {
    final m = await start(t, phone: false, clips: false);
    final pic = img.encodePng(img.Image(width: 30, height: 20));
    Object? copied;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('copyleaf/native'), (call) async {
      if (call.method == 'writeClipboard') copied = call.arguments;
      return switch (call.method) { 'captureWindow' => pic, 'writeClipboard' => true, _ => null };
    });
    expect(m.hotkeys.singleWhere((k) => k.id == Hotkey.window).label, 'Alt + S');
    Native.isWindows = true;
    await t.runAsync(m.captureWindow);
    await settle(t);
    expect(m.store.list(const HistoryView()).single.kind, ClipKind.image);
    if (Platform.isWindows) expect((copied! as Map)['png'], pic); // Elsewhere there is no clipboard for pictures.
  });

  test('Every sound in the list comes with the app', () {
    for (final s in CopySound.values.where((s) => s != CopySound.off && s != CopySound.own)) {
      final b = File('assets/sounds/${s.name}.wav').readAsBytesSync();
      expect(ascii.decode(b.sublist(0, 4)), 'RIFF');
    }
  });

  testWidgets('The pin button on the phone shows the new state', (t) async {
    final m = await start(t, phone: true);
    await t.tap(find.textContaining('Meeting moved'));
    await settle(t);
    await t.tap(find.byTooltip('Pin'));
    await settle(t);
    expect(m.store.list(const PinnedView()), hasLength(1));
    await t.tap(find.byTooltip('Unpin'));
    await settle(t);
    expect(m.store.list(const PinnedView()), isEmpty);
    expect(find.byTooltip('Pin'), findsOneWidget);
  });

  testWidgets('Search shows the details of a clip that it found', (t) async {
    await start(t, phone: false);
    await t.enterText(find.byType(TextField).first, 'git');
    await settle(t);
    expect(find.textContaining('git commit'), findsNWidgets(2));
    expect(find.textContaining('Meeting moved'), findsNothing);
  });

  testWidgets('The text editor saves', (t) async {
    final m = await start(t, phone: false);
    await t.tap(find.byIcon(Icons.edit_outlined));
    await settle(t);
    await t.enterText(find.byType(TextField).last, 'Changed text');
    await shoot(t, 'pc-editor-light');
    await t.tap(find.text('Save'));
    await settle(t);
    expect(m.store.list(const HistoryView()).map((c) => c.preview), contains('Changed text'));
  });

  testWidgets('The picture editor draws, crops and saves', (t) async {
    final m = await start(t, phone: false);
    final before = m.store.list(const HistoryView()).firstWhere((c) => c.kind == ClipKind.image);
    await t.tap(find.textContaining('Image').first);
    await settle(t);
    await t.tap(find.byIcon(Icons.edit_outlined));
    await settle(t);
    await t.dragFrom(const Offset(560, 380), const Offset(100, 40));
    await t.tap(find.byTooltip('Crop'));
    await t.pump();
    await t.dragFrom(const Offset(500, 340), const Offset(120, 60));
    await settle(t);
    await shoot(t, 'pc-picture-light');
    await t.tap(find.byType(BackButton));
    await settle(t);
    expect(find.text('Discard your changes?'), findsOneWidget);
    await t.tap(find.text('Cancel'));
    await settle(t);
    await t.tap(find.text('Save'));
    await settle(t);
    final f = (await t.runAsync(() => m.store.formats(before.id)))!;
    final out = img.decodePng(f['png']!)!;
    expect((out.width, out.height), (120, 60));
  });

  testWidgets('An empty app says what to do', (t) async {
    await start(t, phone: false, clips: false);
    expect(find.text('Copy something to start'), findsOneWidget);
    await shoot(t, 'pc-empty-light');
  });
}
