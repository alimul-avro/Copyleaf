import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:copyleaf/app_model.dart';
import 'package:copyleaf/core/device_names.dart';
import 'package:copyleaf/core/features.dart';
import 'package:copyleaf/core/save_files.dart';
import 'package:copyleaf/core/store.dart';
import 'package:copyleaf/core/vault_crypto.dart';
import 'package:copyleaf/lang/engine.dart';
import 'package:copyleaf/lang/languages.dart';
import 'package:copyleaf/lang/translator.dart';
import 'package:copyleaf/main.dart';
import 'package:copyleaf/platform/native.dart';
import 'package:copyleaf/sync/lan_sync.dart';
import 'package:copyleaf/ui/files/browser.dart';
import 'package:copyleaf/ui/files/storage.dart';
import 'package:copyleaf/ui/popups.dart';
import 'package:copyleaf/ui/timeline.dart';
import 'package:copyleaf/ui/settings.dart';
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

/// Stands in for the native library. Each test sets what it sees in a picture.
class FakeEngine extends LangEngine {
  List<ReadLine> lines = [];
  int reads = 0;
  @override
  Future<List<ReadLine>> read(String folder, String files, Pixels p) async {
    reads++;
    return lines;
  }

  @override
  Future<List<String>> translate(List<ModelPaths> models, List<String> texts) async => [for (final x in texts) 'translated ${models.length}: $x'];
}

class FakeTranslator extends Translator {
  FakeTranslator() : super(Languages(File('assets/languages/languages.json').readAsStringSync()), Directory.systemTemp, engine: FakeEngine());
  @override
  bool has(LangFile f) => true;
  @override
  Map<Language, int> get saved => {languages.bangla: 32000000};
  FakeEngine get fake => engine as FakeEngine;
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
    return AppModel(s, Directory.systemTemp.createTempSync('copyleaf'), {'theme': dark ? 'dark' : 'light'}, testNetwork: true)..testTranslator = FakeTranslator();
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
    await t.scrollUntilVisible(find.text('Leaf (default)'), 300, scrollable: find.byType(Scrollable).last);
    await t.ensureVisible(find.text('Leaf (default)'));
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

