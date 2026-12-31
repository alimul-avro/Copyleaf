import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart' as x;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'version.dart';

/// The page where people can download Copyleaf themselves.
const releasesPage = 'https://github.com/alimul-avro/Copyleaf/releases/latest';

class UpdateError implements Exception {
  UpdateError(this.message);
  final String message;
  @override
  String toString() => message;
}

class Update {
  const Update(this.version, this.name, this.url, this.hash);
  final String version, name, hash;
  final Uri url;
}

/// Finds and downloads new releases. A release counts only when its SHA256.txt is signed
/// with the project's own key, so that someone else's file is never installed.
class Updater {
  Updater({http.Client? client, this.source = _source, this.publicKey = _publicKey, this.current = appVersion})
      : _client = client ?? http.Client();

  // Both can be replaced in a test build with --dart-define.
  static const _source = String.fromEnvironment('COPYLEAF_UPDATES',
      defaultValue: 'https://api.github.com/repos/alimul-avro/Copyleaf/releases/latest');
  static const _publicKey = String.fromEnvironment('COPYLEAF_UPDATE_KEY', defaultValue: officialKey);
  static const officialKey = '5p6FPHc/7Fhvr8Pmkka9qMIssruIz2ZdNKhaynjceJ4=';

  final http.Client _client;
  final String source, publicKey, current;

  static const _wait = Duration(seconds: 30);
  static const _largest = 400 * 1024 * 1024;

  Future<http.Response> _get(Uri u) async {
    try {
      final r = await _client.get(u, headers: {'User-Agent': 'Copyleaf', 'Accept': 'application/json, */*'}).timeout(_wait);
      if (r.statusCode == 200 || r.statusCode == 404) return r;
    } on Exception {
      // Said below.
    }
    throw UpdateError("The update service can't be reached now.");
  }

  /// The newest release for this kind of device, or null when this version is the newest.
  Future<Update?> check({required bool phone}) async {
    final r = await _get(Uri.parse(source));
    if (r.statusCode == 404) return null;
    final Map<String, dynamic> j;
    final Map<String, Uri> files;
    try {
      j = jsonDecode(r.body) as Map<String, dynamic>;
      files = {
        for (final a in j['assets'] as List) (a as Map)['name'] as String: Uri.parse(a['browser_download_url'] as String)
      };
    } on Object {
      throw UpdateError("The update service gave an answer that Copyleaf can't read.");
    }
    final version = '${j['tag_name']}'.replaceFirst('v', '');
    if (j['draft'] == true || j['prerelease'] == true || !isNewer(version, current)) return null;
    final name = 'Copyleaf-$version-${phone ? 'Android.apk' : 'Windows.zip'}';
    final list = files['SHA256.txt'], url = files[name];
    if (list == null || url == null) throw UpdateError('Version $version is not complete yet.');
    final sums = await _get(list);
    if (sums.statusCode != 200) throw UpdateError('Version $version is not complete yet.');
    final hash = (await verifiedSums(sums.body, publicKey))[name];
    if (hash == null) throw UpdateError('Version $version is not complete yet.');
    return Update(version, name, url, hash);
  }

  /// Downloads into [folder], which holds nothing else. Returns the finished file.
  Future<File> download(Update u, Directory folder, {void Function(double part)? onProgress}) async {
    final file = File(p.join(folder.path, u.name));
    if (await file.exists() && '${await sha256.bind(file.openRead()).first}' == u.hash) return file;
    if (await folder.exists()) await folder.delete(recursive: true);
    await folder.create(recursive: true);
    final part = File('${file.path}.part');
    final out = part.openWrite();
    try {
      final r = await _client.send(http.Request('GET', u.url)..headers['User-Agent'] = 'Copyleaf').timeout(_wait);
      if (r.statusCode != 200) throw UpdateError("The update can't be downloaded now.");
      var done = 0;
      await out.addStream(r.stream.timeout(_wait).map((b) {
        done += b.length;
        if (done > _largest) throw UpdateError('The update is too large.');
        if (r.contentLength case final all? when all > 0) onProgress?.call(done / all);
        return b;
      }));
      await out.close();
    } on UpdateError {
      await out.close().catchError((Object _) {});
      rethrow;
    } on Exception {
      await out.close().catchError((Object _) {});
      throw UpdateError("The download didn't finish.");
    }
    if ('${await sha256.bind(part.openRead()).first}' != u.hash) {
      await part.delete();
      throw UpdateError("The download is damaged, so it isn't installed.");
    }
    return part.rename(file.path);
  }

  /// Unpacks the Windows download next to it and returns the folder.
  static Future<String> unpack(File zip) async {
    final to = '${p.withoutExtension(zip.path)}-files';
    final dir = Directory(to);
    if (await dir.exists()) await dir.delete(recursive: true);
    final path = zip.path;
    await Isolate.run(() => extractFileToDisk(path, to));
    return to;
  }

  void close() => _client.close();
}

/// Whether version [a] comes after [b]. Anything that isn't three numbers is never newer.
bool isNewer(String a, String b) {
  final pattern = RegExp(r'^(\d{1,6})\.(\d{1,6})\.(\d{1,6})$');
  final x = pattern.firstMatch(a), y = pattern.firstMatch(b);
  if (x == null || y == null) return false;
  for (var i = 1; i <= 3; i++) {
    final d = int.parse(x[i]!) - int.parse(y[i]!);
    if (d != 0) return d > 0;
  }
  return false;
}

const _mark = 'signature ';

/// The hashes by file name from a SHA256.txt whose last line is a valid signature.
Future<Map<String, String>> verifiedSums(String text, String publicKey) async {
  final all = text.replaceAll('\r\n', '\n');
  final at = all.lastIndexOf('\n$_mark') + 1;
  try {
    if (at == 0) throw const FormatException();
    final good = await x.Ed25519().verify(utf8.encode(all.substring(0, at)),
        signature: x.Signature(base64.decode(all.substring(at + _mark.length).trim()),
            publicKey: x.SimplePublicKey(base64.decode(publicKey), type: x.KeyPairType.ed25519)));
    if (!good) throw const FormatException();
  } on Object {
    throw UpdateError("The new version isn't signed by the Copyleaf project, so it isn't installed.");
  }
  return {
    for (final l in all.substring(0, at).split('\n'))
      if (RegExp(r'^([0-9a-f]{64})  (.+)$').firstMatch(l) case final m?) m[2]!: m[1]!
  };
}

/// Adds the signature line to the contents of a SHA256.txt.
Future<String> signSums(String text, List<int> seed) async {
  final body = '${text.replaceAll('\r\n', '\n').split('\n').where((l) => l.isNotEmpty && !l.startsWith(_mark)).join('\n')}\n';
  final s = await x.Ed25519().sign(utf8.encode(body), keyPair: await x.Ed25519().newKeyPairFromSeed(seed));
  return '$body$_mark${base64.encode(s.bytes)}\n';
}
