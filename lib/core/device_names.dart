/// The names that the person gave to devices. Every clip keeps the name that its device had when
/// it was copied, so this leads from those names to the one to show.
abstract final class DeviceNames {
  static Map<String, String> chosen = {};
  static String of(String name) => chosen[name] ?? name;

  /// [shown] gets the name [to], with all its clips.
  static void rename(String shown, String to) {
    for (final name in {shown, for (final e in chosen.entries) if (e.value == shown) e.key}) {
      chosen[name] = to;
    }
    chosen.removeWhere((name, shown) => name == shown);
  }

  /// A device changed its own name. A name that was chosen here stays.
  static void arrived(String old, String now) => of(old) == old ? rename(old, now) : chosen[now] = of(old);
}
