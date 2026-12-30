import 'dart:convert';
import 'dart:typed_data';

import 'oauth.dart';

/// The app's hidden folder in the person's own Google Drive. Copyleaf can't see any of
/// their other files.
class GoogleDriveRemote extends OAuthRemote {
  GoogleDriveRemote(String token, {super.client}) : super(OAuthService.google, token);

  /// Drive allows several files with one name.
  final Map<String, List<String>> _ids = {};

  Future<void> _find([String? name]) async {
    if (name == null) _ids.clear();
    String? page;
    do {
      final r = await send(
          'GET',
          Uri.https('www.googleapis.com', '/drive/v3/files', {
            'spaces': 'appDataFolder',
            'pageSize': '1000',
            'orderBy': 'createdTime',
            'fields': 'nextPageToken,files(id,name)',
            'q': ?(name == null ? null : "name='$name'"),
            'pageToken': ?page,
          }));
      if (r.statusCode != 200) fail(r);
      final j = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
      for (final f in j['files'] as List) {
        final ids = _ids.putIfAbsent(f['name'] as String, () => []);
        if (!ids.contains(f['id'])) ids.add(f['id'] as String);
      }
      page = j['nextPageToken'] as String?;
    } while (page != null);
  }

  @override
  Future<Set<String>> list() async {
    await _find();
    return _ids.keys.toSet();
  }

  @override
  Future<Uint8List?> get(String name) async {
    if (!_ids.containsKey(name)) await _find(name);
    // The oldest one, so that all devices agree.
    final id = _ids[name]?.first;
    if (id == null) return null;
    final r = await send('GET', Uri.https('www.googleapis.com', '/drive/v3/files/$id', {'alt': 'media'}));
    if (r.statusCode == 404) return null;
    if (r.statusCode != 200) fail(r);
    return r.bodyBytes;
  }

  @override
  Future<void> put(String name, Uint8List data) async {
    const boundary = 'copyleaf-7f3a9c51';
    final body = BytesBuilder()
      ..add(utf8.encode('--$boundary\r\nContent-Type: application/json\r\n\r\n'
          '${jsonEncode({'name': name, 'parents': ['appDataFolder']})}\r\n'
          '--$boundary\r\nContent-Type: application/octet-stream\r\n\r\n'))
      ..add(data)
      ..add(utf8.encode('\r\n--$boundary--'));
    final r = await send('POST',
        Uri.https('www.googleapis.com', '/upload/drive/v3/files', {'uploadType': 'multipart', 'fields': 'id'}),
        body: body.toBytes(), headers: {'Content-Type': 'multipart/related; boundary=$boundary'});
    if (r.statusCode != 200) fail(r);
    // Look the vault up again after writing it: another device may have been first.
    if (name.startsWith('copyleaf-')) return;
    _ids.putIfAbsent(name, () => []).add((jsonDecode(r.body) as Map)['id'] as String);
  }

  @override
  Future<void> delete(String name) async {
    for (final id in _ids.remove(name) ?? const <String>[]) {
      final r = await send('DELETE', Uri.https('www.googleapis.com', '/drive/v3/files/$id'));
      if (r.statusCode != 204 && r.statusCode != 404) fail(r);
    }
  }
}
