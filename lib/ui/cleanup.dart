import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../app_model.dart';
import '../core/cleanup.dart';
import '../files/copier.dart' show sizeText;
import '../platform/native.dart';
import 'common.dart';
import 'files/file_actions.dart' show count;
import 'theme.dart';
import 'workspace.dart';

void openCleanUp(BuildContext context) =>
    unawaited(openPage(context, id: 'clean up', title: 'Clean up', icon: Icons.cleaning_services_outlined, page: (_) => const CleanUpPage()));

/// Shows what takes space, and deletes all or some of it at once.
class CleanUpPage extends StatefulWidget {
  const CleanUpPage({super.key});
  @override
  State<CleanUpPage> createState() => _CleanUpPageState();
}

class _CleanUpPageState extends State<CleanUpPage> {
  List<CleanItem>? _all;
  final _marked = <String>{};
  bool _allowed = true, _busy = false;
  late final AppLifecycleListener _life;

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(onResume: _look);
    _look(first: true);
  }

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  Future<void> _look({bool first = false}) async {
    final m = AppScope.read(context);
    final allowed = await Native.filesAllowed(), all = await findCleanable(m);
    if (!mounted) return;
    setState(() {
      _allowed = allowed;
      _all = all;
      // Nothing that the person made is marked before they choose it.
      if (first) _marked.addAll([for (final x in all) if (x.safe) x.name]);
      _marked.retainAll({for (final x in all) x.name});
    });
  }

  Future<void> _clean(List<CleanItem> what) async {
    final own = what.where((x) => !x.safe).toList(), size = what.fold(0, (n, x) => n + x.size);
    if (own.isNotEmpty &&
        !await confirm(context, 'Delete for good?', "${own.map((x) => '${x.name} (${x.count})').join(', ')}.\n\nThis can't be undone.", 'Delete')) {
      return;
    }
    if (!mounted) return;
    setState(() => _busy = true);
    final m = AppScope.read(context);
    await attempt(context, () async {
      var failed = 0;
      for (final x in what) {
        failed += await x.run();
      }
      m.say(failed == 0 ? 'Freed ${sizeText(size)}' : "${count(failed, 'item')} couldn't be deleted, because another program uses them");
    });
    await _look();
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final c = Leaf.of(context), all = _all, marked = [for (final x in all ?? const <CleanItem>[]) if (_marked.contains(x.name)) x];
    Widget group(String title, String note, List<CleanItem> some) => some.isEmpty
        ? const SizedBox()
        : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Padding(padding: const EdgeInsets.only(top: 20), child: Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700))),
            Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(note, style: TextStyle(color: c.muted))),
            Material(
              color: c.panel,
              borderRadius: BorderRadius.circular(12),
              clipBehavior: Clip.antiAlias,
              child: Column(children: [
                for (final x in some)
                  CheckboxListTile(
                      controlAffinity: ListTileControlAffinity.leading,
                      value: _marked.contains(x.name),
                      onChanged: _busy ? null : (v) => setState(() => v! ? _marked.add(x.name) : _marked.remove(x.name)),
                      title: Text(x.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text(x.note, style: TextStyle(fontSize: 13, color: c.muted)),
                      secondary: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
                        Text(sizeText(x.size), style: const TextStyle(fontWeight: FontWeight.w600)),
                        Text('${x.count}', style: TextStyle(fontSize: 12, color: c.muted)),
                      ])),
              ]),
            ),
          ]);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Clean up', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 20)),
        actions: [IconButton(tooltip: 'Look again', onPressed: _busy ? null : _look, icon: const Icon(Icons.refresh)), const SizedBox(width: 8)],
      ),
      body: SafeArea(
        child: all == null
            ? const Center(child: CircularProgressIndicator())
            : Column(children: [
                Expanded(
                  child: ListView(padding: const EdgeInsets.fromLTRB(20, 0, 20, 24), children: [
                    Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 640),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          if (all.isEmpty) const SizedBox(height: 280, child: Empty('Nothing to clean', 'Copyleaf takes almost no space now.')),
                          group('Safe to delete', 'Copyleaf makes these again when it needs them.', [for (final x in all) if (x.safe) x]),
                          group('Yours', 'Look at them first. These are deleted for good.', [for (final x in all) if (!x.safe) x]),
                          if (!_allowed) ...[
                            const SizedBox(height: 20),
                            Text('To find the screenshots and recordings of this phone, allow Copyleaf to manage files.', style: TextStyle(color: c.muted)),
                            Align(alignment: Alignment.centerLeft, child: TextButton(onPressed: () => attempt(context, Native.askFiles), child: const Text('Allow'))),
                          ],
                        ]),
                      ),
                    ),
                  ]),
                ),
                if (all.isNotEmpty)
                  Container(
                    width: double.infinity,
                    color: c.panel,
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                    child: Wrap(alignment: WrapAlignment.end, spacing: 10, runSpacing: 8, children: [
                      OutlinedButton(onPressed: _busy ? null : () => _clean(all), child: Text('Delete everything, ${sizeText(all.fold(0, (n, x) => n + x.size))}')),
                      FilledButton(
                          onPressed: _busy || marked.isEmpty ? null : () => _clean(marked),
                          child: Text(_busy ? 'Cleaning…' : 'Delete selected, ${sizeText(marked.fold(0, (n, x) => n + x.size))}')),
                    ]),
                  ),
              ]),
      ),
    );
  }
}
