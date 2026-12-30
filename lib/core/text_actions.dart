import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'html_tools.dart';
import 'math_eval.dart';
import 'title_case.dart';

class ActionError implements Exception {
  ActionError(this.message);
  final String message;
  @override
  String toString() => message;
}

enum ActionGroup { capitalization, convert, cleanUp, order }

class TextAction {
  const TextAction(this.group, this.name, this.run);
  final ActionGroup group;
  final String name;
  final String Function(String) run;
}

String _md5(String s) => md5.convert(utf8.encode(s)).toString();

final textActions = <TextAction>[
  TextAction(ActionGroup.capitalization, 'UPPERCASE', (s) => s.toUpperCase()),
  TextAction(ActionGroup.capitalization, 'lowercase', (s) => s.toLowerCase()),
  const TextAction(ActionGroup.capitalization, 'Sentence case', sentenceCase),
  const TextAction(ActionGroup.capitalization, 'First Letters', firstLetters),
  TextAction(ActionGroup.capitalization, 'Title, AP style', (s) => titleCase(s, TitleStyle.ap)),
  TextAction(ActionGroup.capitalization, 'Title, APA style', (s) => titleCase(s, TitleStyle.apa)),
  TextAction(ActionGroup.capitalization, 'Title, Chicago style', (s) => titleCase(s, TitleStyle.chicago)),
  TextAction(ActionGroup.convert, 'Encode Base64', (s) => base64.encode(utf8.encode(s))),
  const TextAction(ActionGroup.convert, 'Decode Base64', decodeBase64),
  const TextAction(ActionGroup.convert, 'Encode for a URL', Uri.encodeComponent),
  const TextAction(ActionGroup.convert, 'Decode a URL', decodeUrl),
  const TextAction(ActionGroup.convert, 'Encode HTML', encodeEntities),
  const TextAction(ActionGroup.convert, 'Decode HTML', decodeEntities),
  const TextAction(ActionGroup.convert, 'Markdown to HTML', markdownToHtml),
  const TextAction(ActionGroup.convert, 'MD5 hash', _md5),
  TextAction(ActionGroup.convert, 'MD5 hash, uppercase', (s) => _md5(s).toUpperCase()),
  const TextAction(ActionGroup.convert, 'Calculate', calculate),
  const TextAction(ActionGroup.convert, 'Extract email addresses', extractEmails),
  const TextAction(ActionGroup.cleanUp, 'Trim every line', trimLines),
  const TextAction(ActionGroup.cleanUp, 'Remove extra spaces', collapseSpaces),
  TextAction(ActionGroup.cleanUp, 'Remove all spaces', (s) => s.replaceAll(RegExp(r'\s+'), '')),
  const TextAction(ActionGroup.cleanUp, 'Remove line breaks', removeLineBreaks),
  TextAction(ActionGroup.cleanUp, 'Spaces to hyphens', (s) => s.replaceAll(' ', '-')),
  TextAction(ActionGroup.cleanUp, 'Spaces to underscores', (s) => s.replaceAll(' ', '_')),
  TextAction(ActionGroup.cleanUp, 'Hyphens to spaces', (s) => s.replaceAll('-', ' ')),
  TextAction(ActionGroup.cleanUp, 'Hyphens to underscores', (s) => s.replaceAll('-', '_')),
  TextAction(ActionGroup.cleanUp, 'Underscores to spaces', (s) => s.replaceAll('_', ' ')),
  TextAction(ActionGroup.cleanUp, 'Underscores to hyphens', (s) => s.replaceAll('_', '-')),
  TextAction(ActionGroup.cleanUp, 'Remove underscores', (s) => s.replaceAll('_', '')),
  const TextAction(ActionGroup.cleanUp, 'Use "double quotes"', doubleQuotes),
  const TextAction(ActionGroup.cleanUp, "Use 'single quotes'", singleQuotes),
  TextAction(ActionGroup.order, 'Sort A to Z', (s) => _reorder(s, (v) => v..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase())))),
  TextAction(ActionGroup.order, 'Reverse', (s) => _reorder(s, (v) => v.reversed.toList())),
  TextAction(ActionGroup.order, 'Shuffle', (s) => _reorder(s, (v) => v..shuffle(Random.secure()))),
];

