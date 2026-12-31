import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:copyleaf/core/store.dart';
import 'package:copyleaf/core/vault_crypto.dart';
import 'package:copyleaf/sync/dropbox.dart';
import 'package:copyleaf/sync/google_drive.dart';
import 'package:copyleaf/sync/oauth.dart';
import 'package:copyleaf/sync/onedrive.dart';
import 'package:copyleaf/sync/remote.dart';
import 'package:copyleaf/sync/sync_engine.dart';
import 'package:copyleaf/sync/webdav.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Just enough of the Drive API for the calls the app makes.
class FakeDrive {
  final files = <String, (String, Uint8List)>{};
  int n = 0;
  http.Client client() => MockClient((q) async {
        final path = q.url.path;
        if (path == '/token') return http.Response('{"access_token":"t","expires_in":3600}', 200);
        if (q.headers['Authorization'] != 'Bearer t') return http.Response('', 401);
        if (q.method == 'POST') {
          final s = latin1.decode(q.bodyBytes);
          final parts = s.split('--copyleaf-7f3a9c51');
          final meta = parts[1].split('\r\n\r\n')[1].trim();
          final start = s.indexOf('\r\n\r\n', s.indexOf('octet-stream')) + 4;
          final id = 'id${n++}';
          files[id] = ((jsonDecode(meta) as Map)['name'] as String,
              Uint8List.sublistView(q.bodyBytes, start, q.bodyBytes.length - '\r\n--copyleaf-7f3a9c51--'.length));
          return http.Response('{"id":"$id"}', 200);
        }
        if (path.endsWith('/files')) {
          final name = RegExp("name='(.*)'").firstMatch(q.url.queryParameters['q'] ?? '')?[1];
          final all = files.entries.where((e) => name == null || e.value.$1 == name).toList();
          // Two per page, to exercise paging.
          final from = int.parse(q.url.queryParameters['pageToken'] ?? '0');
          return http.Response(
              jsonEncode({
                'files': [for (final e in all.skip(from).take(2)) {'id': e.key, 'name': e.value.$1}],
                if (from + 2 < all.length) 'nextPageToken': '${from + 2}',
              }),
              200);
        }
        final id = path.split('/').last;
        if (q.method == 'DELETE') {
          return http.Response('', files.remove(id) == null ? 404 : 204);
        }
        final f = files[id];
        return f == null ? http.Response('', 404) : http.Response.bytes(f.$2, 200);
      });
}

/// The Dropbox calls the app makes. Like the real one, it answers 409 for most errors.
http.Client fakeDropbox(Map<String, Uint8List> files) => MockClient((q) async {
      final path = q.url.path;
      if (path == '/oauth2/token') return http.Response('{"access_token":"t","expires_in":14400}', 200);
      if (q.headers['Authorization'] != 'Bearer t') return http.Response('', 401);
      final content = q.url.host == 'content.dropboxapi.com';
      final arg = jsonDecode(content ? q.headers['Dropbox-API-Arg']! : q.body) as Map;
      final name = (arg['path'] as String? ?? '').replaceFirst('/', '');
      http.Response page(int from) => http.Response(
          jsonEncode({
            'entries': [for (final f in files.keys.skip(from).take(2)) {'.tag': 'file', 'name': f}],
            'cursor': '${from + 2}',
            'has_more': from + 2 < files.length,
          }),
          200);
      switch (path) {
        case '/2/files/list_folder':
          return page(0);
        case '/2/files/list_folder/continue':
          return page(int.parse(arg['cursor'] as String));
        case '/2/files/upload':
          if (files.containsKey(name)) return http.Response('{"error_summary":"path/conflict/file/"}', 409);
          files[name] = q.bodyBytes;
          return http.Response('{}', 200);
        case '/2/files/download' when files.containsKey(name):
          return http.Response.bytes(files[name]!, 200);
        case '/2/files/delete_v2' when files.remove(name) != null:
          return http.Response('{}', 200);
        default:
          return http.Response('{"error_summary":"path/not_found/"}', 409);
      }
    });

