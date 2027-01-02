import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart' show Mac, SecretBox, SecretBoxAuthenticationError, SecretKey;
import 'package:cryptography/dart.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';

/// The size of the pieces that files are sent and checked in.
const pieceSize = 1 << 20;

/// Encryption (AES-256-GCM) and SHA-256 for files. Dart alone reaches 10 to 25 MB a second, less
/// than a home network, so the work goes to what Windows and Android come with.
abstract class Fast {
  static final Fast system = Platform.isWindows
      ? _WindowsFast()
      : Platform.isAndroid
          ? _AndroidFast()
          : DartFast();

  /// [count] must never repeat with the same key. Returns the data with its tag of 16 bytes.
  Future<Uint8List> seal(Uint8List key, int count, Uint8List data);

  /// Throws when the data was changed.
  Future<Uint8List> unseal(Uint8List key, int count, Uint8List data);
  Future<Uint8List> sha(Uint8List data);

  static Uint8List nonce(int count) =>
      (ByteData(12)..setUint32(4, count ~/ 0x100000000)..setUint32(8, count % 0x100000000)).buffer.asUint8List();
}

class ChangedData implements Exception {
  @override
  String toString() => 'The data was damaged on the way.';
}

/// The hash of a whole file: the hash of the hashes of its pieces. So pieces can be checked
/// one by one, and a transfer can go on where it stopped.
Uint8List rootOf(List<Uint8List> pieces) {
  final all = BytesBuilder(copy: false);
  pieces.forEach(all.add);
  return Uint8List.fromList(sha256.convert(all.takeBytes()).bytes);
}

/// Works everywhere, for tests and other systems.
class DartFast extends Fast {
  final _aes = DartAesGcm.with256bits();

  @override
  Future<Uint8List> seal(Uint8List key, int count, Uint8List data) async {
    final b = await _aes.encrypt(data, secretKey: SecretKey(key), nonce: Fast.nonce(count));
    return Uint8List(data.length + 16)..setAll(0, b.cipherText)..setAll(data.length, b.mac.bytes);
  }

  @override
  Future<Uint8List> unseal(Uint8List key, int count, Uint8List data) async {
    if (data.length < 16) throw ChangedData();
    final n = data.length - 16;
    try {
      return Uint8List.fromList(await _aes.decrypt(
          SecretBox(Uint8List.sublistView(data, 0, n), nonce: Fast.nonce(count), mac: Mac(Uint8List.sublistView(data, n))),
          secretKey: SecretKey(key)));
    } on SecretBoxAuthenticationError {
      throw ChangedData();
    }
  }

  @override
  Future<Uint8List> sha(Uint8List data) async => Uint8List.fromList(sha256.convert(data).bytes);
}

/// Runs on threads of its own in the Kotlin part, which uses the encryption of the processor.
class _AndroidFast extends Fast {
  static const _channel = BasicMessageChannel<ByteData>('copyleaf/fast', BinaryCodec());

  /// One byte for the job, 32 for the key, 12 for the number, then the data. The answer starts
  /// with one byte that says whether it worked.
  Future<Uint8List> _do(int job, Uint8List? key, int count, Uint8List data) async {
    final m = Uint8List(45 + data.length)..[0] = job;
    if (key != null) m.setAll(1, key);
    m
      ..setAll(33, Fast.nonce(count))
      ..setAll(45, data);
    final r = await _channel.send(ByteData.sublistView(m));
    if (r == null || r.lengthInBytes == 0 || r.getUint8(0) != 1) throw ChangedData();
    return Uint8List.sublistView(r, 1);
  }

  @override
  Future<Uint8List> seal(Uint8List key, int count, Uint8List data) => _do(0, key, count, data);
  @override
  Future<Uint8List> unseal(Uint8List key, int count, Uint8List data) => _do(1, key, count, data);
  @override
  Future<Uint8List> sha(Uint8List data) => _do(2, null, 0, data);
}

/// BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO
final class _GcmInfo extends Struct {
  @Uint32()
  external int size;
  @Uint32()
  external int version;
  external Pointer<Uint8> nonce;
  @Uint32()
  external int nonceSize;
  external Pointer<Uint8> aad;
  @Uint32()
  external int aadSize;
  external Pointer<Uint8> tag;
  @Uint32()
  external int tagSize;
  external Pointer<Uint8> macContext;
  @Uint32()
  external int macContextSize;
  @Uint32()
  external int aadTotal;
  @Uint64()
  external int dataTotal;
  @Uint32()
  external int flags;
}

typedef _CryptC = Int32 Function(
    Pointer<Void>, Pointer<Uint8>, Uint32, Pointer<_GcmInfo>, Pointer<Uint8>, Uint32, Pointer<Uint8>, Uint32, Pointer<Uint32>, Uint32);
typedef _CryptDart = int Function(
    Pointer<Void>, Pointer<Uint8>, int, Pointer<_GcmInfo>, Pointer<Uint8>, int, Pointer<Uint8>, int, Pointer<Uint32>, int);

