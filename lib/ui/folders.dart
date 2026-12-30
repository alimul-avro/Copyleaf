import 'package:material_ui/material_ui.dart' hide Clip, View;

import '../app_model.dart';
import '../core/store.dart';
import 'common.dart';
import 'theme.dart';

Future<String?> newFolder(BuildContext context, {required bool isList}) async {
  final name = await askText(context, isList ? 'New list' : 'New folder', hint: 'Name', ok: 'Create');
  if (name == null || !context.mounted) return null;
  final store = AppScope.read(context).store;
  String? id;
  await attempt(context, () async => id = await store.addFolder(name, isList: isList));
  return id;
}

Future<bool> unlockFolder(BuildContext context, Folder f) async {
  final pw = await askText(context, 'Unlock ${f.name}', hint: 'Password', ok: 'Unlock', secret: true);
  if (pw == null || !context.mounted) return false;
  final store = AppScope.read(context).store;
  return attempt(context, () => store.unlockFolder(f.id, pw));
}

/// The folders, or the lists.
class FolderList extends StatelessWidget {
  const FolderList({super.key, required this.lists, this.selected, required this.onOpen});
  final bool lists;
  final String? selected;
  final void Function(Folder) onOpen;

  @override
  Widget build(BuildContext context) {
    final model = AppScope.of(context), c = Leaf.of(context);
    final all = model.store.folders.where((f) => f.isList == lists).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 8, 8),
        child: Row(children: [
          Expanded(child: Text(lists ? 'Lists' : 'Folders', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700))),
          IconButton(
            tooltip: lists ? 'New list' : 'New folder',
            icon: const Icon(Icons.add),
            onPressed: () async {
              final id = await newFolder(context, isList: lists);
              final f = id == null ? null : model.store.folder(id);
              if (f != null) onOpen(f);
            },
          ),
        ]),
      ),
      if (all.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Text(
              lists
                  ? 'A list keeps clips in a set order, so you can paste them one after another.'
                  : 'Folders keep clips for good. The history limit never removes them.',
              style: TextStyle(color: c.muted)),
        ),
      Expanded(
        child: ListView(padding: const EdgeInsets.symmetric(horizontal: 8), children: [
          for (final f in all)
            Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: Material(
                color: f.id == selected ? c.selected : Colors.transparent,
                borderRadius: BorderRadius.circular(10),
                child: InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () async {
                    if (!f.locked || await unlockFolder(context, f)) onOpen(f);
                  },
                  child: Padding(
                    padding: const EdgeInsets.only(left: 10),
                    child: Row(spacing: 10, children: [
                      Icon(f.locked ? Icons.lock_outline : lists ? Icons.format_list_bulleted : Icons.folder_outlined,
                          size: 19, color: c.accent),
                      Expanded(child: Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis)),
                      if (!f.locked)
                        Text('${model.store.list(FolderView(f.id)).length}', style: TextStyle(fontSize: 12, color: c.muted)),
                      _menu(context, model, f),
                    ]),
                  ),
                ),
              ),
            ),
        ]),
      ),
    ]);
  }

  Widget _menu(BuildContext context, AppModel model, Folder f) {
    final store = model.store;
    return PopupMenuButton<Future<void> Function()>(
      tooltip: 'More for ${f.name}',
      icon: const Icon(Icons.more_horiz, size: 18),
      onSelected: (run) => attempt(context, run),
      itemBuilder: (_) => [
        if (f.locked)
          PopupMenuItem(value: () => unlockFolder(context, f), child: const Text('Unlock'))
        else ...[
          PopupMenuItem(
              value: () async {
                final s = await askText(context, 'Rename', value: f.name);
                if (s != null) await store.renameFolder(f.id, s);
              },
              child: const Text('Rename')),
          if (f.protected) ...[
            PopupMenuItem(value: () => store.lockFolder(f.id), child: const Text('Lock now')),
            PopupMenuItem(
                value: () async {
                  final s = await askText(context, 'Remove the password', hint: 'Current password', ok: 'Remove', secret: true);
                  if (s != null) await store.unprotectFolder(f.id, s);
                },
                child: const Text('Remove the password')),
          ] else
            PopupMenuItem(value: () => _protect(context, model, f), child: const Text('Protect with a password')),
        ],
        PopupMenuItem(
            value: () async {
              if (await confirm(context, 'Delete ${f.name}?', 'This deletes it and every clip in it, on all your devices.', 'Delete')) {
                store.deleteFolder(f.id);
              }
            },
            child: const Text('Delete')),
      ],
    );
  }

  Future<void> _protect(BuildContext context, AppModel model, Folder f) async {
    final a = await askText(context, 'Protect ${f.name}',
        hint: 'Password', ok: 'Next', secret: true, note: "If you forget this password, nobody can open these clips again.");
    if (a == null || a.isEmpty || !context.mounted) return;
    final b = await askText(context, 'Type the password again', hint: 'Password', ok: 'Protect', secret: true);
    if (b == null) return;
    if (a != b) return model.say("The passwords don't match");
    await model.store.protectFolder(f.id, a);
  }
}
