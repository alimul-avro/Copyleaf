import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

class ImageAction {
  const ImageAction(this.name, this._run);
  final String name;
  final img.Image Function(img.Image) _run;

  /// Runs away from the UI thread.
  Future<Uint8List> apply(Uint8List png) {
    final run = _run;
    return Isolate.run(() {
      final i = img.decodeImage(png);
      if (i == null) throw const FormatException('This picture cannot be read.');
      return img.encodePng(run(i.numChannels == 4 ? i : i.convert(numChannels: 4)), level: 1);
    });
  }
}

img.Image _shade(img.Image i, int by) {
  for (final p in i) {
    p
      ..r = (p.r + by).clamp(0, 255)
      ..g = (p.g + by).clamp(0, 255)
      ..b = (p.b + by).clamp(0, 255);
  }
  return i;
}

img.Image _scale(img.Image i, double f) => img.copyResize(i,
    width: (i.width * f).round().clamp(1, 30000),
    height: (i.height * f).round().clamp(1, 30000),
    interpolation: img.Interpolation.average);

img.Image _margin(img.Image i, int m) {
  final out = img.Image(width: i.width + 2 * m, height: i.height + 2 * m, numChannels: 4)
    ..clear(img.ColorRgba8(255, 255, 255, 255));
  return img.compositeImage(out, i, dstX: m, dstY: m);
}

// Top-level functions, because closures sent to an isolate must not capture anything.
final imageActions = <ImageAction>[
  const ImageAction('Grayscale', img.grayscale),
  ImageAction('Lighten', (i) => _shade(i, 51)),
  ImageAction('Darken', (i) => _shade(i, -51)),
  ImageAction('Blur', (i) => img.gaussianBlur(i, radius: 6)),
  ImageAction('Rotate right', (i) => img.copyRotate(i, angle: 90)),
  ImageAction('Rotate left', (i) => img.copyRotate(i, angle: 270)),
  ImageAction('Rotate 180°', (i) => img.copyRotate(i, angle: 180)),
  const ImageAction('Flip sideways', img.flipHorizontal),
  const ImageAction('Flip upside down', img.flipVertical),
  ImageAction('Half size', (i) => _scale(i, .5)),
  ImageAction('Quarter size', (i) => _scale(i, .25)),
  ImageAction('Add a white margin', (i) => _margin(i, 24)),
];
