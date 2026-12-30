import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'oauth.dart';

/// The app's own folder in the person's Dropbox (Apps/Copyleaf).
class DropboxRemote extends OAuthRemote {
  DropboxRemote(String token, {super.client}) : super(OAuthService.dropbox, token);

  Future<http.Response> _call(String path, Object args) => send('POST', Uri.https('api.dropboxapi.com', '/2/files/$path'),
      body: utf8.encode(jsonEncode(args)), headers: {'Content-Type': 'application/json'});

  static bool _gone(http.Response r) => r.statusCode == 409 && r.body.contains('not_found');

  @override
  Future<Set<String>> list() async {
    final out = <String>{};
    var r = await _call('list_folder', {'path': '', 'limit': 2000});
    while (true) {
      if (r.statusCode != 200) fail(r);
      final j = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
      for (final e in j['entries'] as List) {
        if (e['.tag'] == 'file') out.add(e['name'] as String);
      }
      if (j['has_more'] != true) return out;
      r = await _call('list_folder/continue', {'cursor': j['cursor']});
    }
  }

  @override
  Future<Uint8List?> get(String name) async {
    final r = await send('POST', Uri.https('content.dropboxapi.com', '/2/files/download'),
        headers: {'Dropbox-API-Arg': jsonEncode({'path': '/$name'})});
    if (_gone(r)) return null;
    if (r.statusCode != 200) fail(r);
    return r.bodyBytes;
  }

  @override
  Future<void> put(String name, Uint8List data) async {
    final r = await send('POST', Uri.https('content.dropboxapi.com', '/2/files/upload'), body: data, headers: {
      'Content-Type': 'application/octet-stream',
      'Dropbox-API-Arg': jsonEncode({'path': '/$name', 'mode': 'add', 'mute': true}),
    });
    // Files never change, so one that is already there is as good. For the vault, the first
    // device wins.
    if (r.statusCode == 409 && r.body.contains('conflict')) return;
    if (r.statusCode != 200) fail(r);
  }

  @override
  Future<void> delete(String name) async {
    final r = await _call('delete_v2', {'path': '/$name'});
    if (r.statusCode != 200 && !_gone(r)) fail(r);
  }
}
