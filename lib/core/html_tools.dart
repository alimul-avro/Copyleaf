/// Small, tolerant HTML handling for clipboard fragments.
library;

import 'package:markdown/markdown.dart' as md;

/// Tags that Markdown can express. Every other tag goes, but its text stays.
const _simple = {
  'p', 'br', 'hr', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'b', 'strong', 'i', 'em', 's', 'del', 'code', 'pre', //
  'blockquote', 'ul', 'ol', 'li', 'a', 'img', 'table', 'thead', 'tbody', 'tr', 'th', 'td',
};
const _drop = {'script', 'style', 'head', 'title', 'template', 'noscript'};
const _block = {
  'p', 'div', 'br', 'hr', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'pre', 'blockquote', 'ul', 'ol', 'li', 'table', 'tr', //
  'section', 'article', 'header', 'footer',
};

class _Token {
  _Token.text(this.text) : name = '', close = false, attrs = '';
  _Token.tag(this.name, this.close, this.attrs) : text = null;
  final String? text;
  final String name;
  final bool close;
  final String attrs;
}

final _tagStart = RegExp(r'<[A-Za-z/!?]');
final _nameEnd = RegExp(r'[^A-Za-z0-9]');

Iterable<_Token> _tokens(String s) sync* {
  String? skip;
  var i = 0;
  while (i < s.length) {
    final lt = s.indexOf(_tagStart, i);
    if (lt < 0) {
      if (skip == null) yield _Token.text(s.substring(i));
      return;
    }
    if (lt > i && skip == null) yield _Token.text(s.substring(i, lt));
    if (s.startsWith('<!--', lt)) {
      final e = s.indexOf('-->', lt);
      if (e < 0) return;
      i = e + 3;
      continue;
    }
    // The closing '>', ignoring any inside quoted values.
    var end = lt + 1;
    String? quote;
    while (end < s.length) {
      final c = s[end];
      if (quote != null) {
        if (c == quote) quote = null;
      } else if (c == '"' || c == "'") {
        quote = c;
      } else if (c == '>') {
        break;
      }
      end++;
    }
    if (end >= s.length) return;
    var body = s.substring(lt + 1, end);
    i = end + 1;
    final close = body.startsWith('/');
    if (close) body = body.substring(1);
    final n = body.indexOf(_nameEnd);
    final name = (n < 0 ? body : body.substring(0, n)).toLowerCase();
    if (skip != null) {
      if (close && name == skip) skip = null;
    } else if (!close && _drop.contains(name)) {
      skip = name;
    } else {
      yield _Token.tag(name, close, n < 0 ? '' : body.substring(n));
    }
  }
}

const _named = {
  'amp': '&', 'lt': '<', 'gt': '>', 'quot': '"', 'apos': "'", 'nbsp': '\u00a0', 'copy': '©', 'reg': '®', //
  'trade': '™', 'hellip': '…', 'mdash': '—', 'ndash': '–', 'lsquo': '‘', 'rsquo': '’', 'ldquo': '“', 'rdquo': '”',
  'bull': '•', 'middot': '·', 'euro': '€', 'pound': '£', 'times': '×',
};

String decodeEntities(String s) =>
    s.replaceAllMapped(RegExp(r'&(#[xX][0-9a-fA-F]{1,6}|#[0-9]{1,7}|[A-Za-z]{2,8});'), (m) {
      final e = m[1]!;
      if (!e.startsWith('#')) return _named[e] ?? m[0]!;
      final hex = e[1] == 'x' || e[1] == 'X';
      final code = int.parse(e.substring(hex ? 2 : 1), radix: hex ? 16 : 10);
      final valid = code > 0 && code <= 0x10ffff && (code < 0xd800 || code > 0xdfff);
      return valid ? String.fromCharCode(code) : m[0]!;
    });

String encodeEntities(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&#39;');

String htmlToText(String html) {
  final out = StringBuffer();
  var last = '\n'; // the last character written
  var pending = false; // a space waiting for the next word
  var pre = 0;
  void write(String s) {
    if (s.isEmpty) return;
    out.write(s);
    last = s[s.length - 1];
  }

  for (final t in _tokens(html)) {
    if (t.text != null) {
      final s = decodeEntities(t.text!);
      if (pre > 0) {
        write(s);
        continue;
      }
      for (final part in s.splitMapJoin(RegExp(r'[ \t\r\n\f]+'), onMatch: (_) => '\u0000').split('')) {
        if (part == '\u0000') {
          pending = true;
        } else {
          if (pending && last != '\n' && last != '\t') write(' ');
          pending = false;
          write(part == '\u00a0' ? ' ' : part);
        }
      }
      continue;
    }
    if (t.name == 'pre') pre = t.close ? (pre > 0 ? pre - 1 : 0) : pre + 1;
    if (t.name == 'td' || t.name == 'th') {
      if (t.close) write('\t');
      pending = false;
    } else if (_block.contains(t.name)) {
      pending = false;
      if (out.isNotEmpty && (t.name == 'br' || last != '\n')) write('\n');
      if (t.name == 'li' && !t.close) write('• ');
    }
  }
  return out.toString().replaceAll(RegExp(r'[ \t]+\n'), '\n').trim();
}

String? _attr(String attrs, String want) {
  for (final m in RegExp('''([^\\s=/"']+)(?:\\s*=\\s*("[^"]*"|'[^']*'|[^\\s]+))?''').allMatches(attrs)) {
    if (m[1]!.toLowerCase() != want) continue;
    final v = m[2] ?? '';
    return v.startsWith('"') || v.startsWith("'") ? v.substring(1, v.length - 1) : v;
  }
  return null;
}

/// Keeps only the formatting that Markdown has, and drops styles, classes and scripts.
String simplifyHtml(String html) {
  final out = StringBuffer();
  for (final t in _tokens(html)) {
    if (t.text != null) {
      out.write(t.text);
    } else if (_simple.contains(t.name)) {
      if (t.close) {
        out.write('</${t.name}>');
        continue;
      }
      out.write('<${t.name}');
      for (final a in switch (t.name) { 'a' => ['href'], 'img' => ['src', 'alt'], _ => <String>[] }) {
        final v = _attr(t.attrs, a);
        if (v == null) continue;
        final plain = decodeEntities(v);
        if (plain.trimLeft().toLowerCase().startsWith('javascript:')) continue;
        out.write(' $a="${encodeEntities(plain)}"');
      }
      out.write('>');
    } else if (t.close && t.name == 'div') {
      out.write('<br>');
    }
  }
  return out.toString().trim();
}

String markdownToHtml(String s) => md.markdownToHtml(s, extensionSet: md.ExtensionSet.gitHubFlavored);
