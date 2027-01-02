import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

/// Questions to Windows that need no code of their own in the Windows part. Android answers the
/// same ones in Files.kt.
class WindowsInfo {
  static final _k = DynamicLibrary.open('kernel32.dll');
  static final _drives = _k.lookupFunction<Uint32 Function(), int Function()>('GetLogicalDrives');
  static final _kind = _k.lookupFunction<Uint32 Function(Pointer<Utf16>), int Function(Pointer<Utf16>)>('GetDriveTypeW');
  static final _label = _k.lookupFunction<
      Int32 Function(Pointer<Utf16>, Pointer<Utf16>, Uint32, Pointer<Void>, Pointer<Void>, Pointer<Void>, Pointer<Void>, Uint32),
      int Function(Pointer<Utf16>, Pointer<Utf16>, int, Pointer<Void>, Pointer<Void>, Pointer<Void>, Pointer<Void>, int)>('GetVolumeInformationW');
  static final _free = _k.lookupFunction<Int32 Function(Pointer<Utf16>, Pointer<Uint64>, Pointer<Uint64>, Pointer<Uint64>),
      int Function(Pointer<Utf16>, Pointer<Uint64>, Pointer<Uint64>, Pointer<Uint64>)>('GetDiskFreeSpaceExW');
  static final _power = _k.lookupFunction<Int32 Function(Pointer<Uint8>), int Function(Pointer<Uint8>)>('GetSystemPowerStatus');
  static final _memory = _k.lookupFunction<Int32 Function(Pointer<Uint8>), int Function(Pointer<Uint8>)>('GlobalMemoryStatusEx');
  static final _times = _k.lookupFunction<Int32 Function(Pointer<Uint64>, Pointer<Uint64>, Pointer<Uint64>),
      int Function(Pointer<Uint64>, Pointer<Uint64>, Pointer<Uint64>)>('GetSystemTimes');
  static final _attributes =
      _k.lookupFunction<Int32 Function(Pointer<Utf16>, Uint32), int Function(Pointer<Utf16>, int)>('SetFileAttributesW');
  static final _readAttributes = _k.lookupFunction<Uint32 Function(Pointer<Utf16>), int Function(Pointer<Utf16>)>('GetFileAttributesW');

  static T _with<T>(String s, T Function(Pointer<Utf16>) work) {
    final p = s.toNativeUtf16();
    try {
      return work(p);
    } finally {
      malloc.free(p);
    }
  }

  /// The drives that are there, such as `C:\`, with the name that the person gave them.
  static List<({String path, String name})> drives() {
    final bits = _drives(), out = <({String path, String name})>[];
    for (var i = 0; i < 26; i++) {
      if (bits & (1 << i) == 0) continue;
      final path = '${String.fromCharCode(65 + i)}:\\', kind = _with(path, _kind);
      if (kind < 2) continue; // Nothing in it.
      var name = '';
      // A network drive that is away would take long to answer.
      if (kind != 4) {
        final text = calloc<Uint16>(262).cast<Utf16>();
        final ok = _with(path, (p) => _label(p, text, 261, nullptr, nullptr, nullptr, nullptr, 0));
        if (ok != 0) name = text.toDartString();
        calloc.free(text);
        if (ok == 0) continue; // An empty card reader or disc drive.
      }
      out.add((path: path, name: name));
    }
    return out;
  }

  static ({int free, int total})? space(String path) {
    final n = calloc<Uint64>(3);
    try {
      return _with(path, (p) => _free(p, n, n + 1, n + 2)) == 0 ? null : (free: n.value, total: (n + 1).value);
    } finally {
      calloc.free(n);
    }
  }

  /// Hidden files and the ones that belong to Windows.
  static bool hidden(String path) {
    final a = _with(path, _readAttributes);
    return a != 0xffffffff && a & 6 != 0;
  }

  static void hide(String path) => _with(path, (p) => _attributes(p, 2));

  static List<int>? _lastTimes;

  /// The battery in percent (null without one), whether it charges, whether Windows saves
  /// battery, the free part of the memory, all memory, and how busy the processor was since the last call.
  static Map<String, Object?> condition() {
    final power = calloc<Uint8>(12), mem = calloc<Uint8>(64), times = calloc<Uint64>(3);
    try {
      mem.cast<Uint32>().value = 64;
      _power(power);
      _memory(mem);
      _times(times, times + 1, times + 2);
      final now = [times.value, (times + 1).value + (times + 2).value], last = _lastTimes;
      _lastTimes = now;
      final all = last == null ? 0 : now[1] - last[1];
      final battery = power[2], m = ByteData.sublistView(Uint8List.fromList(mem.asTypedList(64)));
      return {
        'battery': battery > 100 || power[1] & 128 != 0 ? null : battery,
        'charging': power[0] != 0,
        'saver': power[3] == 1,
        'memoryFree': 1 - m.getUint32(4, Endian.little) / 100,
        'memory': m.getUint64(8, Endian.little),
        'busy': all <= 0 ? 0.0 : 1 - (now[0] - last![0]) / all,
        'hot': false,
        'cores': Platform.numberOfProcessors,
      };
    } finally {
      calloc
        ..free(power)
        ..free(mem)
        ..free(times);
    }
  }
}
