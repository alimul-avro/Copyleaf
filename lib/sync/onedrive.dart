import 'dart:convert';
import 'dart:typed_data';

import 'oauth.dart';

/// The app's own folder in the person's OneDrive (Apps/Copyleaf).
class OneDriveRemote extends OAuthRemote {
  OneDriveRemote(String token, {super.client, super.onNewToken}) : super(OAuthService.microsoft, token);

  static const _root = 'https://graph.microsoft.com/v1.0/me/drive/special/approot';

  @override
  Future<Set<String>> list() async {
    final out = <String>{};
    Uri? next = Uri.parse('$_root/children?\$select=name,file&\$top=1000');
    while (next != null) {
      // The next address comes from the answer. Never send the sign-in anywhere else.
      if (next.scheme != 'https' || next.host != 'graph.microsoft.com') throw StateError('unexpected host');
      final r = await send('GET', next);
      if (r.statusCode != 200) fail(r);
      final j = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
      for (final e in j['value'] as List) {
        if (e['file'] != null) out.add(e['name'] as String);
      }
      final link = j['@odata.nextLink'] as String?;
      next = link == null ? null : Uri.parse(link);
    }
    return out;
  }

  @override
  Future<Uint8List?> get(String name) async {
    var r = await send('GET', Uri.parse('$_root:/$name:/content'), redirects: false);
    if (r.statusCode == 302) r = await download(Uri.parse(r.headers['location']!));
    if (r.statusCode == 404) return null;
    if (r.statusCode != 200) fail(r);
    return r.bodyBytes;
  }

  @override
  Future<void> put(String name, Uint8List data) async {
    final r = await send('PUT', Uri.parse('$_root:/$name:/content?@microsoft.graph.conflictBehavior=fail'),
        body: data, headers: {'Content-Type': 'application/octet-stream'});
    // See DropboxRemote.put.
    if (r.statusCode == 409) return;
    if (r.statusCode != 200 && r.statusCode != 201) fail(r);
  }

  @override
  Future<void> delete(String name) async {
    final r = await send('DELETE', Uri.parse('$_root:/$name'));
    if (r.statusCode != 204 && r.statusCode != 404) fail(r);
  }
}
