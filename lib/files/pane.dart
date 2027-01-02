import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/features.dart';
import 'hub.dart';
import 'names.dart';

enum SortBy {
  name('Name'),
  size('Size'),
  modified('Date'),
  kind('Kind');

  const SortBy(this.label);
  final String label;
}

/// What one list of files shows: a folder, or the results of a search below it.
class Pane extends ChangeNotifier {
  Pane(this.hub, {this._spot = (device: null, path: '')}) : onChange = null {
    hub.addListener(_hubChanged);
    hub.ended.addListener(_jobEnded);
    sort = SortBy.values.asNameMap()[hub.m.setting('sort')] ?? SortBy.name;
    down = hub.m.setting('sortDown') == true;
    hidden = hub.m.setting('showHidden') == true;
    grid = hub.m.setting('grid') == true;
    unawaited(load());
  }

  /// Doesn't look into the folder itself. Something else sets [entries], and hears of changes.
  Pane.still(this.hub, this._spot, {required Future<void> Function() this.onChange}) {
    hub.addListener(_hubChanged);
    hub.ended.addListener(_jobEnded);
    sort = SortBy.size;
    down = true;
    hidden = true;
    grid = loading = false;
  }

  final Future<void> Function()? onChange;
  final FilesHub hub;
  Spot _spot;
  Spot get spot => _spot;
  final _back = <Spot>[], _forward = <Spot>[];
  bool get canBack => _back.isNotEmpty;
  bool get canForward => _forward.isNotEmpty;

  List<Root> roots = [];
  List<FileEntry> _all = [];

  /// What is shown, in order.
  List<FileEntry> entries = [];
  bool loading = true;
  FileProblem? problem;
  final selected = <String>{};
  String? _anchor;
  String? cursor;
  late SortBy sort;
  late bool down, hidden, grid;

  /// By the name of a folder. Null while it is counted.
  final sizes = <String, int?>{};

  /// The words that a search is for. Null without a search.
  String? query;
  FileKind? kind;
  int least = 0, seen = 0;
  bool searching = false, more = false;

  Stop _stop = Stop();
  bool _gone = false;
  int _turn = 0;

  @override
  void dispose() {
    _gone = true;
    _stop();
    hub.removeListener(_hubChanged);
    hub.ended.removeListener(_jobEnded);
    super.dispose();
  }

  void _say() {
    if (!_gone) notifyListeners();
  }

  bool _wasHere = false;
  void _hubChanged() {
    final here = _spot.device == null || hub.device(_spot.device)?.filesPort != null;
    // The device came back, or is ready to answer now.
    if (onChange == null && here && !_wasHere && problem != null) unawaited(load());
    _wasHere = here;
    _say();
  }

  void _jobEnded() {
    // Its source or its target may be this folder.
    final j = hub.ended.value;
    if (onChange != null || j == null || query != null || _spot.path.isEmpty) return;
    if (j.to == _spot.device || (j.move && j.from == _spot.device)) unawaited(load(quiet: true));
  }

  Future<void> go(Spot to, {bool remember = true}) {
    if (remember && to != _spot) {
      _back.add(_spot);
      _forward.clear();
    }
    _spot = to;
    query = null;
    kind = null;
    least = 0;
    selected.clear();
    _anchor = cursor = null;
    _all = entries = [];
    return load();
  }

  void back() {
    if (query != null) return unawaited(go(_spot, remember: false));
    if (!canBack) return;
    _forward.add(_spot);
    unawaited(go(_back.removeLast(), remember: false));
  }

  void forward() {
    if (!canForward) return;
    _back.add(_spot);
    unawaited(go(_forward.removeLast(), remember: false));
  }

  void up() {
    if (hub.parentOf(_spot) case final s?) unawaited(go(s));
  }

