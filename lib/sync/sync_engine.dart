import 'dart:convert';
import 'dart:typed_data';

import '../core/store.dart';
import '../core/vault_crypto.dart';
import 'remote.dart';

class SyncResult {
  int received = 0, sent = 0, skipped = 0;
}

/// Keeps a [Store] and a [Remote] equal. Every version of a clip or folder is one
/// encrypted file, named `<record>.<version>`, with `.d` at the end for a deletion.
class SyncEngine {
  SyncEngine(this.store, this.remote, this.key);
  final Store store;
  final Remote remote;
  final Uint8List key;

  static const vaultName = 'copyleaf-vault';
  static const keepDeletions = Duration(days: 90);
  static const _maxBody = 25 * 1024 * 1024;
  static final _name = RegExp(r'^([cf][0-9a-f]{32})\.(\d{1,15})(\.d)?$');

  /// Opens the encrypted space on [remote], or creates it on the first device.
  static Future<Uint8List> unlock(Remote remote, String passphrase) async {
    var vault = await remote.get(vaultName);
    if (vault == null) {
      if ((await remote.list()).any(_name.hasMatch)) {
        throw SyncError('The sync storage is damaged: its key file is missing.');
      }
      if (passphrase.length < 8) throw SyncError('Use a sync password of 8 characters or more.');
      final salt = randomBytes(16);
      final key = await keyFromPassword(passphrase, salt);
      final check = await seal(key, 'vault', utf8.encode('copyleaf'));
      await remote.put(vaultName,
          utf8.encode(jsonEncode({'v': 1, 'salt': base64.encode(salt), 'check': base64.encode(check)})));
      // Another device may have done the same just now, so go by what is stored.
      vault = await remote.get(vaultName);
      if (vault == null) throw SyncError("The sync storage didn't keep its key file. Try again.");
    }
    final Map<String, dynamic> v;
    try {
      v = jsonDecode(utf8.decode(vault)) as Map<String, dynamic>;
    } on FormatException {
      throw SyncError('The sync storage is damaged: its key file is unreadable.');
    }
    if (v['v'] != 1) throw SyncError('Update Copyleaf on this device to sync.');
    final key = await keyFromPassword(passphrase, base64.decode(v['salt'] as String));
    try {
      await unseal(key, 'vault', base64.decode(v['check'] as String));
    } on WrongKey {
      throw SyncError("That isn't the sync password you set on your other device.");
    }
    return key;
  }

  Future<SyncResult> run() async {
    final result = SyncResult();
    final oldest = DateTime.now().subtract(keepDeletions).millisecondsSinceEpoch;
    store.purgeDeletions(keepDeletions);

    final names = await remote.list();
    if (!names.contains(vaultName)) {
      throw SyncError('The sync storage was emptied. Connect it again to start over.');
    }
    final newest = <String, (int, String)>{};
    final outdated = <String>[];
    for (final name in names) {
      final m = _name.firstMatch(name);
      if (m == null) continue;
      final version = int.parse(m[2]!);
      if (m[3] != null && version < oldest) {
        outdated.add(name);
        continue;
      }
      final other = newest[m[1]!];
      if (other == null || version > other.$1) {
        if (other != null) outdated.add(other.$2);
        newest[m[1]!] = (version, name);
      } else {
        outdated.add(name);
      }
    }

    // Folders first, so that clips find the folder they belong to.
    final local = store.syncVersions();
    final pull = newest.entries.where((e) => e.value.$1 > (local[e.key] ?? 0)).toList()
      ..sort((a, b) => b.key[0].compareTo(a.key[0]));
    final folders = pull.takeWhile((e) => e.key[0] == 'f').toList();
    Future<void> receive(MapEntry<String, (int, String)> e) async {
      final (version, name) = e.value;
      final data = await remote.get(name);
      if (data == null) return; // Replaced by a newer version. The next run gets that one.
      try {
        final plain = await unseal(key, name, data);
        final body = plain.isEmpty ? null : plain;
        await store.importRecord(SyncRecord(e.key[0], e.key.substring(1), version, body));
        result.received++;
      } on WrongKey {
        result.skipped++;
      }
    }

    await _each(folders, receive);
    await _each(pull.skip(folders.length).toList(), receive);

    final push = store.syncVersions().entries.where((e) => e.value > (newest[e.key]?.$1 ?? 0)).toList()
      ..sort((a, b) => b.key[0].compareTo(a.key[0]));
    await _each(push, (e) async {
      final before = newest[e.key];
      final rec = await store.exportRecord(e.key);
      // Nobody else has seen a clip that was deleted before its first sync.
      if (rec == null || (rec.body == null && before == null)) return;
      if ((rec.body?.length ?? 0) > _maxBody) {
        result.skipped++;
        return;
      }
      final name = '${e.key}.${rec.updated}${rec.body == null ? '.d' : ''}';
      await remote.put(name, await seal(key, name, rec.body ?? Uint8List(0)));
      if (before != null) outdated.add(before.$2);
      result.sent++;
    });
    await _each(outdated, remote.delete);
    return result;
  }

  /// Runs [work] on all items, four at a time.
  static Future<void> _each<T>(List<T> items, Future<void> Function(T) work) async {
    final it = items.iterator;
    Future<void> worker() async {
      while (it.moveNext()) {
        await work(it.current);
      }
    }

    await Future.wait([for (var i = 0; i < 4; i++) worker()], eagerError: true);
  }
}