/// The Microsoft Graph calls the app makes, with a refresh token that changes on each use.
http.Client fakeOneDrive(Map<String, Uint8List> files) {
  var n = 0;
  return MockClient((q) async {
    if (q.url.host == 'login.microsoftonline.com') {
      return http.Response('{"access_token":"t","expires_in":3600,"refresh_token":"new${n++}"}', 200);
    }
    if (q.url.host == 'download.example') {
      expect(q.headers.containsKey('Authorization'), isFalse);
      return http.Response.bytes(files[q.url.pathSegments.last]!, 200);
    }
    if (q.headers['Authorization'] != 'Bearer t') return http.Response('', 401);
    if (q.url.path.endsWith('/children')) {
      final from = int.parse(q.url.queryParameters['skip'] ?? '0');
      return http.Response(
          jsonEncode({
            'value': [for (final f in files.keys.skip(from).take(2)) {'name': f, 'file': <String, Object>{}}],
            if (from + 2 < files.length)
              '@odata.nextLink': 'https://graph.microsoft.com/v1.0/me/drive/special/approot/children?skip=${from + 2}',
          }),
          200);
    }
    final name = q.url.path.split(':/')[1];
    switch (q.method) {
      case 'PUT':
        if (files.containsKey(name)) return http.Response('', 409);
        files[name] = q.bodyBytes;
        return http.Response('{}', 201);
      case 'DELETE':
        return http.Response('', files.remove(name) == null ? 404 : 204);
      default:
        return files.containsKey(name)
            ? http.Response('', 302, headers: {'location': 'https://download.example/$name'})
            : http.Response('', 404);
    }
  });
}

Future<HttpServer> webDavServer(Map<String, Uint8List> files) async {
  final server = await HttpServer.bind('127.0.0.1', 0);
  server.listen((q) async {
    final body = await q.fold(BytesBuilder(), (b, d) => b..add(d));
    final r = q.response, name = q.uri.pathSegments.last;
    if (q.headers.value('Authorization') != 'Basic ${base64.encode(utf8.encode('u:p'))}') {
      r.statusCode = 401;
    } else {
      switch (q.method) {
        case 'MKCOL':
          r.statusCode = 405;
        case 'PROPFIND':
          r.statusCode = 207;
          r.write('<d:multistatus xmlns:d="DAV:"><d:response><d:href>/dav/Copyleaf/</d:href></d:response>'
              '${files.keys.map((f) => '<d:response><d:href>/dav/Copyleaf/$f</d:href></d:response>').join()}</d:multistatus>');
        case 'PUT':
          files[name] = body.toBytes();
          r.statusCode = 201;
        case 'DELETE':
          r.statusCode = files.remove(name) == null ? 404 : 204;
        default:
          final f = files[name];
          r.statusCode = f == null ? 404 : 200;
          if (f != null) r.add(f);
      }
    }
    await r.close();
  });
  return server;
}

