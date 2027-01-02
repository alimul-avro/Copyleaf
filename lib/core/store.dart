import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hashes;
import 'package:sqlite3/sqlite3.dart';

import 'html_tools.dart';
import 'device_names.dart';
import 'vault_crypto.dart';

enum ClipKind { text, rtf, html, image, files }

/// Contents by format: `text`, `html` and `files` (one path per line) are UTF-8,
/// `rtf` is raw RTF and `png` is a PNG file.
typedef Formats = Map<String, Uint8List>;

ClipKind? kindOf(Formats f) {
  if (f.containsKey('files')) return ClipKind.files;
  if (f.containsKey('html')) return ClipKind.html;
  if (f.containsKey('rtf')) return ClipKind.rtf;
  if (f.containsKey('text')) return ClipKind.text;
  if (f.containsKey('png')) return ClipKind.image;
  return null;
}

Formats textClip(String s) => {'text': utf8.encode(s)};

class StoreError implements Exception {
  StoreError(this.message);
  final String message;
  @override
  String toString() => message;
}

class Clip {
  /// The device that it came from, as the person calls it.
  String get from => DeviceNames.of(device);

  Clip({
    required this.id,
    required this.kind,
    required this.folder,
    required this.pinned,
    required this.title,
    required this.preview,
    required this.created,
    required this.pos,
    required this.size,
    required this.device,
    required this.onPhone,
    required this.hash,
    required String searchText,
  }) : _hay = '$title\n$searchText'.toLowerCase();

  final String id;
  final ClipKind kind;

  /// Null means the clipboard history.
  final String? folder;
  final bool pinned;
  final String title;
  final String preview;

  /// When it was last copied, in milliseconds.
  final int created;
  final int pos;
  final int size;

  /// The device it was copied on.
  final String device;
  final bool onPhone;
  final String hash;
  final String _hay;
}

class Folder {
  Folder(this.id, this.name, this.isList, this.salt, this.wrappedKey, this.unlocked);
  final String id;
  final String name;

  /// A list keeps copy order, oldest first, and can be reordered.
  final bool isList;
  final Uint8List? salt;
  final Uint8List? wrappedKey;
  final bool unlocked;
  bool get protected => wrappedKey != null;
  bool get locked => protected && !unlocked;
}

sealed class View {
  const View();
}

class HistoryView extends View {
  const HistoryView();
}

class PinnedView extends View {
  const PinnedView();
}

class EverythingView extends View {
  const EverythingView();
}

class FolderView extends View {
  const FolderView(this.id);
  final String id;
}

/// A clip or folder as it travels between devices. [body] is null for a deletion.
class SyncRecord {
  SyncRecord(this.type, this.id, this.updated, this.body);
  final String type;
  final String id;
  final int updated;
  final Uint8List? body;
}

/// Encrypted clip storage. A decrypted index of the readable clips stays in memory, so
/// listing and searching never touch the disk.
class Store {
  Store._(this._db, this._key, this.deviceName, this.isPhone);

  final Database _db;
  final Uint8List _key;
  String deviceName;
  final bool isPhone;
  int historyLimit = 1000;

  final Map<String, Clip> _clips = {};

  /// Clips that changed while the older ones were still loading.
  final Set<String> _touched = {};
  bool _closed = false;

  /// Completes when the older clips are in the list too.
  late final Future<void> loaded;
  final Map<String, Folder> _folders = {};
  final Map<String, Uint8List> _unlocked = {};
  final _changes = StreamController<void>.broadcast();

  /// Fires after every change to clips or folders.
  Stream<void> get changes => _changes.stream;

  /// Text beyond this length is stored in full but not searched.
  static const _searchCap = 64 * 1024;