  /// [quiet] keeps what is shown until the new list is there.
  Future<void> load({bool quiet = false}) async {
    if (onChange case final tell?) return tell();
    if (query != null) return search(query!);
    _stop();
    final stop = _stop = Stop(), turn = ++_turn;
    if (!quiet) {
      loading = true;
      problem = null;
      sizes.clear();
      _say();
    }
    try {
      if (_spot.path.isEmpty) {
        final r = await hub.roots(_spot.device);
        if (turn != _turn) return;
        roots = r;
        _all = [];
      } else {
        final r = await hub.list(_spot);
        if (turn != _turn) return;
        _all = r;
      }
      problem = null;
    } on Object catch (e) {
      if (turn != _turn) return;
      problem = FileProblem.from(e);
      _all = [];
    }
    loading = false;
    arrange();
    unawaited(_count(stop));
  }

  /// Adds up the folders one after another, so that the first ones are ready soon.
  Future<void> _count(Stop stop) async {
    if (_spot.path.isEmpty || !hub.m.on(Feature.sizes) || !hub.budget.sizes) return;
    final s = _spot;
    for (final e in entries.where((e) => e.dir && !e.link).take(300).toList()) {
      if (stop.stopped || _gone || hub.budget.why.isNotEmpty) return;
      if (sizes[e.name] != null) continue;
      try {
        final r = await hub.call(s.device, 'size', {'path': hub.below(s, e.name).path}, stop: stop, background: true) as Map;
        if (stop.stopped || _gone) return;
        sizes[e.name] = r['size'] as int;
        sort == SortBy.size ? arrange() : _say();
      } on Object catch (x) {
        if (stop.stopped || FileProblem.from(x).kind == 'away') return;
      }
    }
  }

  int sizeOf(FileEntry e) => e.dir ? sizes[e.name] ?? 0 : e.size;

  void arrange() {
    entries = [
      for (final e in _all)
        if (hidden || !e.hidden) e
    ];
    final low = {for (final e in entries) e: e.name.toLowerCase()};
    int names(FileEntry a, FileEntry b) => natural(low[a]!, low[b]!);
    entries.sort((a, b) {
      if (a.dir != b.dir && sort != SortBy.size) return a.dir ? -1 : 1;
      final c = switch (sort) {
        SortBy.name => names(a, b),
        SortBy.size => sizeOf(a).compareTo(sizeOf(b)),
        SortBy.modified => a.modified.compareTo(b.modified),
        SortBy.kind => a.kind.index.compareTo(b.kind.index),
      };
      return c == 0 ? names(a, b) : down ? -c : c;
    });
    final there = {for (final e in entries) e.name};
    selected.retainAll(there);
    if (!there.contains(cursor)) cursor = null;
    _say();
  }

  /// "Photo 2" comes before "Photo 10".
  static int natural(String a, String b) {
    var i = 0, j = 0;
    bool digit(int c) => c >= 48 && c <= 57;
    while (i < a.length && j < b.length) {
      final x = a.codeUnitAt(i), y = b.codeUnitAt(j);
      if (digit(x) && digit(y)) {
        var m = i, n = j;
        while (m < a.length && digit(a.codeUnitAt(m))) {
          m++;
        }
        while (n < b.length && digit(b.codeUnitAt(n))) {
          n++;
        }
        final c = BigInt.parse(a.substring(i, m)).compareTo(BigInt.parse(b.substring(j, n)));
        if (c != 0) return c;
        i = m;
        j = n;
      } else {
        if (x != y) return x - y;
        i++;
        j++;
      }
    }
    return (a.length - i) - (b.length - j);
  }

  void sortBy(SortBy by) {
    down = by == sort ? !down : by == SortBy.size || by == SortBy.modified;
    sort = by;
    hub.m
      ..set('sort', by.name)
      ..set('sortDown', down);
    arrange();
  }

  void showHidden(bool v) {
    hub.m.set('showHidden', hidden = v);
    arrange();
  }

  void showGrid(bool v) {
    hub.m.set('grid', grid = v);
    _say();
  }

  // Searching

