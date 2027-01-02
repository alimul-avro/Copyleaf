import 'dart:math';

/// How much of the device Copyleaf may use.
enum Preset {
  auto('Auto', 'Fits itself to this device, its battery and what else is running.'),
  lite('Ultra Lite', 'Uses as little as possible. For older PCs and simple phones.'),
  saver('Battery Saver', 'Waits with background work until the device charges.'),
  balanced('Balanced', 'Quick, without getting in the way.'),
  high('High Performance', 'Uses what a strong PC and a fast network can give.'),
  custom('Custom', 'You choose every part yourself.');

  const Preset(this.label, this.note);
  final String label, note;
}

/// What background work may take. It never turns a feature on or off.
class Budget {
  const Budget(
      {this.lanes = 3, this.rest = 4, this.sizes = true, this.thumbs = true, this.index = true, this.indexHours = 6, this.syncMinutes = 15, this.cache = 2000, this.pictures = 80, this.why = ''});
  Budget.fromJson(Map<Object?, Object?> j)
      : lanes = (j['lanes'] as int? ?? 3).clamp(1, 8),
        rest = (j['rest'] as int? ?? 4).clamp(0, 200),
        sizes = j['sizes'] != false,
        thumbs = j['thumbs'] != false,
        index = j['index'] != false,
        indexHours = (j['indexHours'] as int? ?? 6).clamp(1, 168),
        syncMinutes = (j['syncMinutes'] as int? ?? 15).clamp(0, 1440),
        cache = (j['cache'] as int? ?? 2000).clamp(0, 20000),
        pictures = (j['pictures'] as int? ?? 80).clamp(10, 400),
        why = j['why'] as String? ?? '';

  Map<String, Object?> toJson() => {
        'lanes': lanes, 'rest': rest, 'sizes': sizes, 'thumbs': thumbs, 'index': index, 'indexHours': indexHours, 'syncMinutes': syncMinutes, //
        'cache': cache, 'pictures': pictures, 'why': why,
      };

  /// Files that travel at once.
  final int lanes;

  /// Milliseconds of rest after every hundred files that are looked at in the background.
  final int rest;

  /// Whether folders in a list get their size, and pictures a small preview, by themselves.
  final bool sizes, thumbs;
  final bool index;
  final int indexHours;

  /// Zero is only by hand.
  final int syncMinutes;

  /// How many folder sizes, and how many megabytes of pictures, are remembered.
  final int cache, pictures;

  /// Why background work waits now. Empty when it doesn't.
  final String why;

  Budget because(String why) => Budget.fromJson({...toJson(), 'why': why});

  static const lite = Budget(lanes: 1, rest: 40, sizes: false, thumbs: false, index: false, indexHours: 48, syncMinutes: 60, cache: 200, pictures: 20);
  static const saver = Budget(lanes: 2, rest: 20, sizes: false, index: true, indexHours: 24, syncMinutes: 60, cache: 500, pictures: 40);
  static const balanced = Budget();
  static const high = Budget(lanes: 6, rest: 0, indexHours: 1, syncMinutes: 5, cache: 10000, pictures: 200);
}

/// The state of the device, as Windows or Android reports it.
class Condition {
  const Condition({this.battery, this.charging = true, this.saver = false, this.memoryFree = .5, this.memory = 8 << 30, this.busy = 0, this.hot = false, this.cores = 4});
  Condition.fromJson(Map<Object?, Object?> j)
      : battery = j['battery'] as int?,
        charging = j['charging'] != false,
        saver = j['saver'] == true,
        memoryFree = (j['memoryFree'] as num? ?? .5).toDouble(),
        memory = j['memory'] as int? ?? 8 << 30,
        busy = (j['busy'] as num? ?? 0).toDouble(),
        hot = j['hot'] == true,
        cores = j['cores'] as int? ?? 4;

  /// In percent. Null without a battery.
  final int? battery;
  final bool charging, saver, hot;

  /// Parts of one.
  final double memoryFree, busy;
  final int memory, cores;
}

/// Turns the choice of the person and the state of the device into a [Budget].
class Governor {
  Preset preset = Preset.auto;
  Budget custom = const Budget();
  Condition now = const Condition();
  bool phone = false;
  String _why = '';

  /// What Auto sees as the strength of this device.
  Budget get _fit {
    final gigabytes = now.memory / (1 << 30);
    if (now.cores <= 2 || gigabytes < 3) return Budget.lite;
    if (!now.charging && now.battery != null) return phone ? Budget.saver : Budget.balanced;
    if (!phone && now.cores >= 8 && gigabytes >= 15) return Budget.high;
    return Budget.balanced;
  }

  /// Waiting work goes on only when things are clearly better, so that it doesn't start and
  /// stop all the time.
  String _pause() {
    final was = _why.isNotEmpty, battery = now.battery;
    if (!now.charging && battery != null && battery < (was ? 25 : 20)) return 'the battery is low';
    if (now.saver && !now.charging) return 'your device saves battery';
    if (now.hot) return 'your device is warm';
    if (now.memoryFree < (was ? .12 : .08)) return 'the memory is almost full';
    if (now.busy > (was ? .6 : .85)) return 'your device is busy';
    return '';
  }

  Budget decide() {
    switch (preset) {
      case Preset.auto:
        return _fit.because(_why = _pause());
      case Preset.saver:
        return Budget.saver.because(_why = now.battery != null && !now.charging ? 'your device runs on battery' : '');
      case Preset.lite:
        return Budget.lite;
      case Preset.balanced:
        return Budget.balanced;
      case Preset.high:
        return Budget.high;
      case Preset.custom:
        return custom;
    }
  }

  /// Auto never uses more memory than a part of what the device has.
  int get pictureBytes => min(decide().pictures, max(20, now.memory ~/ (40 << 20))) << 20;
}