void main() {
  late Directory dir;
  final drive = FakeDrive();
  final davFiles = <String, Uint8List>{}, boxFiles = <String, Uint8List>{}, oneFiles = <String, Uint8List>{};
  bool has(Map<String, Uint8List> m, String s) => m.values.any((f) => latin1.decode(f).contains(s));
  late HttpServer dav;
  setUpAll(() async {
    dir = Directory.systemTemp.createTempSync('sync');
    dav = await webDavServer(davFiles);
  });
  tearDownAll(() async {
    dir.deleteSync(recursive: true);
    await dav.close();
  });

  final kinds = <String, (Remote Function(), bool Function(String))>{
    'folder': (() => FolderRemote(dir.path), (s) => dir.listSync().any((f) => latin1.decode((f as File).readAsBytesSync()).contains(s))),
    'drive': (() => GoogleDriveRemote('r', client: drive.client()), (s) => drive.files.values.any((f) => latin1.decode(f.$2).contains(s))),
    'dropbox': (() => DropboxRemote('r', client: fakeDropbox(boxFiles)), (s) => has(boxFiles, s)),
    'onedrive': (() => OneDriveRemote('r', client: fakeOneDrive(oneFiles)), (s) => has(oneFiles, s)),
    'webdav': (() => WebDavRemote('http://127.0.0.1:${dav.port}/dav', 'u', 'p'), (s) => davFiles.values.any((f) => latin1.decode(f).contains(s))),
  };

  for (final MapEntry(key: name, value: (make, contains)) in kinds.entries) {
    test('phone and PC stay equal over $name', () async {
      // Different device keys, as on real devices.
      final pc = await Store.open(':memory:', randomBytes(32), deviceName: 'PC', isPhone: false);
      final phone = await Store.open(':memory:', randomBytes(32), deviceName: 'Phone', isPhone: true);
      final a = SyncEngine(pc, make(), await SyncEngine.unlock(make(), 'correct horse'));
      await expectLater(SyncEngine.unlock(make(), 'wrong horse'), throwsA(isA<SyncError>()));
      final b = SyncEngine(phone, make(), await SyncEngine.unlock(make(), 'correct horse'));
      List<String?> view(Store s) => s.list(const HistoryView()).map((c) => '${c.preview}|${c.device}|${c.onPhone}|${c.pinned}|${c.title}').toList();

      final x = await pc.add(textClip('from the pc'));
      final picture = randomBytes(200000);
      final png = await pc.add({'png': picture});
      await pc.add({'files': utf8.encode('C:\\a.txt')});
      await phone.add(textClip('from the phone'));
      final folder = await pc.addFolder('Bank');
      final secret = await pc.add(textClip('iban 123'), folder: folder);
      await pc.protectFolder(folder, 'pw');
      await a.run();
      await b.run();
      await a.run();
      expect(view(phone), containsAll(['from the pc|PC|false|false|', 'from the phone|Phone|true|false|']));
      expect(phone.list(const HistoryView()).length, 3);
      expect(pc.list(const HistoryView()).length, 4);
      expect((await phone.formats(png))['png'], picture);
      expect(contains('from the') || contains('iban') || contains('Bank'), isFalse);

      // The phone sees the protected folder and opens it with the same password.
      expect(phone.folder(folder)!.locked, isTrue);
      expect(phone.list(const EverythingView(), query: 'iban'), isEmpty);
      await phone.unlockFolder(folder, 'pw');
      expect(await phone.text(secret), 'iban 123');

      // The newest change wins, and a deletion travels too.
      await phone.setPinned(x, true);
      await Future<void>.delayed(const Duration(milliseconds: 5)); // The clock counts milliseconds.
      await pc.rename(x, 'Named');
      await a.run();
      await b.run();
      expect(phone.clip(x)!.title, 'Named');
      expect(phone.clip(x)!.pinned, isFalse);
      phone.delete([x]);
      await b.run();
      await a.run();
      expect(pc.clip(x), isNull);

      // Nothing left to do, and only one file per record.
      final still = await a.run();
      expect((still.received, still.sent, still.skipped), (0, 0, 0));
      final keys = (await make().list()).map((n) => n.split('.').first).toList();
      expect(keys.toSet().length, keys.length);

      // Removing the password reaches the other device.
      await pc.unprotectFolder(folder, 'pw');
      await a.run();
      await b.run();
      expect(phone.folder(folder)!.protected, isFalse);
      expect(await phone.text(secret), 'iban 123');
      pc.close();
      phone.close();
    });
  }

  test('bad addresses and passwords give a clear message', () async {
    expect(() => WebDavRemote('http://example.com', 'u', 'p'), throwsA(isA<SyncError>()));
    await expectLater(WebDavRemote('http://127.0.0.1:${dav.port}/dav', 'u', 'x').list(),
        throwsA(isA<SyncError>().having((e) => e.signedOut, 'signedOut', isTrue)));
  });

  test('a new refresh token is kept', () async {
    final kept = <String>[];
    await OneDriveRemote('r', client: fakeOneDrive({}), onNewToken: kept.add).list();
    expect(kept, ['new0']);
  });

  test('sign-in with a code waits for approval', () async {
    var asked = 0;
    final s = DeviceSignIn(OAuthService.microsoft, client: MockClient((q) async {
      if (q.url.path.endsWith('devicecode')) {
        return http.Response(
            '{"user_code":"AB12","device_code":"d","verification_uri":"https://microsoft.com/devicelogin","interval":0,"expires_in":900}', 200);
      }
      expect(q.bodyFields['device_code'], 'd');
      return asked++ < 2 ? http.Response('{"error":"authorization_pending"}', 400) : http.Response('{"refresh_token":"r"}', 200);
    }));
    final code = await s.start();
    expect((code.userCode, code.url.host), ('AB12', 'microsoft.com'));
    expect(await s.finish(code), 'r');
  });

  test('Dropbox sign-in sends the matching verifier', () async {
    late String verifier;
    final s = DropboxSignIn(client: MockClient((q) async {
      verifier = q.bodyFields['code_verifier']!;
      return q.bodyFields['code'] == 'good' ? http.Response('{"refresh_token":"r"}', 200) : http.Response('{}', 400);
    }));
    expect(await s.finish(' good '), 'r');
    expect(verifier.length, inInclusiveRange(43, 128));
    expect(s.url.queryParameters['code_challenge'], base64Url.encode(sha256.convert(ascii.encode(verifier)).bytes).replaceAll('=', ''));
    await expectLater(s.finish('bad'), throwsA(isA<SyncError>()));
  });
}
