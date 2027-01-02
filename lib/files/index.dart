import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'disk.dart';
import 'names.dart';

/// A list of the names in the shared folders, so that a search doesn't have to look through the
/// drive. It stays on this device, and is made again from time to time.
class FileIndex {
  FileIndex(String file) : _db = sqlite3.open(file) {
    _db
      ..execute('PRAGMA journal_mode = WAL')
      ..execute('PRAGMA synchronous = OFF') // It can always be made again.
      ..execute('CREATE TABLE IF NOT EXISTS root (id INTEGER PRIMARY KEY, path TEXT UNIQUE, made INTEGER)')
      ..execute('CREATE TABLE IF NOT EXISTS entry (root INTEGER, rel TEXT, low TEXT, dir INTEGER, size INTEGER, modified INTEGER)')
      ..execute('CREATE INDEX IF NOT EXISTS entry_root ON entry (root)');
  }

  final Database _db;

  /// When the list for [root] was made, or null.
  DateTime? made(String root) {
    final r = _db.select('SELECT made FROM root WHERE path = ?', [root]);
    return r.isEmpty ? null : DateTime.fromMillisecondsSinceEpoch(r.first['made'] as int);
  }

  Future<void> build(String root, Disk disk, {required Gate gate, required Stop stop}) async {
    // The old list stays in use until the new one is complete.
    final fresh = DateTime.now().microsecondsSinceEpoch;
    final put = _db.prepare('INSERT INTO entry VALUES (?, ?, ?, ?, ?, ?)');
    var group = <FileEntry>[];
    void save() {
      _db.execute('BEGIN');
      for (final e in group) {
        put.execute([fresh, e.name, e.name.substring(e.name.lastIndexOf('/') + 1).toLowerCase(), e.dir ? 1 : 0, e.size, e.modified]);
      }
      _db.execute('COMMIT');
      group = [];
    }

    try {
      await for (final e in disk.walk(root, stop: stop, gate: gate)) {
        group.add(e);
        if (group.length >= 1000) save();
      }
      save();
      forget(root);
      _db.execute('INSERT INTO root VALUES (?, ?, ?)', [fresh, root, DateTime.now().millisecondsSinceEpoch]);
    } on Object {
      _db.execute('DELETE FROM entry WHERE root = ?', [fresh]);
      rethrow;
    } finally {
      put.close();
    }
  }

  void forget(String root) {
    for (final r in _db.select('SELECT id FROM root WHERE path = ?', [root])) {
      _db
        ..execute('DELETE FROM entry WHERE root = ?', [r['id']])
        ..execute('DELETE FROM root WHERE id = ?', [r['id']]);
    }
  }

  void keepOnly(Set<String> roots) {
    for (final r in _db.select('SELECT path FROM root')) {
      if (!roots.contains(r['path'])) forget(r['path'] as String);
    }
  }

  Map<String, Object?>? search(String path, Args a) {
    for (final r in _db.select('SELECT * FROM root')) {
      final root = r['path'] as String;
      if (!p.equals(root, path) && !p.isWithin(root, path)) continue;
      final words = (a['text'] as String? ?? '').toLowerCase().split(' ').where((w) => w.isNotEmpty).toList();
      final prefix = p.equals(root, path) ? '' : '${p.split(p.relative(path, from: root)).join('/')}/';
      String like(String s) => s.replaceAllMapped(RegExp(r'[\\%_]'), (m) => '\\${m[0]}');
      final rows = _db.select(
          "SELECT * FROM entry WHERE root = ? AND rel LIKE ? ESCAPE '\\'${" AND low LIKE ? ESCAPE '\\'" * words.length} AND size >= ? LIMIT 5000",
          [r['id'], '${like(prefix)}%', for (final w in words) '%${like(w)}%', a['least'] as int? ?? 0]);
      final found = <Map<String, Object?>>[];
      for (final x in rows) {
        final e = FileEntry((x['rel'] as String).substring(prefix.length), dir: x['dir'] == 1, size: x['size'] as int, modified: x['modified'] as int);
        if (!Disk.matches(e, a)) continue;
        // Things may have moved since the list was made.
        if (FileSystemEntity.typeSync(Disk.below(path, e.name), followLinks: false) == FileSystemEntityType.notFound) continue;
        found.add(e.toJson());
        if (found.length >= Disk.searchLimit) break;
      }
      return {'found': found, 'seen': rows.length, 'more': found.length >= Disk.searchLimit, 'made': r['made']};
    }
    return null;
  }

  void close() => _db.close();
}
