import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide Clip;

import '../app_model.dart';
import '../core/store.dart';
import 'theme.dart';
import '../core/device_names.dart';

IconData kindIcon(Clip c) => switch (c.kind) {
      ClipKind.image => Icons.image_outlined,
      ClipKind.files => Icons.insert_drive_file_outlined,
      ClipKind.html || ClipKind.rtf => Icons.text_fields,
      ClipKind.text => Icons.notes,
    };

String kindName(ClipKind k) => switch (k) {
      ClipKind.image => 'Image',
      ClipKind.files => 'Files',
      ClipKind.html => 'HTML',
      ClipKind.rtf => 'Rich text',
      ClipKind.text => 'Plain text',
    };

String ago(int ms) {
  final then = DateTime.fromMillisecondsSinceEpoch(ms), d = DateTime.now().difference(then);
  if (d.inMinutes < 1) return 'just now';
  if (d.inHours < 1) return '${d.inMinutes} min ago';
  if (d.inHours < 24) return '${d.inHours} h ago';
  return dayName(then);
}

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
String dayName(DateTime t) {
  final now = DateTime.now();
  final days = DateTime.utc(now.year, now.month, now.day).difference(DateTime.utc(t.year, t.month, t.day)).inDays;
  if (days == 0) return 'Today';
  if (days == 1) return 'Yesterday';
  return '${_months[t.month - 1]} ${t.day}${t.year == now.year ? '' : ', ${t.year}'}';
}

String bytes(int n) => n < 1024
    ? '$n bytes'
    : n < 1024 * 1024
        ? '${(n / 1024).toStringAsFixed(1)} KB'
        : '${(n / 1024 / 1024).toStringAsFixed(1)} MB';

/// Shows the message of an error that a store or sync call throws.
Future<bool> attempt(BuildContext context, Future<void> Function() work) async {
  final model = AppScope.read(context);
  try {
    await work();
    return true;
  } on PlatformException catch (e) {
    model.say(e.message ?? "That didn't work");
    return false;
  } on Exception catch (e) {
    model.say('$e');
    return false;
  }
}

/// Asks for one line of text. Null when the person cancels.
Future<String?> askText(BuildContext context, String title,
        {String value = '', String ok = 'Save', String? hint, String? note, bool secret = false}) =>
    showDialog<String>(context: context, builder: (_) => _AskText(title, value, ok, hint, note, secret));

class _AskText extends StatefulWidget {
  const _AskText(this.title, this.value, this.ok, this.hint, this.note, this.secret);
  final String title, value, ok;
  final String? hint, note;
  final bool secret;
  @override
  State<_AskText> createState() => _AskTextState();
}

class _AskTextState extends State<_AskText> {
  late final _text = TextEditingController(text: widget.value)
    ..selection = TextSelection(baseOffset: 0, extentOffset: widget.value.length);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.title),
        content: SizedBox(
          width: 360,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, spacing: 12, children: [
            if (widget.note != null) Text(widget.note!),
            TextField(
              controller: _text,
              autofocus: true,
              obscureText: widget.secret,
              decoration: InputDecoration(hintText: widget.hint),
              onSubmitted: (v) => Navigator.pop(context, v),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, _text.text), child: Text(widget.ok)),
        ],
      );
}

/// Asks for a new name of a device.
Future<void> askDeviceName(BuildContext context, String shown) async {
  final m = AppScope.read(context);
  final own = shown == DeviceNames.of(m.store.deviceName);
  final s = await askText(context, 'Rename this device', value: shown, note: own ? 'Your connected devices see the new name too.' : 'This changes the name here. To change it everywhere, rename the device on the device itself.');
  if (s != null) await m.renameDevice(shown, s);
}

/// The keys that the person chose for something, at the moment of the press.
class Press extends ShortcutActivator {
  const Press(this.m, this.id);
  final AppModel m;
  final int id;
  @override
  bool accepts(KeyEvent event, HardwareKeyboard state) => m.keyOf(id).hits(event);
  @override
  String debugDescribeKeys() => m.keyOf(id).label;
}

Future<bool> confirm(BuildContext context, String title, String text, String ok) async =>
    await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(title: Text(title), content: SizedBox(width: 340, child: Text(text)), actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(autofocus: true, onPressed: () => Navigator.pop(c, true), child: Text(ok)),
      ]),
    ) ??
    false;

class Empty extends StatelessWidget {
  const Empty(this.title, this.text, {super.key, this.action});
  final String title, text;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 300),
            child: Column(mainAxisSize: MainAxisSize.min, spacing: 10, children: [
              const LeafMark(size: 48),
              Text(title, textAlign: TextAlign.center, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
              Text(text, textAlign: TextAlign.center, style: TextStyle(color: Leaf.of(context).muted)),
              ?action,
            ]),
          ),
        ),
      );
}