  static Future<Store> open(String path, Uint8List key,
      {required String deviceName, required bool isPhone}) async {
    final db = path == ':memory:' ? sqlite3.openInMemory() : sqlite3.open(path);
    db.execute('PRAGMA journal_mode=WAL');
    db.execute('PRAGMA synchronous=NORMAL');
    db.execute('PRAGMA secure_delete=ON');
    db.execute('PRAGMA busy_timeout=5000');
    db.execute('''
      CREATE TABLE IF NOT EXISTS info(name TEXT PRIMARY KEY, value BLOB NOT NULL);
      CREATE TABLE IF NOT EXISTS folders(
        id TEXT PRIMARY KEY, updated INTEGER NOT NULL, deleted INTEGER NOT NULL DEFAULT 0,
        is_list INTEGER NOT NULL DEFAULT 0, name BLOB, salt BLOB, wrapped_key BLOB);
      CREATE TABLE IF NOT EXISTS clips(
        id TEXT PRIMARY KEY, updated INTEGER NOT NULL, deleted INTEGER NOT NULL DEFAULT 0,
        folder TEXT, kind INTEGER NOT NULL DEFAULT 0, pinned INTEGER NOT NULL DEFAULT 0,
        created INTEGER NOT NULL DEFAULT 0, pos INTEGER NOT NULL DEFAULT 0,
        size INTEGER NOT NULL DEFAULT 0, on_phone INTEGER NOT NULL DEFAULT 0,
        hash TEXT NOT NULL DEFAULT '', head BLOB, body BLOB);
      CREATE INDEX IF NOT EXISTS clips_folder ON clips(folder);
      CREATE INDEX IF NOT EXISTS clips_hash ON clips(hash);
      CREATE INDEX IF NOT EXISTS clips_order ON clips(folder, pinned, deleted, pos, id);
    ''');
    final check = db.select("SELECT value FROM info WHERE name='check'");
    if (check.isEmpty) {
      db.execute("INSERT INTO info VALUES('check',?)", [await seal(key, 'check', utf8.encode('ok'))]);
    } else {
      try {
        await unseal(key, 'check', check.first['value'] as Uint8List);
      } on WrongKey {
        db.close();
        rethrow;
      }
    }
    final s = Store._(db, key, deviceName, isPhone);
    // Many quick copies can be stamped a little ahead of the clock. New ones go above them.
    final newest = db.select('SELECT MAX(pos) AS n FROM clips WHERE folder IS NULL AND pinned=0 AND deleted=0').first['n'] as int? ?? 0;
    if (newest < DateTime.now().millisecondsSinceEpoch + 60000) s._lastStamp = newest;
    await s._loadFolders();
    await s._loadFirst();
    return s;
  }

  void close() {
    _closed = true;
    _changes.close();
    _db.close();
  }

  // Loading

  Future<void> _loadFolders() async {
    _folders.clear();
    for (final r in _db.select('SELECT * FROM folders WHERE deleted=0')) {
      await _indexFolder(r);
    }
  }

  Future<void> _indexFolder(Row r) async {
    final id = r['id'] as String;
    try {
      final name = utf8.decode(await unseal(_key, 'folder/$id', r['name'] as Uint8List));
      _folders[id] = Folder(id, name, r['is_list'] == 1, r['salt'] as Uint8List?,
          r['wrapped_key'] as Uint8List?, _unlocked.containsKey(id));
    } on WrongKey {
      // A damaged row must not stop the app from starting.
    }
  }

  Future<void> _loadClips({String? folder}) async {
    final rows = folder == null
        ? _db.select('SELECT $_headColumns FROM clips WHERE deleted=0')
        : _db.select('SELECT $_headColumns FROM clips WHERE deleted=0 AND folder=?', [folder]);
    for (final r in rows) {
      await _indexClip(r);
    }
  }

  static const _firstClips = 300, _batch = 1000;

  /// The newest clips at once, so that the app is ready soon, and the others away from the
  /// UI thread.
  Future<void> _loadFirst() async {
    final ids = [
      for (final r in _db.select('SELECT id FROM clips WHERE deleted=0 ORDER BY pinned DESC,pos DESC')) r['id'] as String
    ];
    for (final r in _rows(ids.take(_firstClips))) {
      await _indexClip(r);
    }
    loaded = ids.length > _firstClips ? _loadRest(ids.sublist(_firstClips)) : Future.value();
  }

  ResultSet _rows(Iterable<String> ids) => _db.select(
      'SELECT $_headColumns FROM clips WHERE deleted=0 AND id IN (SELECT value FROM json_each(?))', [jsonEncode(ids.toList())]);

