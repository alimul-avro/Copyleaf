// ignore_for_file: avoid_print
// Signs release\SHA256.txt, so that installed copies accept the release as an update.
//   dart run tool/sign.dart new  <key file>             makes the key and prints its public part
//   dart run tool/sign.dart sign <key file> <SHA256.txt>
// Keep the key file private and backed up. Without it, installed copies can't update.
import 'dart:convert';
import 'dart:io';

import 'package:copyleaf/core/updates.dart';
import 'package:cryptography/cryptography.dart';

Future<String> publicPart(List<int> seed) async =>
    base64.encode((await (await Ed25519().newKeyPairFromSeed(seed)).extractPublicKey()).bytes);

Future<void> main(List<String> args) async {
  if (args.length == 2 && args[0] == 'new') {
    final file = File(args[1]);
    if (file.existsSync()) throw StateError('${file.path} exists already. It is not replaced.');
    final seed = await (await Ed25519().newKeyPair()).extractPrivateKeyBytes();
    file.writeAsStringSync(base64.encode(seed), flush: true);
    print(await publicPart(seed));
  } else if (args.length == 3 && args[0] == 'sign') {
    final seed = base64.decode(File(args[1]).readAsStringSync().trim());
    final list = File(args[2]), key = await publicPart(seed);
    if (Updater.officialKey != key) throw StateError('This key does not belong to officialKey in lib/core/updates.dart.');
    list.writeAsStringSync(await signSums(list.readAsStringSync(), seed), flush: true);
    print('${(await verifiedSums(list.readAsStringSync(), key)).length} files signed');
  } else {
    stderr.writeln('See the first lines of tool/sign.dart.');
    exitCode = 2;
  }
}
