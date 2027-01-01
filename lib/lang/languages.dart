import 'dart:convert';
import 'dart:math' as math;

/// A file that a language needs. [path] is where it comes from, and [packed] its size there.
class LangFile {
  const LangFile(this.name, this.path, this.packed, this.size, this.hash);
  final String name, path, hash;
  final int packed, size;
  bool get zipped => path.endsWith('.gz');
}

class Language {
  const Language(this.code, this.name, this.own, this.script, this.reader, this.to, this.from, this._rank);
  final String code, name;

  /// What its speakers call it.
  final String own;
  final String script;

  /// What reads it in a picture.
  final LangFile reader;

  /// What translates from English [to] it, and [from] it to English. Empty for English.
  final List<LangFile> to, from;
  final Map<String, int> _rank;

  /// Languages that are written without spaces between words.
  bool get spaced => !const {'Han', 'Kana', 'Thai'}.contains(script);
  bool get rightToLeft => script == 'Arabic' || script == 'Hebrew';

  @override
  String toString() => name;
}

/// Everything that Copyleaf can read and translate.
class Languages {
  Languages(String json) {
    final j = jsonDecode(json) as Map<String, dynamic>;
    source = j['source'] as String;
    readSource = j['readSource'] as String;
    LangFile model(dynamic f) {
      final [String path, int packed, int size, String hash] = f as List<dynamic>;
      return LangFile('${hash.substring(0, 16)}.bin', '$source$path', packed, size, hash);
    }

    final readers = {
      for (final MapEntry(:key, :value) in (j['read'] as Map<String, dynamic>).entries)
        if (value case [final String path, final int size, final String hash])
          key: LangFile('$key.traineddata', '$readSource$path', size, size, hash)
    };
    for (final l in j['languages'] as List<dynamic>) {
      if (l case {'code': final String code, 'name': final String name, 'own': final String own, 'script': final String script, 'read': final String read}) {
        all.add(Language(
            code,
            name,
            own,
            script,
            readers[read]!,
            [for (final f in l['to'] as List? ?? const []) model(f)],
            [for (final f in l['from'] as List? ?? const []) model(f)],
            {for (final (i, t) in ((l['three'] as String?) ?? '').split('|').indexed) if (t.isNotEmpty) t: i}));
      }
    }
  }

  late final String source, readSource;
  final List<Language> all = [];
  late final english = of('en')!;
  late final bangla = of('bn')!;
  Language? of(String? code) => all.where((l) => l.code == code).firstOrNull;

  static String? _scriptOf(int c) => switch (c) {
        >= 0x41 && <= 0x5a || >= 0x61 && <= 0x7a || >= 0xc0 && <= 0x24f || >= 0x1e00 && <= 0x1eff => 'Latin',
        >= 0x370 && <= 0x3ff || >= 0x1f00 && <= 0x1fff => 'Greek',
        >= 0x400 && <= 0x52f => 'Cyrillic',
        >= 0x590 && <= 0x5ff => 'Hebrew',
        >= 0x600 && <= 0x6ff || >= 0x750 && <= 0x77f || >= 0xfb50 && <= 0xfdff || >= 0xfe70 && <= 0xfefc => 'Arabic',
        // The signs at 0964 to 096F belong to several scripts.
        >= 0x900 && <= 0x963 || >= 0x970 && <= 0x97f => 'Devanagari',
        >= 0x980 && <= 0x9ff => 'Bengali',
        >= 0xa80 && <= 0xaff => 'Gujarati',
        >= 0xb80 && <= 0xbff => 'Tamil',
        >= 0xc00 && <= 0xc7f => 'Telugu',
        >= 0xc80 && <= 0xcff => 'Kannada',
        >= 0xd00 && <= 0xd7f => 'Malayalam',
        >= 0xe00 && <= 0xe7f => 'Thai',
        >= 0x3040 && <= 0x30ff => 'Kana',
        >= 0x3400 && <= 0x9fff || >= 0xf900 && <= 0xfaff => 'Han',
        >= 0xac00 && <= 0xd7a3 || >= 0x1100 && <= 0x11ff => 'Hangul',
        _ => null,
      };

  /// The script with the most letters, or null when there are none.
  static String? scriptOf(String text) {
    final n = <String, int>{};
    for (final c in text.runes.take(4000)) {
      // One of these characters says as much as a few letters.
      if (_scriptOf(c) case final s?) n[s] = (n[s] ?? 0) + (s == 'Han' || s == 'Kana' || s == 'Hangul' ? 3 : 1);
    }
    if (n.isEmpty) return null;
    // Japanese mixes its own letters with Chinese ones.
    if ((n['Kana'] ?? 0) * 8 > (n['Han'] ?? 0)) n['Kana'] = (n['Kana'] ?? 0) + (n.remove('Han') ?? 0);
    return n.entries.reduce((a, b) => b.value > a.value ? b : a).key;
  }

