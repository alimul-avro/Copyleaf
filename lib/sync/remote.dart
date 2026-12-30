import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

/// A problem the person can act on. Shown as it is.
class SyncError implements Exception {
  SyncError(this.message, {this.signedOut = false});
  final String message;

  /// The saved sign-in no longer works.
  final bool signedOut;
  @override
  String toString() => message;
}

/// A flat place for small encrypted files. It never sees anything readable.
abstract class Remote {
  /// All file names, except those that are still being written.
  Future<Set<String>> list();

  /// Null when the file is gone.
  Future<Uint8List?> get(String name);
  Future<void> put(String name, Uint8List data);
  Future<void> delete(String name);
  void close() {}
}

/// A folder on this device, for example one that a cloud app keeps in sync.
class FolderRemote extends Remote {
  FolderRemote(this.path);
  final String path;

  @override
  Future<Set<String>> list() async {
    final dir = Directory(path);
    if (!await dir.exists()) throw SyncError('The sync folder $path is missing.');
    return {
      await for (final f in dir.list())
        if (f is File && !f.path.endsWith('.tmp')) p.basename(f.path)
    };
  }

  @override
  Future<Uint8List?> get(String name) async {
    final f = File(p.join(path, name));
    return await f.exists() ? f.readAsBytes() : null;
  }

  @override
  Future<void> put(String name, Uint8List data) async {
    final tmp = File(p.join(path, '$name.tmp'));
    await tmp.writeAsBytes(data, flush: true);
    await tmp.rename(p.join(path, name));
  }

  @override
  Future<void> delete(String name) async {
    final f = File(p.join(path, name));
    if (await f.exists()) await f.delete();
  }
}
