import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:copyleaf/lang/engine.dart';
import 'package:copyleaf/lang/languages.dart';
import 'package:copyleaf/lang/translator.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final json = File('assets/languages/languages.json').readAsStringSync();
  final all = Languages(json);

  test('Every language has what it needs', () {
    expect(all.all.length, 58);
    expect(all.all.map((l) => l.code).toSet().length, 58);
    for (final l in all.all.skip(1)) {
      expect(l.to.length, inInclusiveRange(2, 3), reason: l.name);
      expect(l.from.length, inInclusiveRange(2, 3), reason: l.name);
    }
    final f = File('assets/languages/${all.bangla.reader.name}');
    expect('${sha256.convert(f.readAsBytesSync())}', all.bangla.reader.hash);
  });

  const samples = {
    'en': ['Save', 'Open the file', 'Settings', 'Where is the nearest train station?', 'Your order has been shipped'],
    'bn': ['আমি বাংলায় গান গাই', 'সেটিংস'],
    'es': ['¿Dónde está la estación de tren más cercana?', 'Tu pedido ha sido enviado y llegará mañana'],
    'fr': ['Où est la gare la plus proche ?', 'Votre commande a été expédiée et arrivera demain'],
    'de': ['Wo ist der nächste Bahnhof?', 'Ihre Bestellung wurde versandt und kommt morgen an'],
    'it': ['Dove si trova la stazione più vicina?', 'Il tuo ordine è stato spedito e arriverà domani'],
    'pt': ['Onde fica a estação de trem mais próxima?', 'O seu pedido foi enviado e chegará amanhã'],
    'nl': ['Waar is het dichtstbijzijnde treinstation?', 'Uw bestelling is verzonden en komt morgen aan'],
    'pl': ['Gdzie jest najbliższa stacja kolejowa?'],
    'tr': ['En yakın tren istasyonu nerede?', 'Siparişiniz kargoya verildi'],
    'vi': ['Nhà ga gần nhất ở đâu?'],
    'id': ['Di mana stasiun kereta terdekat?', 'Pesanan Anda telah dikirim dan akan tiba besok'],
    'ru': ['Где находится ближайшая станция?', 'Ваш заказ отправлен'],
    'uk': ['Де знаходиться найближча станція?', 'Ваше замовлення відправлено'],
    'ar': ['أين أقرب محطة قطار؟', 'تم شحن طلبك وسيصل غدا'],
    'ur': ['قریب ترین ٹرین اسٹیشن کہاں ہے؟'],
    'fa': ['نزدیکترین ایستگاه قطار کجاست؟'],
    'hi': ['निकटतम रेलवे स्टेशन कहाँ है?', 'आपका ऑर्डर भेज दिया गया है'],
    'mr': ['सर्वात जवळचे रेल्वे स्थानक कुठे आहे?'],
    'ja': ['最寄りの駅はどこですか？', 'ファイルを開く'],
    'zh': ['最近的火车站在哪里？', '打开文件'],
    'zh_hant': ['最近的火車站在哪裡？', '開啟檔案'],
    'ko': ['가장 가까운 기차역이 어디입니까?'],
    'th': ['สถานีรถไฟที่ใกล้ที่สุดอยู่ที่ไหน'],
    'ta': ['அருகிலுள்ள ரயில் நிலையம் எங்கே?'],
    'sv': ['Var ligger närmaste tågstation?', 'Din beställning har skickats och kommer fram i morgon'],
  };
  test('Recognizes a language from a few words', () {
    final wrong = [
      for (final MapEntry(:key, :value) in samples.entries)
        for (final s in value)
          if (all.detect(s)?.code != key) '$key: $s → ${all.detect(s)?.code}'
    ];
    expect(wrong, isEmpty);
    expect(all.detect('12:30 / 45%'), isNull);
  });

  ReadLine line(String s, double x, double y, double w, [double h = 20]) => ReadLine(s, 90, Rect.fromLTWH(x, y, w, h));
  test('Joins the lines of a sentence, but not a menu', () {
    final b = TextBlock.of([
      line('Long title', 0, 0, 200, 40), line('This sentence goes on', 0, 60, 300), line('in the next line.', 0, 84, 180), //
      line('File', 0, 150, 40), line('Edit the current page', 0, 174, 190), line('最近的火车', 0, 230, 190), line('站在哪里', 0, 254, 150),
    ]);
    expect(b.map((x) => x.text), ['Long title', 'This sentence goes on in the next line.', 'File', 'Edit the current page', '最近的火车站在哪里']);
  });

  group('Downloads', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('lang'));
    tearDown(() => dir.deleteSync(recursive: true));
    final data = List.generate(3000, (i) => i * 7 % 251);
    LangFile file(String hash) => LangFile('x.bin', 'https://example.com/x.gz', 100, data.length, hash);
    Translator with_(List<int> body, [int status = 200]) =>
        Translator(all, dir, client: MockClient((_) async => http.Response.bytes(body, status)));

    test('keeps a file that is right', () async {
      final f = file('${sha256.convert(data)}'), t = with_(gzip.encode(data)), parts = <double>[];
      expect(t.has(f), false);
      await t.get([f], progress: parts.add);
      expect(t.has(f), true);
      expect(parts.last, 1);
      expect(File('${dir.path}/x.bin').readAsBytesSync(), data);
    });
    test('refuses anything else', () async {
      final right = '${sha256.convert(data)}';
      for (final t in [with_(gzip.encode(data.reversed.toList())), with_(gzip.encode([...data, 1])), with_(data), with_([], 404)]) {
        final f = file(right);
        await expectLater(t.get([f]), throwsA(isA<LangError>()));
        expect(t.has(f), false);
        expect(dir.listSync(), isEmpty);
      }
    });
  });

  // Needs native/ built for this computer, and the files of Bangla and Japanese.
  // See native/README.md.
  final library = Platform.environment['LEAF_LIBRARY'], files = Platform.environment['LEAF_FILES'];
  group('The real engine', skip: library == null || files == null ? 'Set LEAF_LIBRARY and LEAF_FILES' : false, () {
    late Translator t;
    setUpAll(() {
      LangEngine.library = library;
      t = Translator(all, Directory(files!));
    });
    tearDownAll(() => t.close());

    test('translates between any two languages', () async {
      final en = all.english, bn = all.bangla, ja = all.of('ja')!;
      expect(t.missing(ja, bn), isEmpty);
      expect(await t.translate('আমি বাংলাদেশে থাকি।\nধন্যবাদ।', bn, en), allOf(contains('Bangladesh'), contains('\n')));
      expect(Languages.scriptOf(await t.translate('The train leaves at 10:45.', en, bn)), 'Bengali');
      expect(Languages.scriptOf(await t.translate('最寄りの駅はどこですか？', ja, bn)), 'Bengali');
      final mixed = await t.translateAll(['আমি বাংলাদেশে থাকি।', 'Thank you very much', '12:30'], bn, en);
      expect(mixed[0], contains('Bangladesh'));
      expect(mixed.sublist(1), [null, null]);
    });
    test('starts again after a rest, and reports damaged files', () async {
      await t.engine.close();
      expect(await t.translate('Thank you', all.english, all.bangla), isNotEmpty);
      await expectLater(t.engine.translate([(model: 'no', source: 'no', target: '')], ['a']), throwsA(isA<LangError>()));
      expect(await t.translate('Thank you', all.english, all.bangla), isNotEmpty);
    });
    test('reads an empty picture as nothing', () async {
      expect(await t.read(Pixels(Uint8List(200 * 100 * 4)..fillRange(0, 80000, 255), 200, 100), [all.english, all.bangla]), isEmpty);
    });
  });
}