  Future<void> _loadRest(List<String> ids) async {
    for (var i = 0; i < ids.length && !_closed; i += _batch) {
      final work = [
        for (final r in _rows(ids.skip(i).take(_batch)))
          if (_keyOrNull(r['folder'] as String?) case final key?) (key, {...r})
      ];
      final done = await Isolate.run(() async => [for (final (key, r) in work) await _read(key, r)]);
      if (_closed) return;
      for (final c in done) {
        if (c != null && !_touched.contains(c.id) && _keyOrNull(c.folder) != null) _clips[c.id] = c;
      }
      _notify();
    }
    _touched.clear();
  }

  static const _headColumns = 'id,folder,kind,pinned,created,pos,size,on_phone,hash,head';

  Future<void> _indexClip(Row r) async {
    final id = r['id'] as String;
    final key = _keyOrNull(r['folder'] as String?);
    final c = key == null ? null : await _read(key, r);
    if (c == null) {
      _clips.remove(id);
    } else {
      _clips[id] = c;
    }
  }

  /// Null when the row can't be decrypted.
  static Future<Clip?> _read(Uint8List key, Map<String, dynamic> r) async {
    final id = r['id'] as String;
    try {
      final head = jsonDecode(utf8.decode(await unseal(key, 'head/$id', r['head'] as Uint8List))) as Map;
      final search = head['search'] as String;
      final flat = search.length > 600 ? search.substring(0, 600) : search;
      return Clip(
        id: id,
        kind: ClipKind.values[r['kind'] as int],
        folder: r['folder'] as String?,
        pinned: r['pinned'] == 1,
        title: head['title'] as String,
        preview: flat.replaceAll(RegExp(r'\s+'), ' ').trim(),
        created: r['created'] as int,
        pos: r['pos'] as int,
        size: r['size'] as int,
        device: head['device'] as String,
        onPhone: r['on_phone'] == 1,
        hash: r['hash'] as String,
        searchText: search,
      );
    } on WrongKey {
      return null;
    }
  }

  Future<void> _reindex(String id) async {
    _touched.add(id);
    final rows = _db.select('SELECT $_headColumns FROM clips WHERE id=? AND deleted=0', [id]);
    if (rows.isEmpty) {
      _clips.remove(id);
    } else {
      await _indexClip(rows.first);
    }
  }

  /// Null when the folder is locked or its record has not arrived yet.
  Uint8List? _keyOrNull(String? folder) {
    if (folder == null) return _key;
    final f = _folders[folder];
    if (f == null) return null;
    return f.protected ? _unlocked[folder] : _key;
  }

  Uint8List _keyFor(String? folder) =>
      _keyOrNull(folder) ?? (throw StoreError('This folder is locked.'));

  void _notify() {
    _lists.clear();
    if (!_changes.isClosed) _changes.add(null);
  }

  // Reading

  List<Folder> get folders =>
      _folders.values.toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  Folder? folder(String id) => _folders[id];
  Clip? clip(String id) => _clips[id];

  /// The last results, until something changes. The screen asks for the same list often.
  final Map<String, List<Clip>> _lists = {};

  /// Clips of [view] that contain every word of [query], in display order.
  List<Clip> list(View view, {String query = '', bool? onPhone}) {
    final place = '${view is FolderView ? view.id : view.runtimeType}/$onPhone/';
    final want = query.toLowerCase().trim();
    final known = _lists['$place$want'];
    if (known != null) return known;
    if (_lists.length > 40) _lists.clear();
    if (want.isEmpty) return _lists[place] = _sorted(view, onPhone);
    final words = want.split(RegExp(r'\s+'));
    // One more letter can only leave out clips of the list before it.
    var from = list(view, onPhone: onPhone);
    for (var n = want.length - 1; n > 0; n--) {
      if (_lists['$place${want.substring(0, n)}'] case final shorter?) {
        from = shorter;
        break;
      }
    }
    return _lists['$place$want'] = [
      for (final c in from)
        if (words.every(c._hay.contains)) c
    ];
  }