  /// Stands in for Windows. Returns the calls that the app makes.
  List<MethodCall> fakeWindows(Map<String, Object?> answers) {
    final calls = <MethodCall>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('copyleaf/native');
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return switch (call.method) { 'writeClipboard' => true, final n => answers[n] };
    });
    Native.isWindows = Native.supported = true;
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      Native.isWindows = Native.supported = false;
    });
    return calls;
  }

  testWidgets('Screenshots are copied, kept and saved as set', (t) async {
    final m = await start(t, phone: false, clips: false);
    final pic = img.encodePng(img.Image(width: 30, height: 20));
    final folder = Directory.systemTemp.createTempSync('shots');
    addTearDown(() => folder.deleteSync(recursive: true));
    final calls = fakeWindows({'captureWindow': pic, 'capture': {'png': pic}, 'pickFolder': folder.path});
    Object? copied() => (calls.lastWhere((c) => c.method == 'writeClipboard').arguments as Map)['png'];
    expect(m.hotkeys.singleWhere((k) => k.id == Hotkey.window).label, 'Alt + S');

    await t.runAsync(() => m.takeScreenshot(CaptureArea.window));
    expect(m.store.list(const HistoryView()).single.kind, ClipKind.image);
    expect(copied(), pic);

    m.store.clearHistory();
    calls.clear();
    m.afterShot = AfterShot.copy;
    await t.runAsync(() => m.takeScreenshot(CaptureArea.screen, fromApp: true));
    expect(copied(), pic);
    expect(m.store.list(const HistoryView()), isEmpty);
    expect(calls.map((c) => c.method), containsAllInOrder(['stepAside', 'capture', 'showMain']));

    m.afterShot = AfterShot.file;
    await t.runAsync(() async {
      await m.chooseShotFolder();
      await m.takeScreenshot(CaptureArea.window);
      await m.takeScreenshot(CaptureArea.window);
    });
    final files = folder.listSync();
    expect(files, hasLength(2));
    expect((files.first as File).readAsBytesSync(), pic);
    await settle(t);
  });

  testWidgets('A recording becomes a clip that can be saved elsewhere', (t) async {
    final m = await start(t, phone: false, clips: false);
    final folder = Directory.systemTemp.createTempSync('videos');
    addTearDown(() => folder.deleteSync(recursive: true));
    final calls = fakeWindows({'record': true, 'pickFolder': folder.path, 'pickSavePath': '${folder.path}/Mine.mp4'});
    late String path;
    await t.runAsync(() async {
      await m.chooseRecordingFolder();
      await m.record(CaptureArea.window);
      expect(m.recording, true);
      final what = calls.singleWhere((c) => c.method == 'record').arguments as Map;
      expect(what['kind'], 'window');
      path = what['path'] as String;
      File(path).writeAsStringSync('video');
      await m.record(CaptureArea.screen); // The second time stops it.
      expect(calls.last.method, 'stopRecording');
      await m.recorded({'path': path, 'saved': true, 'whole': true});
    });
    expect(m.recording, false);
    final clip = m.store.list(const HistoryView()).single;
    expect(clip.kind, ClipKind.files);
    await settle(t);
    expect(find.text('Save as…'), findsOneWidget);
    expect(find.text('Show in folder'), findsOneWidget);
    await shoot(t, 'pc-recording-light');
    await t.runAsync(() => m.saveAs(clip));
    expect(File('${folder.path}/Mine.mp4').readAsStringSync(), 'video');
  });

  testWidgets('Text from the screen is copied, with a bubble that can be turned off', (t) async {
    final m = await start(t, phone: false, clips: false);
    final pic = img.encodePng(img.Image(width: 1920, height: 1200));
    final calls = fakeWindows({
      'shotPng': pic,
      'capture': {'bmp': pic, 'left': 0, 'top': 0, 'width': 1920, 'height': 1200},
      'recognizeText': 'Room 204',
    });
    Iterable<MethodCall> bubbles() => calls.where((c) => c.method == 'notify');
    Future<void> mark() async {
      await t.runAsync(m.extractFromScreen);
      await settle(t);
      await t.dragFrom(const Offset(100, 100), const Offset(200, 50));
      await settle(t);
    }

    await mark();
    final area = calls.singleWhere((c) => c.method == 'shotPng').arguments as Map;
    expect(area['width'], closeTo(200 * t.view.devicePixelRatio, 45));
    expect(m.store.list(const HistoryView()).single.preview, 'Room 204');
    expect((calls.lastWhere((c) => c.method == 'writeClipboard').arguments as Map)['text'], utf8.encode('Room 204'));
    expect((bubbles().single.arguments as Map)['text'], 'Room 204');
    expect(m.surface, Surface.main);

    m.bubbles = false;
    calls.clear();
    await mark();
    expect(calls.any((c) => c.method == 'recognizeText'), true);
    expect(bubbles(), isEmpty);
  });

  testWidgets('A part of the screen is translated until it is closed', (t) async {
    final m = await start(t, phone: false, clips: false);
    final pic = img.encodePng(img.Image(width: 1920, height: 1200)), fake = (m.testTranslator! as FakeTranslator).fake;
    final answers = <String, Object?>{
      'capture': {'bmp': pic, 'left': -100, 'top': 0, 'width': 1920, 'height': 1200},
      'liveStart': true,
      'liveShot': {'width': 200, 'height': 50, 'bgra': Uint8List(200 * 50 * 4)},
    };
    final calls = fakeWindows(answers);
    Map<Object?, Object?> shown() => calls.lastWhere((c) => c.method == 'liveShow').arguments as Map<Object?, Object?>;
    List<String> buttons() => [for (final b in shown()['buttons']! as List) (b as List).first as String];
    fake.lines = [const ReadLine('আমি বাংলাদেশে থাকি', 90, Rect.fromLTWH(5, 6, 100, 20))];

    await t.runAsync(m.translateScreen);
    await settle(t);
    await t.dragFrom(const Offset(100, 100), const Offset(200, 50));
    await settle(t);
    expect(m.surface, Surface.main);
    expect((calls.singleWhere((c) => c.method == 'liveStart').arguments as Map)['left'], greaterThan(-100));
    expect(shown()['blocks'], [[5, 6, 100, 20, 20, false, 'translated 1: আমি বাংলাদেশে থাকি']]);
    expect(buttons(), ['Bangla', 'To English', 'Copy', 'Show original', 'Pause', 'Close']);

    // It follows the screen, and English becomes Bangla.
    fake.lines = [const ReadLine('Where is the station?', 90, Rect.fromLTWH(5, 6, 100, 20))];
    await t.pump(const Duration(seconds: 2));
    await settle(t);
    expect(buttons().take(2), ['English', 'To Bangla']);

    // Nothing is read again while the screen stays the same.
    answers['liveShot'] = null;
    final reads = fake.reads;
    await t.pump(const Duration(seconds: 2));
    await settle(t);
    expect(fake.reads, reads);

    await t.runAsync(() => m.live.pressed(2, 0));
    expect(m.store.list(const HistoryView()).single.preview, 'translated 1: Where is the station?');
    await t.runAsync(() => m.live.pressed(3, 0));
    expect(shown()['blocks'], isEmpty);

    // Another target, from its menu.
    answers['liveShot'] = {'width': 200, 'height': 50, 'bgra': Uint8List(200 * 50 * 4)};
    final menu = ((shown()['buttons']! as List)[1] as List).skip(2).toList();
    await t.runAsync(() => m.live.pressed(1, menu.indexOf('French, Français')));
    await t.pump(const Duration(seconds: 2));
    await settle(t);
    expect(buttons()[1], 'To French');
    expect(m.translateOther, 'fr');

    await t.runAsync(m.translateScreen); // The same shortcut closes it.
    expect(calls.last.method, 'liveStop');
    await t.pump(const Duration(seconds: 2));
  });

  testWidgets('A shortcut translates the selection of any app, or the latest clip', (t) async {
    final m = await start(t, phone: false, clips: false);
    final answers = <String, Object?>{'copySelection': true, 'readClipboard': textClip('Where is the station?')};
    final calls = fakeWindows(answers);
    await t.runAsync(m.translateAnything);
    await settle(t);
    expect(calls.any((c) => c.method == 'showPopup'), true);
    expect(find.text('translated 1: Where is the station?'), findsOneWidget);
    await shoot(t, 'pc-translate-popup');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t);
    expect(m.surface, Surface.main);

    // Nothing is selected, and the latest clip is a screenshot.
    answers['copySelection'] = false;
    (m.testTranslator! as FakeTranslator).fake.lines = [const ReadLine('আমি বাংলাদেশে থাকি', 90, Rect.fromLTWH(5, 6, 100, 20))];
    await t.runAsync(() async {
      await m.store.add({'png': img.encodePng(img.Image(width: 300, height: 90))});
      await m.translateAnything();
    });
    await settle(t);
    await settle(t);
    expect(find.text('translated 1: আমি বাংলাদেশে থাকি'), findsOneWidget);
    await t.tap(find.text('Copy'));
    await settle(t);
    expect(m.surface, Surface.main);
    expect(m.store.list(const HistoryView()).first.preview, 'translated 1: আমি বাংলাদেশে থাকি');
    await t.pump(const Duration(seconds: 4));
  });

  testWidgets('Translates a clip on a PC', (t) async {
    final m = await start(t, phone: false);
    await t.tap(find.textContaining('Meeting moved').first);
    await settle(t);
    await t.ensureVisible(find.text('Translate'));
    await t.tap(find.text('Translate'));
    await settle(t);
    expect(find.textContaining('translated 1: Meeting moved'), findsOneWidget);
    expect(find.text('English, found'), findsOneWidget);
    await shoot(t, 'pc-translate-light');
    await t.enterText(find.widgetWithText(TextField, 'Meeting moved to 3:30 pm, room 204. Bring the printed samples.').last, 'আমি বাংলাদেশে থাকি');
    await t.pump(const Duration(milliseconds: 500));
    await settle(t);
    expect(find.text('translated 1: আমি বাংলাদেশে থাকি'), findsOneWidget);
    await t.tap(find.text('Copy').last);
    await settle(t);
    expect(m.store.list(const HistoryView()).first.preview, 'translated 1: আমি বাংলাদেশে থাকি');
    expect(t.takeException(), isNull);
    await t.pump(const Duration(seconds: 4));
  });

  testWidgets('The phone reads a picture, but has no translation of its own', (t) async {
    final m = await start(t, phone: true, clips: false);
    fakeWindows({'recognizeText': 'Room 204'});
    Native.isWindows = false;
    await t.runAsync(() => m.store.add({'png': img.encodePng(img.Image(width: 300, height: 90))}));
    await settle(t);
    await t.tap(find.textContaining('Image').first);
    await settle(t);
    expect(find.text('Translate'), findsNothing);
    await t.tap(find.text('Extract text'));
    await settle(t);
    expect(m.store.list(const HistoryView()).first.preview, 'Room 204');
    await t.pump(const Duration(seconds: 4));
    await t.tap(find.text('Settings'));
    await settle(t);
    expect(find.text('Translation and text in pictures', skipOffstage: false), findsNothing);
  });

  testWidgets('Every setting has a tip', (t) async {
    final m = await start(t, phone: false);
    expect([for (final k in m.hotkeys) if (settingTips[k.name] == null) k.name], isEmpty);
    await t.tap(find.text('Settings'));
    await settle(t);
    await shoot(t, 'pc-settings-light');
    final theme = find.byWidgetPredicate((w) => w is Tip && w.about == 'Theme');
    await t.ensureVisible(theme);
    await settle(t);
    await t.tap(theme);
    await settle(t);
    expect(find.textContaining('Light or dark colors'), findsOneWidget);
    await shoot(t, 'pc-tip-light');
    await t.tapAt(const Offset(500, 5));
    await settle(t);
    // Every button and switch on both pages belongs to a row with a tip.
    for (final page in ['settings', 'sync']) {
      if (page == 'sync') {
        await t.ensureVisible(find.text('Set up').first);
        await settle(t);
        await t.tap(find.text('Set up').first);
        await settle(t);
      }
      final list = t.widget<ListView>(find.byType(ListView).last);
      expect(list, isNotNull);
      final rows = find.byWidgetPredicate((w) => '${w.runtimeType}' == '_Row', skipOffstage: false);
      final tips = find.byWidgetPredicate((w) => '${w.runtimeType}' == 'Tip', skipOffstage: false);
      expect(rows.evaluate().length, greaterThan(8));
      expect(tips.evaluate().length, rows.evaluate().length);
    }
  });

  /// Waits for the engine, which works in real time.
  Future<void> until(WidgetTester t, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await settle(t);
    }
    expect(done(), isTrue);
  }

  Directory someFiles() {
    final d = Directory.systemTemp.createTempSync('files');
    Directory('${d.path}/Holiday/Beach').createSync(recursive: true);
    Directory('${d.path}/Work').createSync();
    File('${d.path}/Holiday/Beach/sea.mp4').writeAsBytesSync(Uint8List(3 << 20));
    File('${d.path}/Holiday/photo.png').writeAsBytesSync(img.encodePng(img.Image(width: 300, height: 200)..clear(img.ColorRgb8(90, 160, 210))));
    File('${d.path}/Work/report.pdf').writeAsBytesSync(Uint8List(700 << 10));
    File('${d.path}/notes.txt').writeAsStringSync('Buy milk');
    return Directory(d.resolveSymbolicLinksSync());
  }

  testWidgets('Files on a PC: lists, tabs, renaming and the bin', (t) async {
    final d = someFiles();
    final m = await start(t, phone: false);
    await t.tap(find.text('Files'));
    await until(t, () => find.byType(Browser).evaluate().isNotEmpty);
    final pane = t.widget<Browser>(find.byType(Browser)).pane;
    unawaited(pane.go((device: null, path: d.path)));
    await until(t, () => pane.entries.length == 3 && pane.sizes.values.nonNulls.length == 2);
    expect(pane.entries.map((e) => e.name), ['Holiday', 'Work', 'notes.txt']);
    expect(find.text('3.0 MB'), findsOneWidget);
    await shoot(t, 'pc-files-light');
    await t.tap(find.text('notes.txt'));
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.f2);
    await settle(t);
    await t.enterText(find.byType(TextField).last, 'list.txt');
    await t.tap(find.text('Rename').last);
    await until(t, () => File('${d.path}/list.txt').existsSync() && pane.selected.contains('list.txt'));
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await until(t, () => find.text('Buy milk').evaluate().isNotEmpty);
    expect(m.work.tabs.single.title.value, 'list.txt');
    await shoot(t, 'pc-tab-light');
    await t.tap(find.byTooltip('Close this tab'));
    await settle(t);
    expect(m.work.tabs, isEmpty);
    await t.tap(find.text('list.txt'));
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.delete);
    await settle(t);
    await t.tap(find.text('Delete').last);
    await until(t, () => !File('${d.path}/list.txt').existsSync() && pane.entries.length == 2);
    await t.runAsync(() => m.turn(Feature.files, false));
    await settle(t);
    expect(find.text('Files'), findsNothing);
    expect(m.files.running, isFalse);
    await t.runAsync(() => d.delete(recursive: true));
  });

  testWidgets('The storage tree shows the largest first and follows changes', (t) async {
    final d = someFiles();
    final m = await start(t, phone: false);
    m.tabs = false;
    await t.tap(find.text('Files'));
    await until(t, () => find.text('Storage').evaluate().isNotEmpty);
    await t.ensureVisible(find.text('Storage'));
    await t.tap(find.text('Storage'));
    await settle(t);
    final view = t.state<StorageViewState>(find.byType(StorageView));
    unawaited(view.start((device: null, path: d.path)));
    await until(t, () => find.text('Holiday').evaluate().isNotEmpty);
    expect(t.getTopLeft(find.text('Holiday')).dy, lessThan(t.getTopLeft(find.text('Work')).dy));
    await t.tap(find.byTooltip('Open').first);
    await until(t, () => find.text('Beach').evaluate().isNotEmpty);
    await shoot(t, 'pc-storage-light');
    await t.tap(find.text('Beach'));
    await t.pump();
    await t.tap(find.widgetWithText(FilledButton, 'Delete'));
    await settle(t);
    await t.tap(find.text('Delete').last);
    await until(t, () => find.text('Beach').evaluate().isEmpty);
    // Work is the largest now.
    await until(t, () => t.getTopLeft(find.text('Holiday')).dy > t.getTopLeft(find.text('Work')).dy);
    await t.runAsync(() => m.turn(Feature.files, false));
    await settle(t);
    await t.runAsync(() => d.delete(recursive: true));
  });

  testWidgets('Files that another program drops are copied to the folder under the mouse', (t) async {
    final d = someFiles(), from = Directory.systemTemp.createTempSync('from');
    File('${from.path}/new.txt').writeAsStringSync('dropped');
    final m = await start(t, phone: false);
    await t.tap(find.text('Files'));
    await until(t, () => find.byType(Browser).evaluate().isNotEmpty);
    final pane = t.widget<Browser>(find.byType(Browser)).pane;
    unawaited(pane.go((device: null, path: d.path)));
    await until(t, () => pane.entries.length == 3);
    final at = t.getCenter(find.text('Work'));
    Map<String, Object> event(String kind) => {'kind': kind, 'x': at.dx.round(), 'y': at.dy.round(), 'shift': false, 'paths': kind == 'drop' ? '${from.path}\\new.txt' : ''};
    unawaited(Native.onDrag!(event('over')));
    await settle(t);
    unawaited(Native.onDrag!(event('drop')));
    await until(t, () => File('${d.path}/Work/new.txt').existsSync());
    expect(File('${from.path}/new.txt').existsSync(), isTrue);
    await until(t, () => m.files.jobs.value.every((j) => j.over));
    await t.runAsync(() => m.turn(Feature.files, false));
    await settle(t);
    await t.runAsync(() => d.delete(recursive: true));
    await t.runAsync(() => from.delete(recursive: true));
  }, skip: !Platform.isWindows);

  for (final phone in [false, true]) {
    testWidgets('Clips of several devices are below their names, on a ${phone ? 'phone' : 'PC'}', (t) async {
      final m = await start(t, phone: phone), own = m.store.deviceName;
      expect(find.byTooltip('Rename this device'), findsNothing);
      await t.runAsync(() async {
        m.store.deviceName = 'SM-A556E';
        await m.store.add(textClip('From the other phone'));
        m.store.deviceName = own;
      });
      await settle(t);
      expect(find.byTooltip('Rename this device'), findsNWidgets(2));
      expect(find.text('SM-A556E'), findsOneWidget);
      expect(find.text('Show all from $own'), findsOneWidget);
      await t.tap(find.byTooltip('Rename this device').first);
      await settle(t);
      await t.enterText(find.byType(TextField).last, 'My phone');
      await t.tap(find.text('OK').evaluate().isEmpty ? find.byType(FilledButton).last : find.text('OK'));
      await settle(t);
      expect(find.text('My phone'), findsOneWidget);
      expect(find.text('SM-A556E'), findsNothing);
      await shoot(t, '${phone ? 'phone' : 'pc'}-groups-light');
      // Its own new name belongs to the same device, and the name that was chosen here stays.
      DeviceNames.arrived('SM-A556E', 'Galaxy');
      expect(DeviceNames.of('Galaxy'), 'My phone');
      await t.tap(find.text('My phone'));
      await settle(t);
      expect(find.descendant(of: find.byType(TimelineRow), matching: find.text('From the other phone')), findsNothing);
      await t.runAsync(() => m.renameDevice(own, 'Mine'));
      await settle(t);
      expect(m.store.deviceName, 'Mine');
      expect(find.text('Mine'), findsOneWidget);
      m.groupDevices = false;
      await settle(t);
      expect(find.byTooltip('Rename this device'), findsNothing);
      await t.runAsync(() => m.turn(Feature.connect, false));
    });
  }

  testWidgets('Shortcuts inside Copyleaf can be changed', (t) async {
    final d = someFiles(), m = await start(t, phone: false);
    expect([for (final g in Hotkey.inside.values) ...g].where((a) => m.usedBy(a) != null).map((a) => a.name), isEmpty);
    await t.tap(find.text('Settings'));
    await settle(t);
    await t.scrollUntilVisible(find.text('Shortcuts inside Copyleaf'), 300, scrollable: find.byType(Scrollable).last);
    await t.ensureVisible(find.text('Shortcuts inside Copyleaf'));
    await settle(t);
    await t.tap(find.descendant(of: find.ancestor(of: find.text('Shortcuts inside Copyleaf'), matching: find.byWidgetPredicate((w) => '${w.runtimeType}' == '_Row')), matching: find.text('Change')));
    await settle(t);
    await shoot(t, 'pc-keys-light');
    await t.scrollUntilVisible(find.text('F2'), 200, scrollable: find.byType(Scrollable).last);
    await t.ensureVisible(find.text('F2'));
    await settle(t);
    await t.tap(find.text('F2'));
    await settle(t);
    // These keys already refresh the list.
    await t.sendKeyEvent(LogicalKeyboardKey.f5);
    await settle(t);
    expect(find.textContaining('uses these keys'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.f6);
    await settle(t);
    await t.tap(find.text('Save'));
    await settle(t);
    expect(m.keyOf(Hotkey.rename).label, 'F6');
    m.work.close(m.work.current!);
    await settle(t);
    await t.tap(find.text('Files').first);
    await until(t, () => find.byType(Browser).evaluate().isNotEmpty);
    final pane = t.widget<Browser>(find.byType(Browser)).pane;
    unawaited(pane.go((device: null, path: d.path)));
    await until(t, () => pane.entries.length == 3);
    expect(find.byTooltip('Rename (F6)'), findsOneWidget);
    await t.tap(find.text('notes.txt'));
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.f2);
    await settle(t);
    expect(find.byType(AlertDialog), findsNothing);
    await t.sendKeyEvent(LogicalKeyboardKey.f6);
    await settle(t);
    expect(find.byType(AlertDialog), findsOneWidget);
    await t.tap(find.text('Cancel'));
    await settle(t);
    await t.runAsync(() => m.turn(Feature.files, false));
    await settle(t);
    await t.runAsync(() => d.delete(recursive: true));
  });

  for (final phone in [false, true]) {
    testWidgets('Sharing a ${phone ? 'phone' : 'PC'} opens everything, or only what is picked', (t) async {
      final m = await start(t, phone: phone);
      expect(m.on(Feature.sharing), isFalse);
      await t.tap(find.text('Files'));
      await until(t, () => find.text('Sharing').evaluate().isNotEmpty);
      await t.ensureVisible(find.text('Sharing'));
      await t.tap(find.text('Sharing'));
      await settle(t);
      expect(find.text('Only what I choose'), findsNothing);
      await t.tap(find.byType(Switch));
      await settle(t);
      await shoot(t, '${phone ? 'phone' : 'pc'}-share-ask-light');
      await t.tap(find.text('Cancel'));
      await settle(t);
      expect(m.on(Feature.sharing), isFalse);
      await t.tap(find.byType(Switch));
      await settle(t);
      await t.tap(find.text(phone ? 'Share all storage' : 'Share all drives'));
      await until(t, () => m.on(Feature.sharing));
      await settle(t);
      expect(m.files.shareAll, isTrue);
      expect(m.files.access('any'), isFalse);
      if (!phone) expect(m.files.openDrives, isNotEmpty);
      await shoot(t, '${phone ? 'phone' : 'pc'}-sharing-light');
      await t.tap(find.text('Only what I choose'));
      await settle(t);
      expect(m.files.shareAll, isFalse);
      expect(find.text('Add a folder'), findsOneWidget);
      if (!phone) {
        await until(t, () => find.byType(FilterChip).evaluate().isNotEmpty);
        await t.tap(find.byType(FilterChip).first);
        await settle(t);
        expect(m.files.shares.single.whole, isTrue);
        await shoot(t, 'pc-sharing-pick-light');
      }
      await t.runAsync(() => m.turn(Feature.files, false));
      await settle(t);
    });
  }

  testWidgets('Files on a phone', (t) async {
    final m = await start(t, phone: true);
    await t.tap(find.text('Files'));
    await settle(t);
    await shoot(t, 'phone-files-light');
    expect(find.text('Transfers'), findsOneWidget);
    await t.tap(find.text('Settings'));
    await settle(t);
    await shoot(t, 'phone-settings-light');
    await t.runAsync(() => m.turn(Feature.files, false));
    await settle(t);
    expect(find.text('Files'), findsNothing);
  });

  testWidgets('Clean up asks before it deletes what the person made', (t) async {
    final m = await start(t, phone: false), shots = Directory.systemTemp.createTempSync('shots');
    m
      ..set('shotFolder', shots.path)
      ..set('recordingFolder', shots.path);
    final own = File('${shots.path}/Screenshot 2026-12-31 10.05.09.png')..writeAsBytesSync(img.encodePng(img.Image(width: 20, height: 20)));
    final other = File('${shots.path}/Screenshot of my cat.png')..writeAsStringSync('x');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (_) async => shots.path);
    await t.tap(find.text('Settings'));
    await settle(t);
    await shoot(t, 'pc-features-light');
    await t.scrollUntilVisible(find.text('Clean up'), 300, scrollable: find.byType(Scrollable).last);
    await t.ensureVisible(find.text('Clean up'));
    await settle(t);
    await t.tap(find.descendant(of: find.ancestor(of: find.text('Clean up'), matching: find.byWidgetPredicate((w) => '${w.runtimeType}' == '_Row')), matching: find.text('Open')));
    await until(t, () => find.textContaining('Delete everything').evaluate().isNotEmpty);
    await shoot(t, 'pc-cleanup-light');
    await t.tap(find.textContaining('Delete everything'));
    await settle(t);
    expect(own.existsSync(), isTrue);
    await t.tap(find.text('Delete').last);
    await until(t, () => !own.existsSync());
    expect(other.existsSync(), isTrue);
    await t.runAsync(() => m.turn(Feature.files, false));
    await settle(t);
    await t.runAsync(() => shots.delete(recursive: true));
  });

  testWidgets('What is off has no shortcut and no button', (t) async {
    final m = await start(t, phone: false);
    expect(m.activeHotkeys.length, m.hotkeys.length);
    await t.runAsync(() async {
      for (final f in [Feature.screenshots, Feature.recording, Feature.translation, Feature.extract]) {
        await m.turn(f, false);
      }
    });
    await settle(t);
    expect(m.activeHotkeys.map((k) => k.id), [Hotkey.pasteMenu, Hotkey.actions, Hotkey.edit]);
    await t.tap(find.text('Capture'));
    await settle(t);
    expect(find.text('Record video'), findsNothing);
    expect(find.text('See all captures'), findsOneWidget);
    await t.runAsync(() => m.turn(Feature.sharing, true));
    await t.runAsync(() => m.turn(Feature.connect, false));
    expect(m.on(Feature.sharing), isFalse);
    expect(m.chosen(Feature.sharing), isTrue);
  });

  testWidgets('The capture menu has every choice', (t) async {
    final m = await start(t, phone: false);
    await t.tap(find.text('Capture'));
    await settle(t);
    for (final s in ['Area', 'Active window', 'Full screen']) {
      expect(find.text(s), findsNWidgets(2));
    }
    expect(find.text('Alt + S'), findsOneWidget);
    await shoot(t, 'pc-capture-light');
    await t.tap(find.text('Capture'));
    await settle(t);
    await t.tap(find.text('Settings'));
    await settle(t);
    await t.scrollUntilVisible(find.text('Folder for recordings'), 200, scrollable: find.byType(Scrollable).last);
    await settle(t);
    await shoot(t, 'pc-presets-light');
    expect(m.afterShot, AfterShot.keep);
  });

  test('Clips are saved in their own kind of file', () async {
    final png = img.encodePng(img.Image(width: 4, height: 4, numChannels: 4));
    expect(saveTypes({'png': png}).map((x) => x.ending), ['png', 'jpg']);
    expect(await contentsAs({'png': png}, 'png'), png);
    final jpg = img.decodeJpg(Uint8List.fromList(await contentsAs({'png': png}, 'jpg')))!;
    expect(jpg.getPixel(1, 1).r, greaterThan(250));
    final web = {'text': utf8.encode('Hé'), 'html': utf8.encode('<b>Hé</b>')};
    expect(saveTypes(web).map((x) => x.ending), ['txt', 'html']);
    expect(utf8.decode(await contentsAs(web, 'txt')), 'Hé');
    expect(utf8.decode(await contentsAs(web, 'html')), contains('<b>Hé</b>'));
    expect(fileNameFrom('a/b: c?'), 'a b  c');
    expect(fileNameFrom('con'), 'Clip');

    final d = Directory.systemTemp.createTempSync('copy');
    File('${d.path}/a.txt').writeAsStringSync('1');
    Directory('${d.path}/in/deep').createSync(recursive: true);
    File('${d.path}/in/deep/b.txt').writeAsStringSync('2');
    await copyInto(['${d.path}/a.txt', '${d.path}/in'], '${d.path}/out');
    await copyInto(['${d.path}/a.txt'], '${d.path}/out');
    expect(File('${d.path}/out/a 2.txt').readAsStringSync(), '1');
    expect(File('${d.path}/out/in/deep/b.txt').readAsStringSync(), '2');
    await expectLater(copyInto(['${d.path}/in'], '${d.path}/in/deep'), throwsA(isA<StoreError>()));
    d.deleteSync(recursive: true);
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