String decodeBase64(String s) {
  try {
    var t = s.replaceAll(RegExp(r'[\s=]'), '').replaceAll('-', '+').replaceAll('_', '/');
    t = t.padRight((t.length + 3) ~/ 4 * 4, '=');
    return utf8.decode(base64.decode(t));
  } on FormatException {
    throw ActionError("This isn't Base64 text.");
  }
}

String decodeUrl(String s) {
  try {
    return Uri.decodeComponent(s);
  } on ArgumentError {
    throw ActionError("This isn't valid URL-encoded text.");
  } on FormatException {
    throw ActionError("This isn't valid URL-encoded text.");
  }
}

String calculate(String s) {
  final v = evaluate(s);
  if (v == null) throw ActionError("This isn't a calculation.");
  return formatNumber(v);
}

final _wordChar = RegExp(r'[\p{L}\p{N}]', unicode: true);

String sentenceCase(String s) {
  var start = true;
  final out = StringBuffer();
  for (final c in s.toLowerCase().split('')) {
    if (_wordChar.hasMatch(c)) {
      out.write(start ? c.toUpperCase() : c);
      start = false;
    } else {
      if ('.!?\n'.contains(c)) start = true;
      out.write(c);
    }
  }
  return out.toString();
}

String firstLetters(String s) => s.replaceAllMapped(
    RegExp(r"(^|[^\p{L}\p{N}'’])(\p{L})", unicode: true), (m) => m[1]! + m[2]!.toUpperCase());

/// Works on lines when there are several, otherwise on comma-separated values.
String _reorder(String s, List<String> Function(List<String>) change) {
  final t = s.replaceAll('\r\n', '\n').replaceAll(RegExp(r'\n+$'), '');
  if (!t.contains('\n') && t.contains(',')) {
    return change(t.split(',').map((p) => p.trim()).toList()).join(', ');
  }
  return change(t.split('\n')).join('\n');
}

String trimLines(String s) => const LineSplitter().convert(s.trim()).map((l) => l.trim()).join('\n');
String collapseSpaces(String s) =>
    const LineSplitter().convert(s).map((l) => l.trim().replaceAll(RegExp(r'\s+'), ' ')).join('\n');
String removeLineBreaks(String s) =>
    const LineSplitter().convert(s).map((l) => l.trim()).where((l) => l.isNotEmpty).join(' ');

/// Apostrophes inside words stay.
String doubleQuotes(String s) => s
    .replaceAll('‘', '“')
    .replaceAllMapped(RegExp(r"(?<![\p{L}\p{N}])'|'(?![\p{L}\p{N}])", unicode: true), (_) => '"')
    .replaceAllMapped(RegExp(r'(?<![\p{L}\p{N}])’|’(?![\p{L}\p{N}])', unicode: true), (_) => '”');
String singleQuotes(String s) => s.replaceAll('"', "'").replaceAll('“', '‘').replaceAll('”', '’');

List<String> splitText(String s, String delimiter) {
  final d = delimiter.replaceAll(r'\n', '\n').replaceAll(r'\t', '\t');
  if (d.isEmpty) return [s];
  return s.replaceAll('\r\n', '\n').split(d).map((p) => p.trim()).where((p) => p.isNotEmpty).toList();
}

String randomString(int length, {bool upper = true, bool digits = true, bool special = false}) {
  final set = 'abcdefghijklmnopqrstuvwxyz'
      '${upper ? 'ABCDEFGHIJKLMNOPQRSTUVWXYZ' : ''}${digits ? '0123456789' : ''}'
      '${special ? r'!@#$%^&*()-_=+[]{};:,.?' : ''}';
  final r = Random.secure();
  return List.generate(length, (_) => set[r.nextInt(set.length)]).join();
}

