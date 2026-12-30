/// Headline capitalization in the AP, APA and Chicago styles.
library;

enum TitleStyle { ap, apa, chicago }

const _always = {'a', 'an', 'the', 'at', 'by', 'in', 'of', 'off', 'on', 'per', 'to', 'up', 'via'};
const _shortConjunctions = {'and', 'but', 'for', 'nor', 'or', 'so', 'yet', 'as', 'if'};
const _chicago = {
  'and', 'but', 'for', 'or', 'nor', 'as', 'about', 'above', 'across', 'after', 'against', 'along', 'among', //
  'around', 'before', 'behind', 'below', 'beneath', 'beside', 'between', 'beyond', 'despite', 'down', 'during',
  'from', 'inside', 'into', 'like', 'near', 'onto', 'out', 'outside', 'over', 'past', 'since', 'through', 'toward',
  'under', 'until', 'upon', 'with', 'within', 'without',
};

bool _small(String w, TitleStyle style) =>
    _always.contains(w) ||
    (style == TitleStyle.chicago ? _chicago : _shortConjunctions).contains(w) ||
    // AP and APA capitalize every word of four letters or more.
    (style != TitleStyle.chicago && w == 'out');

final _letter = RegExp(r'[\p{L}\p{N}]', unicode: true);

String _capitalize(String w) {
  final i = w.indexOf(_letter);
  return i < 0 ? w : w.substring(0, i) + w[i].toUpperCase() + w.substring(i + 1);
}

String titleCase(String text, TitleStyle style) => text.split('\n').map((l) => _line(l, style)).join('\n');

String _line(String l, TitleStyle style) {
  final words = l.split(' ');
  final last = words.lastIndexWhere((w) => w.contains(_letter));
  final shouting = l == l.toUpperCase() && l != l.toLowerCase();
  var first = true;
  final out = <String>[];
  for (var i = 0; i < words.length; i++) {
    final w = words[i];
    final core = w.toLowerCase().replaceAll(RegExp(r'^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$', unicode: true), '');
    // Names such as iPhone and NASA keep their own capitals.
    final ownCase = !shouting && w.length > 1 && w.substring(1) != w.substring(1).toLowerCase();
    if (ownCase) {
      out.add(w);
    } else if (!first && i != last && _small(core, style)) {
      out.add(w.toLowerCase());
    } else {
      final parts = w.toLowerCase().split('-');
      out.add([
        for (var n = 0; n < parts.length; n++) n > 0 && _small(parts[n], style) ? parts[n] : _capitalize(parts[n])
      ].join('-'));
    }
    if (core.isNotEmpty) first = RegExp(r'[:.!?—]$').hasMatch(w);
  }
  return out.join(' ');
}
