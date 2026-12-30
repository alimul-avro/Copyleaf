import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'remote.dart';

/// Any WebDAV storage, such as Nextcloud or Koofr.
class WebDavRemote extends Remote {
  WebDavRemote(String url, String user, String password, {http.Client? client})
      : _base = Uri.parse(url.trim().endsWith('/') ? url.trim() : '${url.trim()}/'),
        _auth = 'Basic ${base64.encode(utf8.encode('$user:$password'))}',
        _http = client ?? http.Client() {
    final local = {'localhost', '127.0.0.1'}.contains(_base.host);
    if (_base.host.isEmpty || (_base.scheme != 'https' && !(local && _base.scheme == 'http'))) {
      throw SyncError('Enter a WebDAV address that starts with https://');
    }
  }
  final Uri _base;
  final String _auth;
  final http.Client _http;
  bool _ready = false;

  Uri get _dir => _base.resolve('Copyleaf/');

  Future<http.Response> _send(String method, Uri url, {Uint8List? body, Map<String, String> headers = const {}}) async {
    final req = http.Request(method, url)
      ..followRedirects = false
      ..headers.addAll({'Authorization': _auth, ...headers});
    if (body != null) req.bodyBytes = body;
    final http.Response r;
    try {
      r = await http.Response.fromStream(await _http.send(req).timeout(const Duration(seconds: 60)));
    } on Exception catch (e) {
      if (e is SocketException || e is http.ClientException || '$e'.contains('TimeoutException')) {
        throw SyncError("Can't reach ${_base.host}. Check the internet connection.");
      }
      rethrow;
    }
    if (r.statusCode == 401 || r.statusCode == 403) {
      throw SyncError('${_base.host} refused the user name or password.', signedOut: true);
    }
    if (r.statusCode == 507) throw SyncError('Your storage at ${_base.host} is full.');
    return r;
  }

  Never _fail(http.Response r) =>
      throw SyncError('${_base.host} answered with an error (${r.statusCode}). Check the WebDAV address.');

  Future<void> _open() async {
    if (_ready) return;
    final r = await _send('MKCOL', _dir);
    // 405 means that the folder is already there.
    if (r.statusCode != 201 && r.statusCode != 405 && r.statusCode != 200) _fail(r);
    _ready = true;
  }

  @override
  Future<Set<String>> list() async {
    await _open();
    final r = await _send('PROPFIND', _dir,
        headers: {'Depth': '1', 'Content-Type': 'application/xml'},
        body: utf8.encode('<?xml version="1.0"?><propfind xmlns="DAV:"><prop><resourcetype/></prop></propfind>'));
    if (r.statusCode != 207) _fail(r);
    final hrefs = RegExp(r'<(?:[\w-]+:)?href[^>]*>\s*([^<]+?)\s*</').allMatches(utf8.decode(r.bodyBytes));
    return {
      for (final m in hrefs)
        if (!m[1]!.endsWith('/')) Uri.decodeComponent(m[1]!.split('/').last)
    };
  }

  @override
  Future<Uint8List?> get(String name) async {
    await _open();
    final r = await _send('GET', _dir.resolve(name));
    if (r.statusCode == 404) return null;
    if (r.statusCode != 200) _fail(r);
    return r.bodyBytes;
  }

  @override
  Future<void> put(String name, Uint8List data) async {
    await _open();
    final r = await _send('PUT', _dir.resolve(name),
        body: data, headers: {'Content-Type': 'application/octet-stream'});
    if (r.statusCode ~/ 100 != 2) _fail(r);
  }

  @override
  Future<void> delete(String name) async {
    final r = await _send('DELETE', _dir.resolve(name));
    if (r.statusCode ~/ 100 != 2 && r.statusCode != 404) _fail(r);
  }

  @override
  void close() => _http.close();
}