  static const _simple = '这们来时说对国学会为过还后开关见现发经长门问间书车东两个从习实点电话样没让请谢认语头';
  static const _traditional = '這們來時說對國學會為過還後開關見現發經長門問間書車東兩個從習實點電話樣沒讓請謝認語頭';

  /// The language of [text]. Few words leave a doubt, and then it is more likely one of [usual].
  Language? detect(String text, {Iterable<String> usual = const ['en', 'bn']}) {
    final script = scriptOf(text);
    if (script == null) return null;
    final some = all.where((l) => l.script == script).toList();
    if (some.length < 2) return some.firstOrNull;
    if (script == 'Han') {
      int count(String letters) => text.runes.where((c) => letters.contains(String.fromCharCode(c))).length;
      return of(count(_traditional) > count(_simple) ? 'zh_hant' : 'zh');
    }
    final three = <String, int>{};
    final clean = ' ${text.substring(0, math.min(text.length, 2048)).replaceAll(RegExp('[\u0021-\u0040]+'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim().toLowerCase()} ';
    for (var i = 0; i + 3 <= clean.length; i++) {
      three.update(clean.substring(i, i + 3), (n) => n + 1, ifAbsent: () => 1);
    }
    final words = clean.replaceAll(RegExp('[^\\p{L} \']', unicode: true), ' ').trim().split(RegExp(' +'));
    // Most frequent first, as in the lists of the languages.
    double away(Language l) {
      var sum = 0.0;
      for (final MapEntry(:key, :value) in three.entries) {
        // A rare piece says nearly as much as a missing one, a frequent one says much more.
        sum += value * math.log((l._rank[key] ?? 600) + 8);
      }
      final common = _words[l.code];
      if (common != null) sum *= 1 - .5 * words.where(common.contains).length / words.length;
      final letters = own[l.code];
      if (letters != null && letters.hasMatch(text)) sum *= .85;
      return usual.contains(l.code) ? sum * .95 : _big.contains(l.code) ? sum * .98 : sum;
    }

    return some.map((l) => (l, away(l))).reduce((a, b) => b.$2 < a.$2 ? b : a).$1;
  }

  /// The likelier ones of two that are very close.
  static const _big = {'es', 'fr', 'de', 'ru', 'hi', 'ar', 'id'};

