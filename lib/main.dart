import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide Clip, View;

import 'app_model.dart';
import 'platform/native.dart';
import 'ui/actions.dart';
import 'ui/files/drag.dart';
import 'ui/home.dart';
import 'ui/popups.dart';
import 'ui/theme.dart';
import 'ui/translate.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(() async* {
    for (final (font, file) in const [('Instrument Sans', 'InstrumentSans-OFL.txt'), ('IBM Plex Mono', 'IBMPlexMono-OFL.txt')]) {
      yield LicenseEntryWithLineBreaks([font], await rootBundle.loadString('assets/fonts/$file'));
    }
    if (Native.isPhone) return;
    yield LicenseEntryWithLineBreaks(['Languages'], await rootBundle.loadString('assets/languages/LANGUAGES-LICENSES.txt'));
  });
  runApp(const Start());
}

/// Opens the store, and explains the problem if that fails.
class Start extends StatefulWidget {
  const Start({super.key});
  @override
  State<Start> createState() => _StartState();
}

class _StartState extends State<Start> {
  AppModel? _model;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _open();
  }

  Future<void> _open() async {
    setState(() => _error = null);
    try {
      final m = await AppModel.open();
      if (mounted) setState(() => _model = m);
    } catch (e, s) {
      debugPrint('$e\n$s');
      if (mounted) setState(() => _error = e);
    }
  }

  @override
  void dispose() {
    _model?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_model case final m?) return CopyleafApp(m);
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: leafTheme(Brightness.light),
      darkTheme: leafTheme(Brightness.dark),
      home: Scaffold(
        body: _error == null
            ? const Center(child: LeafMark(size: 64))
            : Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(mainAxisSize: MainAxisSize.min, spacing: 14, children: [
                      const LeafMark(size: 48),
                      const Text("Your clips can't be opened", style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
                      const Text('Nothing was deleted. Close other copies of Copyleaf and try again.', textAlign: TextAlign.center),
                      SelectableText('$_error', textAlign: TextAlign.center, style: mono),
                      FilledButton(onPressed: _open, child: const Text('Try again')),
                    ]),
                  ),
                ),
              ),
      ),
    );
  }
}

class CopyleafApp extends StatefulWidget {
  const CopyleafApp(this.model, {super.key});
  final AppModel model;
  @override
  State<CopyleafApp> createState() => _CopyleafAppState();
}

class _CopyleafAppState extends State<CopyleafApp> {
  final _snacks = GlobalKey<ScaffoldMessengerState>();
  late final StreamSubscription<String> _messages;
  late final AppLifecycleListener _life;
  bool? _dark;

  @override
  void initState() {
    super.initState();
    DropZone.listen();
    _messages = widget.model.messages.stream.listen((s) => _snacks.currentState
      ?..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(s), duration: const Duration(seconds: 3))));
    _life = AppLifecycleListener(onResume: widget.model.onResume, onPause: widget.model.onPause, onHide: widget.model.onHide, onShow: widget.model.onShow);
  }

  @override
  void dispose() {
    _messages.cancel();
    _life.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AppScope(
        model: widget.model,
        child: Builder(builder: (context) {
          final m = AppScope.of(context);
          return MaterialApp(
            title: 'Copyleaf',
            debugShowCheckedModeBanner: false,
            scaffoldMessengerKey: _snacks,
            theme: leafTheme(Brightness.light),
            darkTheme: leafTheme(Brightness.dark),
            themeMode: m.themeMode,
            themeAnimationDuration: Duration.zero,
            builder: (context, child) {
              final dark = Theme.of(context).brightness == Brightness.dark;
              if (dark != _dark) {
                _dark = dark;
                Native.setDark(dark);
              }
              // The popups cover the main screen, which keeps its state below them.
              final Widget? popup = switch (m.surface) {
                Surface.main => null,
                Surface.pasteMenu => const PasteMenu(),
                Surface.actions => Scaffold(body: ActionList(m.actionClip!, popup: true, onDone: m.closePopup)),
                Surface.translate => TranslatePopup(m.toTranslate, onDone: m.closePopup),
                Surface.capture => const CaptureOverlay(),
              };
              return Stack(fit: StackFit.expand, children: [
                Offstage(offstage: popup != null, child: TickerMode(enabled: popup == null, child: ExcludeFocus(excluding: popup != null, child: child!))),
                if (popup != null)
                  HeroControllerScope.none(
                      child: Navigator(
                          key: ValueKey(m.surface),
                          onGenerateRoute: (_) => PageRouteBuilder<void>(pageBuilder: (_, _, _) => popup))),
              ]);
            },
            home: const Home(),
          );
        }),
      );
}