  List<Clip> _sorted(View view, bool? onPhone) {
    final out = _clips.values.where((c) {
      final here = switch (view) {
        HistoryView() => c.folder == null,
        PinnedView() => c.pinned,
        EverythingView() => true,
        FolderView(:final id) => c.folder == id,
      };
      return here && (onPhone == null || c.onPhone == onPhone);
    }).toList();
    final oldestFirst = view is PinnedView || (view is FolderView && (_folders[view.id]?.isList ?? false));
    out.sort((a, b) {
      final d = a.pos != b.pos ? a.pos.compareTo(b.pos) : a.id.compareTo(b.id);
      return oldestFirst ? d : -d;
    });
    return out;
  }

  Future<Formats> formats(String id) async {
    final c = _clips[id] ?? (throw StoreError('This clip no longer exists.'));
    final row = _db.select('SELECT body FROM clips WHERE id=?', [id]).first;
    return _unpack(await unseal(_keyFor(c.folder), 'body/$id', row['body'] as Uint8List));
  }

  Future<String?> text(String id) async => textOf(await formats(id));

  static String? textOf(Formats f) {
    final t = f['text'] ?? f['files'];
    if (t != null) return utf8.decode(t, allowMalformed: true);
    final h = f['html'];
    return h == null ? null : htmlToText(utf8.decode(h, allowMalformed: true));
  }

  // Writing clips

  int _lastStamp = 0;