class TextCount {
  TextCount(String s)
      : characters = s.replaceAll(RegExp(r'[\r\n]'), '').runes.length,
        words = s.split(RegExp(r'\s+')).where(_wordChar.hasMatch).length,
        lines = s.isEmpty ? 0 : const LineSplitter().convert(s).length;
  final int characters, words, lines;
}

final _email = RegExp(r'[\p{L}\p{N}._%+-]+@(?:[\p{L}\p{N}](?:[\p{L}\p{N}-]*[\p{L}\p{N}])?\.)+\p{L}{2,}', unicode: true);

List<String> emailsIn(String s) {
  final seen = <String>{};
  return _email.allMatches(s).map((m) => m[0]!).where((e) => seen.add(e.toLowerCase())).toList();
}

String extractEmails(String s) {
  final e = emailsIn(s);
  if (e.isEmpty) throw ActionError('There is no email address in this clip.');
  return e.join(', ');
}

const _fileEndings = {
  'txt', 'exe', 'png', 'jpg', 'pdf', 'doc', 'docx', 'rs', 'py', 'js', 'html', 'json', 'zip', 'md', 'dart', 'csv', //
};

/// The address, when the whole text is one web address or domain.
Uri? asUrl(String text) {
  final s = text.trim();
  if (s.isEmpty || s.length > 8000 || s.contains(RegExp(r'\s'))) return null;
  if (RegExp(r'^https?://[^/]', caseSensitive: false).hasMatch(s)) return Uri.tryParse(s);
  final m = RegExp(r'^(?:[\p{L}\p{N}-]+\.)+(\p{L}{2,})(?::\d+)?([/?#].*)?$', unicode: true).firstMatch(s);
  if (m == null || (m[2] == null && _fileEndings.contains(m[1]!.toLowerCase()))) return null;
  return Uri.tryParse('https://$s');
}

/// Text that is probably source code, shown in a fixed-width font.
bool looksLikeCode(String s) =>
    RegExp(r'^(git|npm|flutter|sudo|cd|SELECT|INSERT|UPDATE|import|const|def|class|function)\s').hasMatch(s) ||
    RegExp(r'[{};]\s*$').hasMatch(s) && s.contains(RegExp(r'[(){}=<>]'));

class WebTarget {
  const WebTarget(this.name, this._prefix);
  final String name;
  final String _prefix;
  Uri url(String s) => Uri.parse(_prefix.replaceFirst('%s', Uri.encodeComponent(s.trim())));
}

const searchTargets = [
  WebTarget('Google', 'https://www.google.com/search?q=%s'),
  WebTarget('Bing', 'https://www.bing.com/search?q=%s'),
  WebTarget('DuckDuckGo', 'https://duckduckgo.com/?q=%s'),
  WebTarget('YouTube', 'https://www.youtube.com/results?search_query=%s'),
  WebTarget('Wikipedia', 'https://en.wikipedia.org/w/index.php?search=%s'),
  WebTarget('Google Maps', 'https://www.google.com/maps/search/?api=1&query=%s'),
  WebTarget('Amazon', 'https://www.amazon.com/s?k=%s'),
  WebTarget('eBay', 'https://www.ebay.com/sch/i.html?_nkw=%s'),
  WebTarget('GitHub', 'https://github.com/search?q=%s'),
  WebTarget('Stack Overflow', 'https://stackoverflow.com/search?q=%s'),
  WebTarget('Reddit', 'https://www.reddit.com/search/?q=%s'),
];
const translateTargets = [
  WebTarget('Google Translate', 'https://translate.google.com/?sl=auto&op=translate&text=%s'),
  WebTarget('DeepL', 'https://www.deepl.com/translator#auto/en/%s'),
  WebTarget('Bing Translator', 'https://www.bing.com/translator?text=%s'),
];