  /// The words that are most frequent, which tell more about a short text.
  static final _words = {
    'en': 'the of and to in is you that it for on are with as be at this have from or not but what all your can more will about if my no do when where how there open save file settings new by was we an has our out up so which their'.split(' ').toSet(),
    'af': 'die en van is in nie het dat om vir ek jou met op as sy aan kan was waar jy word ons hulle hierdie een te by'.split(' ').toSet(),
    'sq': 'dhe të në e i një për është me nga që do nuk ku ju si më ka janë ky kjo u'.split(' ').toSet(),
    'az': 'və bir bu üçün ilə də da nə var haradadır sizin mən olan çox edin daha'.split(' ').toSet(),
    'eu': 'eta da du bat ez zure non dago hau dira izan egin dut nahi baina ere'.split(' ').toSet(),
    'bs': 'je i u na se da za od su ne sa što gdje vaš li biti koji ali smo'.split(' ').toSet(),
    'hr': 'je i u na se da za od su ne sa što gdje vaš li biti koji ali smo'.split(' ').toSet(),
    'ca': 'el la de i que és en un una per amb no els les del on està al més com seva hem són'.split(' ').toSet(),
    'cs': 'je a v se na že s to o z do ne pro jsem jak ale kde vaše byl bude jsou co byla který'.split(' ').toSet(),
    'da': 'og i er det at en den til på der for med de ikke af jeg har din hvor du et som var kan vil bliver ligger'.split(' ').toSet(),
    'nl': 'de het een en van is in dat op te ik niet je zijn voor met aan waar uw wordt naar om ook heeft maar was komt'.split(' ').toSet(),
    'et': 'on ja ei et see ta ma oma kui kus mis teie ning siis ka oli kõige'.split(' ').toSet(),
    'tl': 'ang ng sa na mga at ay ko mo ito ka si para hindi saan nasaan po ako iyong may'.split(' ').toSet(),
    'fi': 'on ja ei se että hän minä missä mikä ovat oli mutta kun niin olen sinun lähin tämä kuin'.split(' ').toSet(),
    'fr': 'le la les de des et est un une du en que qui dans pour pas vous je il elle ce au sur avec où votre a plus sont nous'.split(' ').toSet(),
    'gl': 'o a os as de e que é en un unha non do da para con por máis onde está ao súa foi'.split(' ').toSet(),
    'de': 'der die das und ist ich nicht ein eine zu in den von mit sie es auf für wo ihre ihr im dem wir wird sind auch wurde am des als'.split(' ').toSet(),
    'hu': 'a az és hogy nem is egy van ez hol meg de ki mi önnek volt csak'.split(' ').toSet(),
    'is': 'og að er í á það sem hvar við ekki til þú en var með ég um'.split(' ').toSet(),
    'id': 'yang dan di ini itu dengan untuk dari anda tidak akan telah mana adalah pada saya ke bisa dalam besok sudah karena atau ada'.split(' ').toSet(),
    'it': 'il la di e che è un una per non in del dove si trova i le ho sono con tuo stato della al più ma lo arriverà gli'.split(' ').toSet(),
    'lv': 'un ir es ka ar no uz par tas kur jūsu nav bet šis kā'.split(' ').toSet(),
    'lt': 'ir yra į kad su iš tai kur jūsų ne bet aš buvo kaip'.split(' ').toSet(),
    'ms': 'yang dan di ini itu dengan untuk dari anda tidak akan telah mana ialah pada saya ke boleh dalam esok sudah kerana atau ada'.split(' ').toSet(),
    'nb': 'og i er det at en den til på der for med de ikke av jeg har din hvor du et som var kan vil blir ligger'.split(' ').toSet(),
    'pl': 'i w na się że do z nie jest to gdzie jak o po czy co ale za twoje zostało przez jestem dla są'.split(' ').toSet(),
    'pt': 'o a os as de e que é em um uma não do da para com por mais onde está ao sua foi seu você são fica no na'.split(' ').toSet(),
    'ro': 'și în de la cu o un este nu pe că care pentru unde din mai sunt ați va fost al'.split(' ').toSet(),
    'sk': 'je a v sa na že s to o z do nie pre som ako ale kde vaša bol bude sú čo ktorý'.split(' ').toSet(),
    'sl': 'je in v se na da za s ne ki kje vaš so bo pa bil sem kot'.split(' ').toSet(),
    'es': 'el la los las de y que es en un una por con no del dónde está su tu se para al más ha sido lo como mañana pero'.split(' ').toSet(),
    'sv': 'och i är det att en den till på där för med de inte av jag har din var du ett som kan vill ligger i'.split(' ').toSet(),
    'tr': 've bir bu için ile de da ne var nerede sizin en çok değil olarak mi daha gibi ben'.split(' ').toSet(),
    'vi': 'là của và có không ở cho được một này tôi bạn đâu với các người'.split(' ').toSet(),
    'ru': 'и в не на что он с как это по я где но из у за вы ваш все так мы от ближайшая был будет для меня о к она находится'.split(' ').toSet(),
    'uk': 'і в не на що він з як це по я де але із у за ви ваш все так ми від та є до був буде для мене знаходиться'.split(' ').toSet(),
    'be': 'і ў не на што ён з як гэта па я дзе але ваш усе так мы ад да быў'.split(' ').toSet(),
    'bg': 'и в не на че той с как това по аз къде но от за вие ваш всички е се да най си беше ще за'.split(' ').toSet(),
    'sr': 'је и у на се да за од су не са што где ваш ли бити који али смо'.split(' ').toSet(),
    'ar': 'في من على إلى هذا أن هل ما هو هي التي الذي عن مع لا كان أين تم كل قد طلبك و'.split(' ').toSet(),
    'fa': 'در از به این که است را با آن برای و یک شما کجاست می نیست بود تا هم'.split(' ').toSet(),
    'ur': 'ہے میں کی کے کا سے اور یہ کو نہیں پر ہیں نے کہاں آپ بھی ایک کر تھا'.split(' ').toSet(),
    'ug': 'ۋە بۇ بىر بىلەن ئۈچۈن سىز مەن نەدە'.split(' ').toSet(),
    'hi': 'है में की के का से और यह को नहीं पर हैं ने कहाँ आप भी एक कर था गया दिया आपका मैं'.split(' ').toSet(),
    'mr': 'आहे आणि या मध्ये हे ची चे चा ला नाही कुठे तुम्ही मी एक होते आपली आहेत'.split(' ').toSet(),
  };

  /// Letters that hardly any other language has.
  static final own = {
    'de': RegExp('ß'), 'es': RegExp('[ñ¿¡]'), 'pl': RegExp('[łżźśćńąę]'), 'cs': RegExp('[řůě]'), 'hu': RegExp('[őű]'), //
    'tr': RegExp('[ğış]'), 'az': RegExp('ə'), 'ro': RegExp('[țșăţ]'), 'pt': RegExp('[ãõ]'), 'vi': RegExp('[ạảấầẩẫậắằẳẵặẹẻẽếềểễệịọỏốồổỗộớờởỡợụủứừửữựđơư]'),
    'lv': RegExp('[āēīķļņģ]'), 'lt': RegExp('[ėįųū]'), 'is': RegExp('[þð]'), 'et': RegExp('[õ]'), 'sk': RegExp('[ľĺŕô]'),
    'uk': RegExp('[іїєґ]'), 'be': RegExp('[ўі]'), 'sr': RegExp('[ђћџљњј]'), 'ru': RegExp('[ыэё]'), 'bg': RegExp('[ъщ]'),
    'ur': RegExp('[ٹڈڑںے]'), 'fa': RegExp('[پچژگ]'), 'ug': RegExp('[ۇۆۈېە]'), 'ar': RegExp('[ةى]'),
    'mr': RegExp('[ळ]|आहे'), 'hi': RegExp('है|हैं'),
  };
}