  /// Looks for names with all the words, below this folder.
  Future<void> search(String words, {bool fresh = false}) async {
    if (_spot.path.isEmpty) return;
    if (words.trim().isEmpty && kind == null && least == 0) return go(_spot, remember: false);
    _stop();
    final stop = _stop = Stop(), turn = ++_turn;
    query = words.trim();
    _all = entries = [];
    selected.clear();
    searching = true;
    loading = more = false;
    problem = null;
    seen = 0;
    _say();
    void take(Map<Object?, Object?> r) {
      if (turn != _turn) return;
      _all = [..._all, for (final j in r['found']! as List) FileEntry.fromJson(j as Map)];
      seen = r['seen'] as int? ?? seen;
      arrange();
    }

    try {
      final r = await hub.call(_spot.device, 'search', {'path': _spot.path, 'text': query, 'kind': ?kind?.name, 'least': least, 'fresh': fresh}, stop: stop, progress: take) as Map;
      if (turn != _turn) return;
      more = r['more'] == true;
      take(r);
    } on Object catch (e) {
      if (turn != _turn) return;
      final f = FileProblem.from(e);
      if (f.kind != 'stopped') problem = f;
    }
    searching = false;
    _say();
  }

  void stopSearch() {
    _stop();
    _turn++;
    searching = false;
    _say();
  }

  // Selecting

  void select(String name, {bool add = false, bool range = false}) {
    if (range && _anchor != null) {
      final a = entries.indexWhere((e) => e.name == _anchor), b = entries.indexWhere((e) => e.name == name);
      if (a >= 0 && b >= 0) {
        if (!add) selected.clear();
        selected.addAll([for (final e in entries.sublist(a < b ? a : b, (a < b ? b : a) + 1)) e.name]);
      }
    } else if (add) {
      if (!selected.remove(name)) selected.add(name);
      _anchor = name;
    } else {
      selected
        ..clear()
        ..add(name);
      _anchor = name;
    }
    cursor = name;
    _say();
  }

  void selectAll() {
    selected.addAll([for (final e in entries) e.name]);
    _say();
  }

  void clearSelection() {
    selected.clear();
    _say();
  }

  List<FileEntry> get chosen => [for (final e in entries) if (selected.contains(e.name)) e];

  Held hold(List<FileEntry> what, {required bool move}) =>
      Held(_spot, [for (final e in what) (path: hub.below(_spot, e.name).path, name: e.name.split('/').last, dir: e.dir)], move: move);

  // Changing

  Future<void> each(List<FileEntry> what, String op, Map<String, Object?> args) async {
    FileProblem? first;
    for (final e in what) {
      try {
        await hub.call(_spot.device, op, {...args, 'path': hub.below(_spot, e.name).path});
        _all = [for (final x in _all) if (x.name != e.name || op != 'delete') x];
      } on Object catch (x) {
        first ??= FileProblem.from(x);
      }
    }
    query == null ? await load(quiet: true) : arrange();
    if (first != null) throw first;
  }

  Future<void> makeFolder(String name) async {
    await hub.call(_spot.device, 'new', {'path': _spot.path, 'name': name});
    await load(quiet: true);
    if (!_gone) select(name);
  }

  Future<void> rename(FileEntry e, String name) async {
    await hub.call(_spot.device, 'rename', {'path': hub.below(_spot, e.name).path, 'name': name});
    await load(quiet: query == null);
    if (!_gone && query == null) select(name);
  }

  /// Counts one folder now, also when that doesn't happen by itself.
  Future<void> countNow(FileEntry e) async {
    sizes[e.name] = null;
    _say();
    try {
      final r = await hub.call(_spot.device, 'size', {'path': hub.below(_spot, e.name).path, 'fresh': true}, stop: _stop) as Map;
      sizes[e.name] = r['size'] as int;
    } finally {
      if (sizes[e.name] == null) sizes.remove(e.name);
      _say();
    }
  }
}
