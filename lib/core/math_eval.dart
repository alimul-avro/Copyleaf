import 'dart:math' as math;

/// Evaluates arithmetic such as `2*(3+4)^2 - 10%3`. Null when it isn't a calculation.
double? evaluate(String s) {
  final clean = s
      .replaceAll(RegExp(r'[\s,]'), '')
      .replaceAll(RegExp('[×·]'), '*')
      .replaceAll('÷', '/')
      .replaceAll(RegExp('[−–]'), '-')
      .replaceAll(RegExp(r'=+$'), '');
  final p = _Parser(clean);
  final v = p.sum();
  return v != null && p.i == clean.length && v.isFinite ? v : null;
}

String formatNumber(double v) {
  // 12 digits hide binary noise such as 0.1 + 0.2.
  var s = v.toStringAsPrecision(12);
  if (!s.contains('e') && s.contains('.')) s = s.replaceAll(RegExp(r'\.?0+$'), '');
  return s;
}

class _Parser {
  _Parser(this.s);
  final String s;
  int i = 0;
  int depth = 0;

  bool eat(String c) {
    if (i < s.length && s[i] == c) {
      i++;
      return true;
    }
    return false;
  }

  double? sum() {
    var v = product();
    while (v != null) {
      if (eat('+')) {
        final r = product();
        v = r == null ? null : v + r;
      } else if (eat('-')) {
        final r = product();
        v = r == null ? null : v - r;
      } else {
        break;
      }
    }
    return v;
  }

  double? product() {
    var v = unary();
    while (v != null) {
      if (eat('*')) {
        final r = unary();
        v = r == null ? null : v * r;
      } else if (eat('/')) {
        final r = unary();
        v = r == null ? null : v / r;
      } else if (eat('%')) {
        final r = unary();
        v = r == null || r == 0 ? null : v.remainder(r);
      } else {
        break;
      }
    }
    return v;
  }

  double? unary() {
    // Bounds recursion, so a clip of a million brackets can't overflow the stack.
    if (++depth > 200) return null;
    double? v;
    if (eat('-')) {
      final r = unary();
      v = r == null ? null : -r;
    } else if (eat('+')) {
      v = unary();
    } else {
      v = power();
    }
    depth--;
    return v;
  }

  double? power() {
    double? base;
    if (eat('(')) {
      base = sum();
      if (!eat(')')) return null;
    } else {
      final m = RegExp(r'[0-9.]+').matchAsPrefix(s, i);
      if (m == null) return null;
      i = m.end;
      base = double.tryParse(m[0]!);
    }
    if (base == null || !eat('^')) return base;
    final e = unary();
    return e == null ? null : math.pow(base, e).toDouble();
  }
}
