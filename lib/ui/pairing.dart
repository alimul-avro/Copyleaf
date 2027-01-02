import 'dart:async';

import 'package:material_ui/material_ui.dart' hide Clip, View;
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr/qr.dart';

import '../app_model.dart';
import '../core/store.dart' show textClip;
import '../platform/native.dart';
import '../sync/lan_sync.dart';
import 'common.dart';
import 'theme.dart';

/// Shows a code on this device for another one to scan.
Future<void> showPairingCode(BuildContext context) =>
    showDialog<void>(context: context, builder: (_) => const _PairingCode());

class _PairingCode extends StatefulWidget {
  const _PairingCode();
  @override
  State<_PairingCode> createState() => _PairingCodeState();
}

class _PairingCodeState extends State<_PairingCode> {
  late final AppModel _model = AppScope.read(context);
  late final Set<String> _before = {for (final d in _model.lan.devices) d.id};
  String? _code, _error;
  Timer? _renew;

  @override
  void initState() {
    super.initState();
    _before; // Reads the list now, before anyone joins.
    _model.addListener(_check);
    _make();
    // A little sooner than the code ends.
    _renew = Timer.periodic(const Duration(minutes: 4, seconds: 30), (_) => _make());
  }

  @override
  void dispose() {
    _renew?.cancel();
    _model.removeListener(_check);
    _model.lan.endPairing();
    super.dispose();
  }

  Future<void> _make() async {
    try {
      final c = await _model.lan.pairingCode();
      if (mounted) setState(() => _code = c);
    } on Exception catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  void _check() {
    final joined = _model.lan.devices.where((d) => !_before.contains(d.id)).firstOrNull;
    if (joined == null || !mounted) return;
    _model.removeListener(_check);
    Navigator.pop(context);
    _model.say('${joined.name} is connected');
  }

  @override
  Widget build(BuildContext context) {
    final code = _code;
    return AlertDialog(
      title: const Text('Connect with a code'),
      scrollable: true,
      content: SizedBox(
        width: 340,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 14, children: [
          const Text('On the phone, open Copyleaf, then Settings, Sync, and choose Scan a code.'),
          Center(
            child: SizedBox.square(
              dimension: 240,
              child: _error != null
                  ? Center(child: Text(_error!, textAlign: TextAlign.center))
                  : code == null
                      ? const Center(child: CircularProgressIndicator())
                      : Semantics(label: 'Pairing code', image: true, child: CustomPaint(painter: _QrPainter(code))),
            ),
          ),
          const Text('Both devices must be on the same Wi-Fi or network. If Windows asks about the firewall, choose Allow.'),
          if (code != null)
            TextButton.icon(
                onPressed: () async {
                  // This way Copyleaf doesn't save its own code as a clip.
                  await Native.writeClipboard(textClip(code));
                },
                icon: const Icon(Icons.copy, size: 17),
                label: const Text('Copy the code for another PC')),
        ]),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
    );
  }
}

class _QrPainter extends CustomPainter {
  _QrPainter(this.data) : _image = QrImage(QrCode(payload: QrPayload.fromString(data)));
  final String data;
  final QrImage _image;

  @override
  void paint(Canvas canvas, Size size) {
    // Dark on white in both themes, because many scanners can't read it the other way.
    canvas.drawRRect(RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(12)), Paint()..color = const Color(0xffffffff));
    final n = _image.moduleCount, cell = size.width / (n + 8);
    final ink = Paint()
      ..color = const Color(0xff0c211d)
      ..isAntiAlias = false;
    for (var y = 0; y < n; y++) {
      for (var x = 0; x < n; x++) {
        if (_image.isDark(y, x)) canvas.drawRect(Rect.fromLTWH((x + 4) * cell, (y + 4) * cell, cell + .3, cell + .3), ink);
      }
    }
  }

  @override
  bool shouldRepaint(_QrPainter old) => old.data != data;
}

/// Joins another device, with the camera on a phone and a pasted code on a PC.
Future<void> joinDevice(BuildContext context) async {
  final model = AppScope.read(context);
  var code = Native.isPhone
      ? await Navigator.of(context).push(MaterialPageRoute<String>(builder: (_) => const _Scanner()))
      : '';
  if (code == null || !context.mounted) return;
  if (code.isEmpty) {
    code = await askText(context, 'Join another PC',
        hint: 'copyleaf://pair…', ok: 'Join', note: 'On the other PC, open Sync, choose Show code, and copy the code.');
  }
  if (code == null || code.trim().isEmpty || !context.mounted) return;
  model.say('Connecting…');
  final ok = await attempt(context, () async => model.say('Connected to ${(await model.lan.join(code!)).name}'));
  if (ok) await Native.askNotifications();
}

