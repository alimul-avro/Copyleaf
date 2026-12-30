import 'package:material_ui/material_ui.dart';

/// The colors of the Sprout design.
class Leaf extends ThemeExtension<Leaf> {
  const Leaf(this.bg, this.panel, this.line, this.text, this.muted, this.accent, this.onAccent, this.selected);
  final Color bg, panel, line, text, muted, accent, onAccent, selected;

  static const light = Leaf(Color(0xfff6f9f8), Color(0xffe8efed), Color(0xffcbd7d4), Color(0xff0c211d),
      Color(0xff4b635d), Color(0xff00705c), Color(0xffffffff), Color(0xffd2e8e2));
  static const dark = Leaf(Color(0xff0a1412), Color(0xff12211d), Color(0xff263a35), Color(0xffe8f3f0),
      Color(0xff97b0a9), Color(0xff4fd6b4), Color(0xff03201a), Color(0xff1b3a33));

  static Leaf of(BuildContext c) => Theme.of(c).extension<Leaf>()!;

  @override
  Leaf copyWith() => this;
  @override
  Leaf lerp(Leaf? other, double t) => t < .5 || other == null ? this : other;
}

const mono = TextStyle(fontFamily: 'IBM Plex Mono', fontSize: 13);

ThemeData leafTheme(Brightness b) {
  final c = b == Brightness.light ? Leaf.light : Leaf.dark;
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(10));
  const label = TextStyle(fontFamily: 'Instrument Sans', fontSize: 14, fontWeight: FontWeight.w600);
  return ThemeData(
    brightness: b,
    fontFamily: 'Instrument Sans',
    colorScheme: ColorScheme.fromSeed(seedColor: c.accent, brightness: b).copyWith(
        primary: c.accent, onPrimary: c.onAccent, surface: c.bg, onSurface: c.text, onSurfaceVariant: c.muted,
        outline: c.line, outlineVariant: c.line, surfaceContainerHigh: c.panel, surfaceContainer: c.panel,
        surfaceContainerLow: c.panel, secondaryContainer: c.selected, onSecondaryContainer: c.accent),
    scaffoldBackgroundColor: c.bg,
    dividerColor: c.line,
    splashFactory: InkSparkle.splashFactory,
    textTheme: Typography.material2021(platform: TargetPlatform.windows)
        .englishLike
        .merge(b == Brightness.light ? Typography.blackMountainView : Typography.whiteMountainView)
        .apply(fontFamily: 'Instrument Sans', bodyColor: c.text, displayColor: c.text)
        .copyWith(bodyMedium: TextStyle(fontFamily: 'Instrument Sans', fontSize: 14, height: 1.4, color: c.text)),
    filledButtonTheme:
        FilledButtonThemeData(style: FilledButton.styleFrom(shape: shape, textStyle: label, minimumSize: const Size(64, 42))),
    outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
            shape: shape, textStyle: label, foregroundColor: c.text, side: BorderSide(color: c.line), minimumSize: const Size(44, 42))),
    textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(shape: shape, textStyle: label)),
    inputDecorationTheme: InputDecorationThemeData(
      isDense: true,
      hintStyle: TextStyle(color: c.muted),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: c.line)),
      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: c.line)),
      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: c.accent, width: 2)),
    ),
    dialogTheme: DialogThemeData(backgroundColor: c.bg, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
    bottomSheetTheme: BottomSheetThemeData(backgroundColor: c.panel, showDragHandle: true),
    snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating, width: 340, backgroundColor: c.text, contentTextStyle: label.copyWith(color: c.bg), shape: shape),
    extensions: [c],
  );
}

/// Two leaves on one stem: the PC and the phone.
class LeafMark extends StatelessWidget {
  const LeafMark({super.key, this.size = 24});
  final double size;

  @override
  Widget build(BuildContext context) =>
      Semantics(label: 'Copyleaf', image: true, child: CustomPaint(size: Size.square(size), painter: _MarkPainter(Leaf.of(context))));
}

class _MarkPainter extends CustomPainter {
  _MarkPainter(this.c);
  final Leaf c;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 64);
    const r15 = Radius.circular(15), r17 = Radius.circular(17);
    canvas.drawLine(const Offset(32, 59), const Offset(32, 38), Paint()..color = c.text..strokeWidth = 6..strokeCap = StrokeCap.round);
    canvas.drawRRect(RRect.fromLTRBAndCorners(6, 22, 29, 45, topRight: r15, bottomLeft: r15), Paint()..color = c.text);
    canvas.drawRRect(RRect.fromLTRBAndCorners(35, 6, 58, 37, topLeft: r17, bottomRight: r17), Paint()..color = c.accent);
  }

  @override
  bool shouldRepaint(_MarkPainter old) => old.c != c;
}
