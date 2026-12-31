import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:copyleaf/core/html_tools.dart';
import 'package:copyleaf/core/image_actions.dart';
import 'package:copyleaf/core/math_eval.dart';
import 'package:copyleaf/core/store.dart';
import 'package:copyleaf/core/text_actions.dart';
import 'package:copyleaf/core/title_case.dart';
import 'package:copyleaf/core/vault_crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

final key = Uint8List.fromList(List.filled(32, 7));
Future<Store> open(String path, {Uint8List? k}) => Store.open(path, k ?? key, deviceName: 'PC', isPhone: false);
List<String> ids(Store s, View v, [String q = '']) => s.list(v, query: q).map((c) => c.id).toList();
const history = HistoryView();

void main() {
  late Directory dir;
  late String path;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('copyleaf');
    path = '${dir.path}/c.db';
  });
  tearDown(() => dir.deleteSync(recursive: true));

  bool onDisk(String s) => dir.listSync().whereType<File>().any((f) => latin1.decode(f.readAsBytesSync()).contains(s));

  test('history dedupes, searches and survives a restart', () async {
    var s = await open(path);
    final a = await s.add(textClip('Hello World')), b = await s.add(textClip('second'));
    expect(ids(s, history), [b, a]);
    expect(await s.add(textClip('Hello World')), a);
    expect(ids(s, history), [a, b]);
    await s.rename(b, 'Greeting');
    expect(ids(s, history, 'world HELLO'), [a]);
    expect(onDisk('Hello World') || onDisk('Greeting'), isFalse);
    s.close();
    s = await open(path);
    expect(ids(s, history), [a, b]);
    expect(ids(s, history, 'greet'), [b]);
    expect(await s.text(a), 'Hello World');
    s.close();
    await expectLater(open(path, k: Uint8List(32)), throwsA(isA<WrongKey>()));
  });

  test('trimming keeps pinned and filed clips', () async {
    final s = await open(':memory:')..historyLimit = 3;
    final pin = await s.add(textClip('pin'));
    await s.setPinned(pin, true);
    final filed = await s.add(textClip('filed'));
    final f = await s.addFolder('F');
    await s.move(filed, f);
    for (var i = 0; i < 10; i++) {
      await s.add(textClip('n$i'));
    }
    expect(ids(s, history).length, 4);
    expect(ids(s, const PinnedView()), [pin]);
    s.clearHistory();
    expect(ids(s, history), [pin]);
    expect(ids(s, FolderView(f)), [filed]);
  });

  test('protected folder', () async {
    var s = await open(path);
    final f = await s.addFolder('Bank');
    final a = await s.add(textClip('secret one'), folder: f, title: 'iban');
    await s.protectFolder(f, 'pw');
    final b = await s.add(textClip('secret two'), folder: f);
    expect(ids(s, FolderView(f)), [b, a]);
    await s.lockFolder(f);
    expect(ids(s, const EverythingView()), isEmpty);
    await expectLater(s.add(textClip('x'), folder: f), throwsA(isA<StoreError>()));
    expect(() => s.deleteFolder(f), throwsA(isA<StoreError>()));
    s.close();
    s = await open(path);
    expect(s.folder(f)!.locked, isTrue);
    await expectLater(s.unlockFolder(f, 'no'), throwsA(isA<StoreError>()));
    await s.unlockFolder(f, 'pw');
    expect(await s.text(a), 'secret one');
    await s.move(b, null);
    await s.lockFolder(f);
    expect(await s.text(b), 'secret two');
    await s.unprotectFolder(f, 'pw');
    expect(await s.text(a), 'secret one');
    s.close();
  });

  test('lists keep their order and can be reordered', () async {
    final s = await open(':memory:');
    final l = await s.addFolder('List', isList: true);
    final x = [for (final t in ['a', 'b', 'a']) await s.add(textClip(t), folder: l)];
    expect(ids(s, FolderView(l)), x);
    await s.shift(FolderView(l), x[2], down: false);
    expect(ids(s, FolderView(l)), [x[0], x[2], x[1]]);
    s.deleteFolder(l);
    expect(ids(s, const EverythingView()), isEmpty);
  });

  test('large clips round-trip through the background worker', () async {
    final s = await open(':memory:');
    final big = randomBytes(300000);
    final id = await s.add({'png': big});
    expect((await s.formats(id))['png'], big);
  });

  test('html', () {
    expect(htmlToText('<style>x{}</style><p>Hi&nbsp;<b>there</b></p><p>a &lt; b</p>'), 'Hi there\na < b');
    expect(htmlToText('<ul><li>a</li><li>b</li></ul>'), '• a\n• b');
    expect(htmlToText('1 < 2 & 3 &bogus; é&#233;'), '1 < 2 & 3 &bogus; éé');
    expect(htmlToText("<a title='x>y'>z</a><p"), 'z');
    expect(simplifyHtml('<div class=x><span style="color:red"><b id="q">Hi</b></span> <a target=_blank href="http://a/?b&amp;c">l</a></div><script>x()</script>'),
        '<b>Hi</b> <a href="http://a/?b&amp;c">l</a><br>');
    expect(simplifyHtml('<a href="JavaScript:x">l</a>'), '<a>l</a>');
  });

  test('math', () {
    String? e(String s) => switch (evaluate(s)) { null => null, final v => formatNumber(v) };
    expect([e('2*(3+4)^2 - 10%3 ='), e('0.1+0.2'), e('-2^2'), e('2^3^2'), e('1,200 × 2')], ['97', '0.3', '-4', '512', '2400']);
    for (final bad in ['', '1/0', '2+', '(1', 'abc', '1 2x', '(' * 1000000]) {
      expect(evaluate(bad), isNull);
    }
  });

  test('title case', () {
    const s = 'the man with a plan: a walk between the iPhone and NASA to live for';
    expect(titleCase(s, TitleStyle.ap), 'The Man With a Plan: A Walk Between the iPhone and NASA to Live For');
    expect(titleCase(s, TitleStyle.chicago), 'The Man with a Plan: A Walk between the iPhone and NASA to Live For');
    expect(titleCase('STATE-OF-THE-ART "IDEAS"', TitleStyle.apa), 'State-of-the-Art "Ideas"');
  });

  test('text actions', () {
    String run(String name, String s) => textActions.firstWhere((a) => a.name == name).run(s);
    expect(run('Decode Base64', run('Encode Base64', 'é foo')), 'é foo');
    expect(() => run('Decode Base64', '@@@'), throwsA(isA<ActionError>()));
    expect(() => run('Decode a URL', '100%'), throwsA(isA<ActionError>()));
    expect(run('MD5 hash', 'abc'), '900150983cd24fb0d6963f7d28e17f72');
    expect(run('Sentence case', 'HELLO there. "how" ARE you?\nfine'), 'Hello there. "How" are you?\nFine');
    expect(run('First Letters', "don't stop-me"), "Don't Stop-Me");
    expect(run('Use "double quotes"', "'it's' ‘ok’"), '"it\'s" “ok”');
    expect(run('Sort A to Z', 'b\r\nA\nc\n'), 'A\nb\nc');
    expect(run('Reverse', 'a, b,c'), 'c, b, a');
    expect(splitText('a; b;;c', ';'), ['a', 'b', 'c']);
    expect(emailsIn('Bob <bob@x.co>, a@b, BOB@x.co; mailto:z.y@q.org.'), ['bob@x.co', 'z.y@q.org']);
    expect(asUrl('example.com/a').toString(), 'https://example.com/a');
    expect([asUrl('notes.txt'), asUrl('hi there.com'), asUrl('3.14')], [null, null, null]);
    final n = TextCount('one two\r\nthree');
    expect((n.words, n.lines, n.characters), (3, 2, 12));
  });

  test('image actions', () async {
    final png = img.encodePng(img.Image(width: 8, height: 4)..clear(img.ColorRgb8(10, 200, 30)));
    for (final a in imageActions) {
      final size = pngSize(await a.apply(png))!;
      expect(size, switch (a.name) {
        'Rotate right' || 'Rotate left' => (4, 8),
        'Half size' => (4, 2),
        'Quarter size' => (2, 1),
        'Add a white margin' => (56, 52),
        _ => (8, 4),
      }, reason: a.name);
    }
  });

  test('Older clips load in the background, without undoing what happens meanwhile', () async {
    final dir = Directory.systemTemp.createTempSync('many'), path = '${dir.path}/clips.db', key = randomBytes(32);
    var s = await Store.open(path, key, deviceName: 'PC', isPhone: false);
    for (var i = 0; i < 420; i++) {
      await s.add(textClip('clip $i'));
    }
    s.close();
    s = await Store.open(path, key, deviceName: 'PC', isPhone: false);
    expect(s.list(const HistoryView()), hasLength(300));
    expect(s.list(const HistoryView()).first.preview, 'clip 419');
    // The same text as an old clip that isn't loaded yet moves that one up.
    await s.add(textClip('clip 3'));
    s.delete([s.list(const HistoryView())[1].id]);
    await s.loaded;
    final all = s.list(const HistoryView());
    expect(all, hasLength(419));
    expect(all.first.preview, 'clip 3');
    expect(s.list(const HistoryView(), query: 'clip 41').map((c) => c.preview), [
      for (var i = 418; i >= 0; i--)
        if ('$i'.contains('41')) 'clip $i'
    ]);
    s.clearHistory();
    expect(s.list(const HistoryView()), isEmpty);
    s.close();
    dir.deleteSync(recursive: true);
  });
}