  /// Never repeats, so two changes in one millisecond still have an order.
  int _stamp([int after = 0]) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final floor = after > _lastStamp ? after : _lastStamp;
    return _lastStamp = now > floor ? now : floor + 1;
  }

  int _updatedOf(String table, String id) {
    final r = _db.select('SELECT updated FROM $table WHERE id=?', [id]);
    return r.isEmpty ? 0 : r.first['updated'] as int;
  }

  Future<String> _hash(Formats f) {
    final key = _key;
    return _sizeOf(f) > 64 * 1024 ? Isolate.run(() => _hashOf(key, f)) : Future.value(_hashOf(key, f));
  }

  static String _hashOf(Uint8List key, Formats f) {
    // Keyed, so it reveals nothing about the content. Apps rewrite HTML and RTF with new
    // ids on each copy, so the plain text identifies a clip when there is one.
    final mac = hashes.Hmac(hashes.sha256, key);
    for (final name in ['files', 'text', 'png', 'html', 'rtf']) {
      final d = f[name];
      if (d != null) {
        return mac.convert([kindOf(f)!.index, ...utf8.encode(name), ...d]).toString();
      }
    }
    return '';
  }

  /// Adds a clip. Copying something that is already in the same place moves it to the top.
  Future<String> add(Formats formats, {String? folder, String title = ''}) async {
    final kind = kindOf(formats) ?? (throw StoreError('This clip is empty.'));
    final key = _keyFor(folder);
    final hash = await _hash(formats);
    if (!(_folders[folder]?.isList ?? false)) {
      final same = _db.select('SELECT id FROM clips WHERE hash=? AND folder IS ? AND deleted=0', [hash, folder]);
      if (same.isNotEmpty) {
        final id = same.first['id'] as String, now = _stamp(_updatedOf('clips', id));
        _db.execute('UPDATE clips SET created=?,pos=?,updated=? WHERE id=?', [now, now, now, id]);
        await _reindex(id);
        _notify();
        return id;
      }
    }
    final id = newId();
    final head = await _sealHead(key, id, title, formats, deviceName);
    final body = await seal(key, 'body/$id', _pack(formats));
    final now = _stamp();
    _db.execute(
        'INSERT INTO clips(id,updated,folder,kind,created,pos,size,on_phone,hash,head,body) '
        'VALUES(?,?,?,?,?,?,?,?,?,?,?)',
        [id, now, folder, kind.index, now, now, _sizeOf(formats), isPhone ? 1 : 0, hash, head, body]);
    await _reindex(id);
    if (folder == null) _trim();
    _notify();
    return id;
  }

  static int _sizeOf(Formats f) => f.values.fold(0, (n, d) => n + d.length);

  Future<Uint8List> _sealHead(Uint8List key, String id, String title, Formats f, String device) {
    var search = textOf(f) ?? '';
    if (search.isEmpty && f['png'] != null) {
      final size = pngSize(f['png']!);
      search = size == null ? 'Image' : 'Image, ${size.$1} × ${size.$2}';
    }
    if (search.length > _searchCap) search = search.substring(0, _searchCap);
    return seal(key, 'head/$id', utf8.encode(jsonEncode({'title': title, 'search': search, 'device': device})));
  }

  /// Drops the oldest unpinned history clips above the limit.
  void _trim() {
    _remove([
      for (final r in _db.select(
          'SELECT id FROM clips WHERE folder IS NULL AND pinned=0 AND deleted=0 ORDER BY pos DESC,id DESC LIMIT -1 OFFSET ?',
          [historyLimit]))
        r['id'] as String
    ]);
  }

  Future<void> update(String id, Formats formats, {String? title}) async {
    final c = _clips[id] ?? (throw StoreError('This clip no longer exists.'));
    final kind = kindOf(formats) ?? (throw StoreError('This clip is empty.'));
    final key = _keyFor(c.folder);
    final head = await _sealHead(key, id, title ?? c.title, formats, c.device);
    final body = await seal(key, 'body/$id', _pack(formats));
    final hash = await _hash(formats);
    _db.execute('UPDATE clips SET kind=?,size=?,hash=?,head=?,body=?,updated=? WHERE id=?',
        [kind.index, _sizeOf(formats), hash, head, body, _stamp(_updatedOf('clips', id)), id]);
    await _reindex(id);
    _notify();
  }

  Future<void> rename(String id, String title) async => update(id, await formats(id), title: title.trim());

  Future<void> setPinned(String id, bool pinned) async {
    _db.execute('UPDATE clips SET pinned=?,updated=? WHERE id=?',
        [pinned ? 1 : 0, _stamp(_updatedOf('clips', id)), id]);
    await _reindex(id);
    _notify();
  }

  void delete(Iterable<String> ids) {
    _remove(ids.toList());
    _notify();
  }

  void _remove(List<String> ids) {
    if (ids.isEmpty) return;
    _transaction(() {
      for (final id in ids) {
        // The empty row tells the other devices about the deletion.
        _db.execute(
            "UPDATE clips SET deleted=1,folder=NULL,head=NULL,body=NULL,hash='',size=0,updated=? WHERE id=?",
            [_stamp(_updatedOf('clips', id)), id]);
        _clips.remove(id);
        _touched.add(id);
      }
    });
  }

  /// Clears the history. Pinned clips stay.
  void clearHistory() => delete(
      [for (final r in _db.select('SELECT id FROM clips WHERE folder IS NULL AND pinned=0 AND deleted=0')) r['id'] as String]);

  /// Moves a clip, encrypting it again if the two places use different keys.
  Future<void> move(String id, String? folder) async {
    final c = _clips[id] ?? (throw StoreError('This clip no longer exists.'));
    if (c.folder == folder) return;
    final f = await formats(id);
    final key = _keyFor(folder);
    final head = await _sealHead(key, id, c.title, f, c.device);
    final body = await seal(key, 'body/$id', _pack(f));
    final now = _stamp(_updatedOf('clips', id));
    _db.execute('UPDATE clips SET folder=?,pos=?,head=?,body=?,updated=? WHERE id=?',
        [folder, now, head, body, now, id]);
    await _reindex(id);
    _notify();
  }

  /// Swaps a clip with its neighbour in a list or in the pinned clips.
  Future<void> shift(View view, String id, {required bool down}) async {
    final all = list(view);
    final i = all.indexWhere((c) => c.id == id);
    final j = down ? i + 1 : i - 1;
    if (i < 0 || j < 0 || j >= all.length) return;
    _transaction(() {
      for (final (clip, pos) in [(all[i], all[j].pos), (all[j], all[i].pos)]) {
        _db.execute('UPDATE clips SET pos=?,updated=? WHERE id=?',
            [pos, _stamp(_updatedOf('clips', clip.id)), clip.id]);
      }
    });
    await _reindex(all[i].id);
    await _reindex(all[j].id);
    _notify();
  }

  void _transaction(void Function() work) {
    _db.execute('BEGIN IMMEDIATE');
    try {
      work();
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  // Folders

  Future<String> addFolder(String name, {bool isList = false}) async {
    name = name.trim();
    if (name.isEmpty) throw StoreError('Enter a name.');
    final id = newId();
    _db.execute('INSERT INTO folders(id,updated,is_list,name) VALUES(?,?,?,?)',
        [id, _stamp(), isList ? 1 : 0, await seal(_key, 'folder/$id', utf8.encode(name))]);
    await _reindexFolder(id);
    _notify();
    return id;
  }

  Future<void> _reindexFolder(String id) async {
    final rows = _db.select('SELECT * FROM folders WHERE id=? AND deleted=0', [id]);
    if (rows.isEmpty) {
      _folders.remove(id);
    } else {
      await _indexFolder(rows.first);
    }
  }

  Future<void> renameFolder(String id, String name) async {
    name = name.trim();
    if (name.isEmpty) throw StoreError('Enter a name.');
    _db.execute('UPDATE folders SET name=?,updated=? WHERE id=?',
        [await seal(_key, 'folder/$id', utf8.encode(name)), _stamp(_updatedOf('folders', id)), id]);
    await _reindexFolder(id);
    _notify();
  }

  /// Deletes a folder with its clips. Refused while it is locked.
  void deleteFolder(String id) {
    final f = _folders[id] ?? (throw StoreError('This folder no longer exists.'));
    if (f.locked) throw StoreError('Unlock this folder before you delete it.');
    _remove(_db.select('SELECT id FROM clips WHERE folder=?', [id]).map((r) => r['id'] as String).toList());
    _db.execute('UPDATE folders SET deleted=1,name=NULL,salt=NULL,wrapped_key=NULL,updated=? WHERE id=?',
        [_stamp(_updatedOf('folders', id)), id]);
    _folders.remove(id);
    _unlocked.remove(id);
    _notify();
  }

  Future<void> protectFolder(String id, String password) async {
    if (password.isEmpty) throw StoreError('Enter a password.');
    final f = _folders[id] ?? (throw StoreError('This folder no longer exists.'));
    if (f.protected) throw StoreError('This folder already has a password.');
    final folderKey = randomBytes(32), salt = randomBytes(16);
    final wrapped = await seal(await keyFromPassword(password, salt), 'key/$id', folderKey);
    await _rekey(id, _key, folderKey, salt, wrapped);
    _unlocked[id] = folderKey;
    await _reindexFolder(id);
    // The write-ahead log may still hold the rows as they were before.
    _db.select('PRAGMA wal_checkpoint(TRUNCATE)');
    _notify();
  }

  Future<void> unlockFolder(String id, String password) async {
    final key = await _checkPassword(id, password);
    _unlocked[id] = key;
    await _reindexFolder(id);
    await _loadClips(folder: id);
    _notify();
  }

  Future<void> lockFolder(String id) async {
    if (_unlocked.remove(id) == null) return;
    _clips.removeWhere((_, c) => c.folder == id);
    _lists.clear();
    await _reindexFolder(id);
    _notify();
  }

  Future<void> unprotectFolder(String id, String password) async {
    final folderKey = await _checkPassword(id, password);
    await _rekey(id, folderKey, _key, null, null);
    _unlocked.remove(id);
    await _reindexFolder(id);
    await _loadClips(folder: id);
    _notify();
  }

  Future<Uint8List> _checkPassword(String id, String password) async {
    final f = _folders[id];
    if (f == null || !f.protected) throw StoreError('This folder has no password.');
    try {
      return await unseal(await keyFromPassword(password, f.salt!), 'key/$id', f.wrappedKey!);
    } on WrongKey {
      throw StoreError('That password is not correct.');
    }
  }

  /// Encrypts all clips of a folder again. The writes are one transaction, so a crash
  /// can't leave the folder half done.
  Future<void> _rekey(String folder, Uint8List from, Uint8List to, Uint8List? salt, Uint8List? wrapped) async {
    final done = <String, (int, Uint8List, Uint8List)>{};
    while (true) {
      final rows = _db.select('SELECT id,updated,head,body FROM clips WHERE folder=? AND deleted=0', [folder]);
      final todo = rows.where((r) => done[r['id']]?.$1 != r['updated']).toList();
      if (todo.isEmpty) {
        final live = {for (final r in rows) r['id'] as String};
        done.removeWhere((id, _) => !live.contains(id));
        break;
      }
      for (final r in todo) {
        final id = r['id'] as String;
        done[id] = (
          r['updated'] as int,
          await seal(to, 'head/$id', await unseal(from, 'head/$id', r['head'] as Uint8List)),
          await seal(to, 'body/$id', await unseal(from, 'body/$id', r['body'] as Uint8List)),
        );
      }
    }
    _transaction(() {
      done.forEach((id, v) => _db.execute(
          'UPDATE clips SET head=?,body=?,updated=? WHERE id=?', [v.$2, v.$3, _stamp(v.$1), id]));
      _db.execute('UPDATE folders SET salt=?,wrapped_key=?,updated=? WHERE id=?',
          [salt, wrapped, _stamp(_updatedOf('folders', folder)), folder]);
    });
  }

  // Sync

  /// The version of every record, deletions included. File clips stay on their device,
  /// because their paths mean nothing elsewhere.
  Map<String, int> syncVersions() => {
        for (final r in _db.select('SELECT id,updated FROM folders')) 'f${r['id']}': r['updated'] as int,
        for (final r in _db.select('SELECT id,updated FROM clips WHERE kind<>?', [ClipKind.files.index]))
          'c${r['id']}': r['updated'] as int,
      };

  /// Whether this device ever had this clip or folder.
  bool hasRecord(String key) =>
      _db.select('SELECT 1 FROM ${key[0] == 'f' ? 'folders' : 'clips'} WHERE id=?', [key.substring(1)]).isNotEmpty;

  /// Packs a record for another device. Clips of protected folders keep the folder's own
  /// encryption, so a device can pass them on without knowing the password.
  Future<SyncRecord?> exportRecord(String key) async {
    final type = key[0], id = key.substring(1);
    if (type == 'f') {
      final rows = _db.select('SELECT * FROM folders WHERE id=?', [id]);
      if (rows.isEmpty) return null;
      final r = rows.first;
      if (r['deleted'] == 1) return SyncRecord(type, id, r['updated'] as int, null);
      return SyncRecord(type, id, r['updated'] as int, _pack({
        'meta': utf8.encode(jsonEncode({
          'name': utf8.decode(await unseal(_key, 'folder/$id', r['name'] as Uint8List)),
          'list': r['is_list'],
        })),
        if (r['salt'] != null) 'salt': r['salt'] as Uint8List,
        if (r['wrapped_key'] != null) 'wrapped': r['wrapped_key'] as Uint8List,
      }));
    }
    final rows = _db.select('SELECT * FROM clips WHERE id=?', [id]);
    if (rows.isEmpty) return null;
    final r = rows.first;
    if (r['deleted'] == 1) return SyncRecord(type, id, r['updated'] as int, null);
    final folder = r['folder'] as String?;
    var head = r['head'] as Uint8List, body = r['body'] as Uint8List;
    final sealed = folder != null && (_folders[folder]?.protected ?? true);
    if (!sealed) {
      head = await unseal(_key, 'head/$id', head);
      body = await unseal(_key, 'body/$id', body);
    }
    return SyncRecord(type, id, r['updated'] as int, _pack({
      'meta': utf8.encode(jsonEncode({
        for (final c in ['folder', 'kind', 'pinned', 'created', 'pos', 'size', 'on_phone']) c: r[c],
        'sealed': sealed,
      })),
      'head': head,
      'body': body,
    }));
  }

  /// Applies a record from another device. The newest change wins.
  Future<void> importRecord(SyncRecord rec) async {
    final table = rec.type == 'f' ? 'folders' : 'clips';
    final id = rec.id;
    if (_updatedOf(table, id) >= rec.updated) return;
    if (rec.body == null) {
      if (rec.type == 'f') {
        _db.execute(
            'INSERT INTO folders(id,updated,deleted) VALUES(?1,?2,1) ON CONFLICT(id) DO UPDATE SET '
            'updated=?2,deleted=1,name=NULL,salt=NULL,wrapped_key=NULL', [id, rec.updated]);
        _folders.remove(id);
        _unlocked.remove(id);
      } else {
        _db.execute(
            'INSERT INTO clips(id,updated,deleted) VALUES(?1,?2,1) ON CONFLICT(id) DO UPDATE SET '
            "updated=?2,deleted=1,folder=NULL,head=NULL,body=NULL,hash='',size=0", [id, rec.updated]);
        _clips.remove(id);
        _touched.add(id);
      }
      return _notify();
    }
    final parts = _unpack(rec.body!);
    final meta = jsonDecode(utf8.decode(parts['meta']!)) as Map<String, dynamic>;
    if (rec.type == 'f') {
      final name = await seal(_key, 'folder/$id', utf8.encode(meta['name'] as String));
      final before = _folders[id];
      _db.execute('INSERT OR REPLACE INTO folders(id,updated,is_list,name,salt,wrapped_key) VALUES(?,?,?,?,?,?)',
          [id, rec.updated, meta['list'], name, parts['salt'], parts['wrapped']]);
      // A new or removed password makes the old key useless.
      if (before != null && !_same(before.wrappedKey, parts['wrapped'])) {
        _unlocked.remove(id);
        _clips.removeWhere((_, c) => c.folder == id);
      }
      await _reindexFolder(id);
      await _loadClips(folder: id);
      return _notify();
    }
    var head = parts['head']!, body = parts['body']!;
    var hash = '';
    if (meta['sealed'] != true) {
      hash = await _hash(_unpack(body));
      head = await seal(_key, 'head/$id', head);
      body = await seal(_key, 'body/$id', body);
    }
    if (_updatedOf(table, id) >= rec.updated) return;
    _db.execute(
        'INSERT OR REPLACE INTO clips(id,updated,folder,kind,pinned,created,pos,size,on_phone,hash,head,body) '
        'VALUES(?,?,?,?,?,?,?,?,?,?,?,?)',
        [id, rec.updated, meta['folder'], meta['kind'], meta['pinned'], meta['created'], meta['pos'],
          meta['size'], meta['on_phone'], hash, head, body]);
    await _reindex(id);
    _notify();
  }

  /// Forgets deletions older than [age]. A device that stays offline longer than that
  /// may bring a deleted clip back.
  void purgeDeletions(Duration age) {
    final before = DateTime.now().subtract(age).millisecondsSinceEpoch;
    _db.execute('DELETE FROM clips WHERE deleted=1 AND updated<?', [before]);
    _db.execute('DELETE FROM folders WHERE deleted=1 AND updated<?', [before]);
  }

  /// Small encrypted values, such as the sync settings.
  Future<String?> secret(String name) async {
    final r = _db.select('SELECT value FROM info WHERE name=?', ['s/$name']);
    return r.isEmpty ? null : utf8.decode(await unseal(_key, 'secret/$name', r.first['value'] as Uint8List));
  }

  Future<void> setSecret(String name, String? value) async {
    if (value == null) {
      _db.execute('DELETE FROM info WHERE name=?', ['s/$name']);
    } else {
      _db.execute('INSERT OR REPLACE INTO info VALUES(?,?)',
          ['s/$name', await seal(_key, 'secret/$name', utf8.encode(value))]);
    }
  }
}

bool _same(Uint8List? a, Uint8List? b) {
  if (a == null || b == null) return a == b;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Layout per entry: name length (1 byte), name, data length (4 bytes), data.
Uint8List _pack(Map<String, Uint8List> parts) {
  final out = BytesBuilder(copy: false);
  parts.forEach((name, data) {
    final n = utf8.encode(name);
    out.addByte(n.length);
    out.add(n);
    out.add((ByteData(4)..setUint32(0, data.length)).buffer.asUint8List());
    out.add(data);
  });
  return out.toBytes();
}

Map<String, Uint8List> _unpack(Uint8List b) {
  final out = <String, Uint8List>{};
  final view = ByteData.sublistView(b);
  var i = 0;
  while (i < b.length) {
    final n = b[i];
    final name = utf8.decode(Uint8List.sublistView(b, i + 1, i + 1 + n));
    i += 1 + n;
    final len = view.getUint32(i);
    out[name] = Uint8List.sublistView(b, i + 4, i + 4 + len);
    i += 4 + len;
  }
  return out;
}

/// Reads the size from a PNG header without decoding the picture.
(int, int)? pngSize(Uint8List png) {
  if (png.length < 24 || png[1] != 0x50 || png[2] != 0x4e || png[3] != 0x47) return null;
  final v = ByteData.sublistView(png);
  return (v.getUint32(16), v.getUint32(20));
}
