import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

/// A problem that the person can understand.
class FileProblem implements Exception {
  FileProblem(this.message, {this.kind = ''});
  final String message;

  /// `gone` when something isn't there, `exists`, `denied`, `full`, `busy`, `cross` for two
  /// drives, and `away` when a device can't be reached.
  final String kind;

  static FileProblem from(Object e, [String? name]) {
    if (e is FileProblem) return e;
    if (e is FileSystemException) {
      final code = e.osError?.errorCode ?? 0;
      final n = name ?? (e.path == null ? '' : p.basename(e.path!)), it = n.isEmpty ? 'This' : '"$n"';
      final kind = Platform.isWindows
          ? switch (code) {
              2 || 3 || 15 || 21 => 'gone',
              5 || 19 || 1314 => 'denied',
              32 || 33 => 'busy',
              39 || 112 => 'full',
              17 => 'cross',
              80 || 183 => 'exists',
              123 || 206 => 'name',
              _ => '',
            }
          : switch (code) { 2 => 'gone', 1 || 13 || 30 => 'denied', 28 => 'full', 18 => 'cross', 17 || 39 => 'exists', 36 => 'name', _ => '' };
      return FileProblem(
          switch (kind) {
            'gone' => "$it isn't there any more.",
            'denied' => "This device doesn't allow access to $it.",
            'busy' => '$it is open in another program.',
            'full' => 'The drive is full.',
            'cross' => '$it is on a different drive.',
            'exists' => '$it exists already.',
            'name' => "The name or the path of $it is too long or can't be used here.",
            _ => "$it can't be used: ${e.osError?.message.trim() ?? e.message}",
          },
          kind: kind);
    }
    if (e is SocketException || e is TimeoutException) return FileProblem("The other device can't be reached.", kind: 'away');
    if (e is Stopped) return FileProblem('Stopped.', kind: 'stopped');
    return FileProblem("That didn't work.");
  }

  @override
  String toString() => message;
}

class Stopped implements Exception {}

/// Ends work that takes long. What listens closes its connections at once.
class Stop {
  bool stopped = false;
  final _ends = <void Function()>{};
  void call() {
    if (stopped) return;
    stopped = true;
    for (final e in _ends.toList()) {
      e();
    }
  }

  void check() {
    if (stopped) throw Stopped();
  }

  void add(void Function() end) => stopped ? end() : _ends.add(end);
  void remove(void Function() end) => _ends.remove(end);
}

enum FileKind {
  folder('Folders'),
  picture('Pictures'),
  video('Videos'),
  audio('Music and sounds'),
  document('Documents'),
  archive('Archives'),
  app('Apps and programs'),
  other('Other files');

  const FileKind(this.label);
  final String label;

  static const _endings = {
    picture: 'jpg jpeg png gif webp bmp heic heif tif tiff svg ico raw dng avif',
    video: 'mp4 mkv avi mov webm wmv m4v 3gp mpg mpeg ts flv',
    audio: 'mp3 wav flac ogg m4a aac wma opus amr mid',
    document: 'pdf doc docx xls xlsx ppt pptx txt md csv rtf odt ods odp epub html htm json xml log',
    archive: 'zip rar 7z tar gz bz2 xz iso cab tgz',
    app: 'exe msi apk apks xapk dll sys jar bat cmd ps1 appx msix',
  };
  static final _by = {
    for (final MapEntry(:key, :value) in _endings.entries)
      for (final e in value.split(' ')) e: key,
  };

  static FileKind of(String name) {
    final dot = name.lastIndexOf('.');
    return dot < 0 ? other : _by[name.substring(dot + 1).toLowerCase()] ?? other;
  }
}

/// A file or folder in a list. Small, because a folder can hold very many.
class FileEntry {
  const FileEntry(this.name, {this.dir = false, this.size = 0, this.modified = 0, this.hidden = false, this.link = false});
  FileEntry.fromJson(Map<Object?, Object?> j)
      : name = j['n']! as String,
        dir = j['d'] == true,
        size = j['s'] as int? ?? 0,
        modified = j['m'] as int? ?? 0,
        hidden = j['h'] == true,
        link = j['l'] == true;

  Map<String, Object?> toJson() =>
      {'n': name, if (dir) 'd': true, if (size > 0) 's': size, if (modified > 0) 'm': modified, if (hidden) 'h': true, if (link) 'l': true};

  /// The name, or the path below the folder that was asked about, with `/` between the parts.
  final String name;
  final bool dir, hidden, link;
  final int size, modified;
  FileKind get kind => dir ? FileKind.folder : FileKind.of(name);
}

/// The folder that keeps deleted things, on each drive.
const binFolder = '.copyleaf-bin';

/// The ending of a file that is still on its way.
const partEnding = '.copyleaf-part';

/// Why [name] can't be the name of a file, or null.
String? badName(String name, {bool? windows}) {
  if (name.trim().isEmpty) return 'Type a name.';
  if (name == '.' || name == '..' || name.contains('/') || name.contains('\x00')) return "This name can't be used.";
  if (name.length > 240) return 'This name is too long.';
  if (windows ?? Platform.isWindows) {
    if (RegExp(r'[\\:*?"<>|\x00-\x1f]').hasMatch(name)) return r'''Windows doesn't allow \ / : * ? " < > | in a name.''';
    if (name.endsWith('.') || name.endsWith(' ')) return "A name can't end with a dot or a space.";
    if (RegExp(r'^(con|prn|aux|nul|com\d|lpt\d)(\..*)?$', caseSensitive: false).hasMatch(name)) return 'Windows keeps this name for itself.';
  }
  return null;
}

/// [name] as it can be on this device. Phones allow names that Windows doesn't.
String cleanName(String name, {bool? windows}) {
  if (!(windows ?? Platform.isWindows) || badName(name, windows: true) == null) return name;
  var s = name.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_').replaceAll(RegExp(r'[. ]+$'), '');
  if (s.isEmpty) s = '_';
  return badName(s, windows: true) == null ? s : '_$s';
}

/// "name 2.ext" for a name that is taken.
String numbered(String name, int n, {required bool dir}) {
  final dot = dir ? -1 : name.lastIndexOf('.');
  return dot <= 0 ? '$name $n' : '${name.substring(0, dot)} $n${name.substring(dot)}';
}
