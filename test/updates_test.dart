import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:copyleaf/core/updates.dart';
import 'package:copyleaf/core/version.dart';
import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  final seed = List.generate(32, (i) => i), other = List.filled(32, 9);
  late String key;
  late Directory dir;
  setUpAll(() async => key = base64.encode((await (await Ed25519().newKeyPairFromSeed(seed)).extractPublicKey()).bytes));
  setUp(() => dir = Directory.systemTemp.createTempSync('update'));
  tearDown(() => dir.deleteSync(recursive: true));

  final zip = ZipEncoder().encode(Archive()..addFile(ArchiveFile.string('data/x.txt', 'new')));
  Updater make({String tag = 'v0.2.1', List<int>? signer, List<int>? sent, bool pre = false}) {
    final sums = '${sha256.convert(zip)}  Copyleaf-0.2.1-Windows.zip\r\n${'0' * 64}  Copyleaf-0.2.1-Android.apk\r\n';
    return Updater(
        source: 'https://x/latest',
        publicKey: key,
        current: '0.2.0',
        client: MockClient((r) async => switch (r.url.path) {
              '/latest' => http.Response(
                  jsonEncode({
                    'tag_name': tag,
                    'prerelease': pre,
                    'assets': [
                      for (final n in ['SHA256.txt', 'Copyleaf-0.2.1-Windows.zip', 'Copyleaf-0.2.1-Android.apk'])
                        {'name': n, 'browser_download_url': 'https://x/$n'}
                    ]
                  }),
                  200),
              '/SHA256.txt' => http.Response(await signSums(sums, signer ?? seed), 200),
              '/Copyleaf-0.2.1-Windows.zip' => http.Response.bytes(sent ?? zip, 200),
              _ => http.Response('', 404),
            }));
  }

  test('The version is the same everywhere', () {
    expect(File('pubspec.yaml').readAsStringSync(), contains('\nversion: $appVersion+'));
  });

  test('Newer versions', () {
    expect(isNewer('0.10.0', '0.9.9'), true);
    expect(isNewer('0.2.0', '0.2.0'), false);
    expect(isNewer('0.1.9', '0.2.0'), false);
    expect(isNewer('1.0.0-beta', '0.2.0'), false);
    expect(isNewer('../1', '0.2.0'), false);
  });

  test('Finds, downloads and unpacks a new version', () async {
    final u = make(), found = (await u.check(phone: false))!;
    expect(found.version, '0.2.1');
    final file = await u.download(found, dir);
    expect(file.readAsBytesSync(), zip);
    expect(File('${await Updater.unpack(file)}/data/x.txt').readAsStringSync(), 'new');
    // A finished download is used again.
    expect((await make(sent: [1]).download(found, dir)).readAsBytesSync(), zip);
  });

  test('Ignores old versions and test versions', () async {
    expect(await make(tag: 'v0.2.0').check(phone: false), null);
    expect(await make(pre: true).check(phone: false), null);
    expect(await Updater(source: 'https://x/none', publicKey: key, client: MockClient((_) async => http.Response('', 404))).check(phone: true), null);
  });

  test('Refuses files that the project did not sign, and damaged ones', () async {
    await expectLater(make(signer: other).check(phone: false), throwsA(isA<UpdateError>()));
    await expectLater(verifiedSums('${'0' * 64}  a\n', key), throwsA(isA<UpdateError>()));
    final signed = await signSums('${'0' * 64}  a\n', seed);
    expect(await verifiedSums(signed, key), {'a': '0' * 64});
    await expectLater(verifiedSums('${'1' * 64}  b\n$signed', key), throwsA(isA<UpdateError>()));
    await expectLater(verifiedSums(signed, ''), throwsA(isA<UpdateError>()));
    final bad = make(sent: [1, 2, 3]), found = (await bad.check(phone: false))!;
    await expectLater(bad.download(found, dir), throwsA(isA<UpdateError>()));
    expect(dir.listSync(), isEmpty);
  });
}