/// Asks a PC that was found on the network. Both sides show the same number first.
Future<void> askToJoin(BuildContext context, LanPlace place) async {
  final model = AppScope.read(context);
  final ok = await attempt(context, () async {
    final d = await model.lan.ask(place, (ask) {
      final answer = Completer<bool>();
      if (!context.mounted) return Future.value(false);
      showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (_) => AskDialog(ask, onAnswer: (yes) => answer.isCompleted ? null : answer.complete(yes)));
      return answer.future;
    });
    model.say('Connected to ${d.label}');
  });
  if (ok) {
    model.nearby = [];
    await Native.askNotifications();
  }
}

/// Shows the number of a first connection. It closes by itself when the other side is done.
class AskDialog extends StatefulWidget {
  const AskDialog(this.ask, {super.key, required this.onAnswer});
  final LanAsk ask;
  final void Function(bool yes) onAnswer;
  @override
  State<AskDialog> createState() => _AskDialogState();
}

class _AskDialogState extends State<AskDialog> {
  bool _allowed = false;

  @override
  void initState() {
    super.initState();
    widget.ask.over.then((_) {
      widget.onAnswer(false); // Does nothing after an answer.
      if (!mounted) return;
      final route = ModalRoute.of(context);
      if (route != null && route.isActive) Navigator.of(context).removeRoute(route);
    });
  }

  @override
  Widget build(BuildContext context) {
    final name = widget.ask.name;
    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: Text('Connect $name?'),
        scrollable: true,
        content: SizedBox(
          width: 320,
          child: Column(mainAxisSize: MainAxisSize.min, spacing: 16, children: [
            Text(_allowed ? 'Now choose Allow on $name too.' : 'Choose Allow on both devices, but only if $name shows this same number.'),
            Text(widget.ask.number, style: mono.copyWith(fontSize: 34, fontWeight: FontWeight.w600)),
            if (_allowed) const LinearProgressIndicator() else const Text('They share all clips until you disconnect them.'),
          ]),
        ),
        actions: [
          TextButton(
              onPressed: () {
                widget.onAnswer(false);
                Navigator.pop(context);
              },
              child: Text(_allowed ? 'Cancel' : "Don't allow")),
          if (!_allowed)
            FilledButton(
                onPressed: () {
                  setState(() => _allowed = true);
                  widget.onAnswer(true);
                },
                child: const Text('Allow')),
        ],
      ),
    );
  }
}

/// Looks for PCs on this network for as long as it is on the screen.
class LookAround extends StatefulWidget {
  const LookAround({super.key, required this.builder});
  final Widget Function(BuildContext context, List<LanPlace> found) builder;
  @override
  State<LookAround> createState() => _LookAroundState();
}

class _LookAroundState extends State<LookAround> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    final m = AppScope.read(context);
    if (m.testNetwork) return;
    void look() {
      final s = WidgetsBinding.instance.lifecycleState;
      if (s == null || s == AppLifecycleState.resumed || !Native.isPhone) m.lookAround();
    }

    look();
    _timer = Timer.periodic(const Duration(seconds: 5), (_) => look());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, AppScope.of(context).nearby);
}

class _Scanner extends StatefulWidget {
  const _Scanner();
  @override
  State<_Scanner> createState() => _ScannerState();
}

class _ScannerState extends State<_Scanner> {
  final _camera = MobileScannerController(formats: const [BarcodeFormat.qrCode]);
  bool _found = false, _other = false;

  @override
  void dispose() {
    _camera.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Scan a code', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 20))),
        body: SafeArea(
          child: Column(children: [
            Expanded(
              child: MobileScanner(
                controller: _camera,
                onDetect: (c) {
                  final all = c.barcodes.map((b) => b.rawValue ?? '');
                  final code = all.where((s) => s.startsWith('copyleaf://pair')).firstOrNull;
                  if (code != null && !_found) {
                    _found = true;
                    Navigator.pop(context, code);
                  } else if (code == null && all.any((s) => s.isNotEmpty) && !_other) {
                    setState(() => _other = true);
                  }
                },
                errorBuilder: (_, e) => Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Text(
                        e.errorCode == MobileScannerErrorCode.permissionDenied
                            ? "Copyleaf can't use the camera. Allow it in the phone's settings for Copyleaf, or paste the code below."
                            : "The camera doesn't work here. Paste the code below.",
                        textAlign: TextAlign.center),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(20),
              child: Column(spacing: 10, children: [
                Text(
                    _other
                        ? "That isn't a Copyleaf code. Use the one from Sync, Show code."
                        : 'On the PC, open Copyleaf, then Settings, Sync, and choose Show code.',
                    textAlign: TextAlign.center),
                TextButton(onPressed: () => Navigator.pop(context, ''), child: const Text('Paste a code instead')),
              ]),
            ),
          ]),
        ),
      );
}