/// The encryption that comes with Windows.
class _WindowsFast extends Fast {
  _WindowsFast() {
    final out = calloc<Pointer<Void>>();
    final aes = 'AES'.toNativeUtf16(), sha = 'SHA256'.toNativeUtf16();
    final mode = 'ChainingMode'.toNativeUtf16(), gcm = 'ChainingModeGCM'.toNativeUtf16();
    try {
      _check(_open(out, aes, nullptr, 0));
      _aes = out.value;
      _check(_set(_aes, mode, gcm.cast(), 32, 0));
      _check(_open(out, sha, nullptr, 0));
      _sha = out.value;
    } finally {
      calloc.free(out);
      [aes, sha, mode, gcm].forEach(malloc.free);
    }
  }

  static final _lib = DynamicLibrary.open('bcrypt.dll');
  static final _open = _lib.lookupFunction<Int32 Function(Pointer<Pointer<Void>>, Pointer<Utf16>, Pointer<Utf16>, Uint32),
      int Function(Pointer<Pointer<Void>>, Pointer<Utf16>, Pointer<Utf16>, int)>('BCryptOpenAlgorithmProvider');
  static final _set = _lib.lookupFunction<Int32 Function(Pointer<Void>, Pointer<Utf16>, Pointer<Uint8>, Uint32, Uint32),
      int Function(Pointer<Void>, Pointer<Utf16>, Pointer<Uint8>, int, int)>('BCryptSetProperty');
  static final _makeKey = _lib.lookupFunction<
      Int32 Function(Pointer<Void>, Pointer<Pointer<Void>>, Pointer<Uint8>, Uint32, Pointer<Uint8>, Uint32, Uint32),
      int Function(Pointer<Void>, Pointer<Pointer<Void>>, Pointer<Uint8>, int, Pointer<Uint8>, int, int)>('BCryptGenerateSymmetricKey');
  static final _endKey = _lib.lookupFunction<Int32 Function(Pointer<Void>), int Function(Pointer<Void>)>('BCryptDestroyKey');
  static final _encrypt = _lib.lookupFunction<_CryptC, _CryptDart>('BCryptEncrypt');
  static final _decrypt = _lib.lookupFunction<_CryptC, _CryptDart>('BCryptDecrypt');
  static final _hash = _lib.lookupFunction<
      Int32 Function(Pointer<Void>, Pointer<Uint8>, Uint32, Pointer<Uint8>, Uint32, Pointer<Uint8>, Uint32),
      int Function(Pointer<Void>, Pointer<Uint8>, int, Pointer<Uint8>, int, Pointer<Uint8>, int)>('BCryptHash');

  late final Pointer<Void> _aes, _sha;

  // One call at a time uses these, because nothing in between waits.
  Pointer<Uint8> _buffer = nullptr;
  int _room = 0;
  Pointer<Uint8> _space(int n) {
    if (n > _room) {
      if (_room > 0) malloc.free(_buffer);
      _buffer = malloc<Uint8>(n);
      _room = n;
    }
    return _buffer;
  }

  static void _check(int status) {
    if (status != 0) throw OSError('Windows encryption', status);
  }

  Uint8List _crypt(bool seal, Uint8List key, int count, Uint8List data) {
    if (!seal && data.length < 16) throw ChangedData();
    final n = seal ? data.length : data.length - 16;
    // Room for the data, the tag, the number and the key.
    final at = _space(n + 64), tag = at + n, nonce = at + (n + 16), secret = at + (n + 28);
    at.asTypedList(n + 64).setAll(0, data);
    nonce.asTypedList(12).setAll(0, Fast.nonce(count));
    secret.asTypedList(32).setAll(0, key);
    final handle = calloc<Pointer<Void>>(), info = calloc<_GcmInfo>(), done = calloc<Uint32>();
    try {
      _check(_makeKey(_aes, handle, nullptr, 0, secret, 32, 0));
      info.ref
        ..size = sizeOf<_GcmInfo>()
        ..version = 1
        ..nonce = nonce
        ..nonceSize = 12
        ..tag = tag
        ..tagSize = 16;
      final status = (seal ? _encrypt : _decrypt)(handle.value, at, n, info, nullptr, 0, at, n, done, 0);
      if (!seal && status != 0) throw ChangedData();
      _check(status);
      return Uint8List.fromList(at.asTypedList(seal ? n + 16 : n));
    } finally {
      if (handle.value != nullptr) _endKey(handle.value);
      secret.asTypedList(32).fillRange(0, 32, 0);
      calloc
        ..free(handle)
        ..free(info)
        ..free(done);
    }
  }

  @override
  Future<Uint8List> seal(Uint8List key, int count, Uint8List data) async => _crypt(true, key, count, data);
  @override
  Future<Uint8List> unseal(Uint8List key, int count, Uint8List data) async => _crypt(false, key, count, data);
  @override
  Future<Uint8List> sha(Uint8List data) async {
    final at = _space(data.length + 32);
    at.asTypedList(data.length).setAll(0, data);
    _check(_hash(_sha, nullptr, 0, at, data.length, at + data.length, 32));
    return Uint8List.fromList((at + data.length).asTypedList(32));
  }
}
