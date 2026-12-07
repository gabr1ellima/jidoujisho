import 'dart:async';
import 'dart:math';

import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:isar/isar.dart';
import 'package:yuuna/dictionary.dart';
import 'package:yuuna/language.dart';
import 'package:yuuna/models.dart';

/// Extra details Linguify shows for every language: the English name (used
/// to match subtitle tracks) and the round flag shown in the language picker.
mixin LanguageDetails on Language {
  /// Name of the language in English, e.g. 'Spanish'.
  String get englishName;

  /// Name of the language in Portuguese, shown under the native name.
  String get portugueseName;

  /// Asset with the round flag of this language.
  String get flagAsset => 'assets/flags/$languageCode.png';
}

/// A language written with spaces between words: Spanish, French, German,
/// Italian, Ukrainian, Vietnamese… Taps select the whole word; the search
/// tries phrases of up to five words and then the tapped word. Inflected
/// forms are handled by the dictionary, which lists each form as an entry
/// pointing to the dictionary form (see dictionaries/tools).
class SpacedLanguage extends Language with LanguageDetails {
  /// Define a space-delimited language.
  SpacedLanguage({
    required super.languageName,
    required super.languageCode,
    required super.countryCode,
    required super.threeLetterCode,
    required super.helloWorld,
    required this.englishName,
    required this.portugueseName,
  }) : super(
          preferVerticalReading: false,
          textDirection: TextDirection.ltr,
          isSpaceDelimited: true,
          textBaseline: TextBaseline.alphabetic,
          prepareSearchResults: prepareSearchResultsSpacedLanguage,
          standardFormat: YomichanFormat.instance,
          defaultFontFamily: 'Roboto',
        );

  @override
  final String englishName;

  @override
  final String portugueseName;

  @override
  Future<void> prepareResources() async {}

  /// Splits on whitespace and dashes used as punctuation, keeping the
  /// delimiters so the words join back into the original text.
  @override
  List<String> textToWords(String text) {
    List<String> splitText = text.splitWithDelim(RegExp(r'[\s—–]+'));
    return splitText
        .mapIndexed((index, element) {
          if (index.isEven && index + 1 < splitText.length) {
            return [splitText[index], splitText[index + 1]].join();
          } else if (index + 1 == splitText.length) {
            return splitText[index];
          } else {
            return '';
          }
        })
        .where((e) => e.isNotEmpty)
        .toList();
  }
}

/// A language written without spaces between words: Chinese, Thai. A tap
/// starts the search at the tapped character and the longest dictionary word
/// starting there is highlighted.
class UnspacedLanguage extends Language with LanguageDetails {
  /// Define a language without spaces between words.
  UnspacedLanguage({
    required super.languageName,
    required super.languageCode,
    required super.countryCode,
    required super.threeLetterCode,
    required super.helloWorld,
    required this.englishName,
    required this.portugueseName,
    this.showReadingAbove = false,
  }) : super(
          preferVerticalReading: false,
          textDirection: TextDirection.ltr,
          isSpaceDelimited: false,
          textBaseline: TextBaseline.alphabetic,
          prepareSearchResults: prepareSearchResultsUnspacedLanguage,
          standardFormat: YomichanFormat.instance,
          defaultFontFamily: 'Roboto',
        );

  @override
  final String englishName;

  @override
  final String portugueseName;

  /// Show the reading (pinyin) above the word in the dictionary.
  final bool showReadingAbove;

  @override
  Future<void> prepareResources() async {}

  /// Each character is its own unit, so a tap lands on the exact character.
  @override
  List<String> textToWords(String text) {
    return text.split('');
  }

  @override
  Widget getTermReadingOverrideWidget({
    required BuildContext context,
    required AppModel appModel,
    required DictionaryHeading heading,
    required Function(String) onSearch,
  }) {
    TextTheme textTheme = Theme.of(context).textTheme;
    Widget reading = Text(
      heading.reading,
      style: textTheme.titleMedium!
          .copyWith(color: Theme.of(context).colorScheme.primary),
    );
    Widget term = Text(
      heading.term,
      style: textTheme.headlineSmall!.copyWith(fontWeight: FontWeight.bold),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (showReadingAbove && heading.reading.isNotEmpty) reading,
        term,
        if (!showReadingAbove && heading.reading.isNotEmpty) reading,
      ],
    );
  }
}

/// Every language Linguify supports besides Japanese, English and Russian.
class LinguifyLanguages {
  LinguifyLanguages._();

  /// Spanish.
  static final SpacedLanguage spanish = SpacedLanguage(
    languageName: 'Español',
    languageCode: 'es',
    countryCode: 'ES',
    threeLetterCode: 'spa',
    helloWorld: 'Hola, mundo',
    englishName: 'Spanish',
    portugueseName: 'Espanhol',
  );

  /// French.
  static final SpacedLanguage french = SpacedLanguage(
    languageName: 'Français',
    languageCode: 'fr',
    countryCode: 'FR',
    threeLetterCode: 'fra',
    helloWorld: 'Bonjour le monde',
    englishName: 'French',
    portugueseName: 'Francês',
  );

  /// German.
  static final SpacedLanguage german = SpacedLanguage(
    languageName: 'Deutsch',
    languageCode: 'de',
    countryCode: 'DE',
    threeLetterCode: 'deu',
    helloWorld: 'Hallo Welt',
    englishName: 'German',
    portugueseName: 'Alemão',
  );

  /// Italian.
  static final SpacedLanguage italian = SpacedLanguage(
    languageName: 'Italiano',
    languageCode: 'it',
    countryCode: 'IT',
    threeLetterCode: 'ita',
    helloWorld: 'Ciao mondo',
    englishName: 'Italian',
    portugueseName: 'Italiano',
  );

  /// Ukrainian.
  static final SpacedLanguage ukrainian = SpacedLanguage(
    languageName: 'Українська',
    languageCode: 'uk',
    countryCode: 'UA',
    threeLetterCode: 'ukr',
    helloWorld: 'Привіт, світе',
    englishName: 'Ukrainian',
    portugueseName: 'Ucraniano',
  );

  /// Vietnamese: syllables are separated by spaces, so words of several
  /// syllables (học sinh) are found by the phrase search.
  static final SpacedLanguage vietnamese = SpacedLanguage(
    languageName: 'Tiếng Việt',
    languageCode: 'vi',
    countryCode: 'VN',
    threeLetterCode: 'vie',
    helloWorld: 'Xin chào thế giới',
    englishName: 'Vietnamese',
    portugueseName: 'Vietnamita',
  );

  /// Chinese (simplified and traditional), with pinyin.
  static final UnspacedLanguage chinese = UnspacedLanguage(
    languageName: '中文',
    languageCode: 'zh',
    countryCode: 'CN',
    threeLetterCode: 'zho',
    helloWorld: '你好，世界',
    englishName: 'Chinese',
    portugueseName: 'Chinês (mandarim)',
    showReadingAbove: true,
  );

  /// Thai.
  static final UnspacedLanguage thai = UnspacedLanguage(
    languageName: 'ไทย',
    languageCode: 'th',
    countryCode: 'TH',
    threeLetterCode: 'tha',
    helloWorld: 'สวัสดีชาวโลก',
    englishName: 'Thai',
    portugueseName: 'Tailandês',
  );

  /// All of the above, in the order shown in the picker.
  static List<Language> get all => [
        spanish,
        french,
        german,
        italian,
        ukrainian,
        chinese,
        vietnamese,
        thai,
      ];

  /// English and Portuguese names of the built-in languages, which don't use
  /// [LanguageDetails].
  static const Map<String, List<String>> builtInNames = {
    'ja': ['Japanese', 'Japonês'],
    'en': ['English', 'Inglês'],
    'ru': ['Russian', 'Russo'],
  };

  /// English name of any language.
  static String englishNameOf(Language language) {
    if (language is LanguageDetails) {
      return language.englishName;
    }
    return builtInNames[language.languageCode]?.first ?? language.languageName;
  }

  /// Portuguese name of any language.
  static String portugueseNameOf(Language language) {
    if (language is LanguageDetails) {
      return language.portugueseName;
    }
    return builtInNames[language.languageCode]?.last ?? language.languageName;
  }

  /// Round flag of any language.
  static String flagOf(Language language) =>
      'assets/flags/${language.languageCode}.png';
}

/// Top-level function for use in compute: phrase-then-word search for
/// space-delimited languages (same as Russian).
Future<int?> prepareSearchResultsSpacedLanguage(
    DictionarySearchParams params) {
  return prepareSearchResultsRussianLanguage(params);
}

/// Characters at which a search in an unspaced language stops.
final RegExp _unspacedStop = RegExp(
    r'[\s.,!?;:()\[\]{}"«»“”‘’…。，、！？；：（）【】《》「」『』〜・—–-]');

/// Top-level function for use in compute: longest match from the tapped
/// character, for Chinese and Thai.
Future<int?> prepareSearchResultsUnspacedLanguage(
    DictionarySearchParams params) async {
  final Isar database = await Isar.open(
    globalSchemas,
    directory: params.directoryPath,
    maxSizeMiB: 8192,
  );

  /// A tap on a Thai vowel or tone mark starts on its base letter.
  String text = params.searchTerm.replaceFirst(RegExp(r'^[\s\p{M}]+', unicode: true), '');
  int stop = text.indexOf(_unspacedStop);
  if (stop != -1) {
    text = text.substring(0, stop);
  }
  List<String> characters = text.characters.take(16).toList();
  if (characters.isEmpty) {
    return null;
  }
  String cleanTerm = characters.join();

  int maximumHeadings = params.maximumDictionaryTermsInResult;
  Map<int, DictionaryHeading> uniqueHeadingsById = {};
  int bestLength = 0;

  for (int n = characters.length;
      n >= 1 && uniqueHeadingsById.length < maximumHeadings;
      n--) {
    String term = characters.sublist(0, n).join();
    List<DictionaryHeading> results = database.dictionaryHeadings
        .where()
        .termEqualTo(term)
        .limit(maximumHeadings)
        .findAllSync()
        .where((e) => e.entries.isNotEmpty)
        .toList();
    if (results.isEmpty) {
      continue;
    }
    results.sort((a, b) => b.popularitySum.compareTo(a.popularitySum));
    if (bestLength == 0) {
      bestLength = term.length;
    }
    uniqueHeadingsById.addEntries(results.map((e) => MapEntry(e.id, e)));
  }

  List<DictionaryHeading> headings = uniqueHeadingsById.values.toList();
  if (headings.isEmpty) {
    return null;
  }

  DictionarySearchResult unsortedResult = DictionarySearchResult(
    searchTerm: cleanTerm,
    bestLength: bestLength,
  );
  unsortedResult.headings.addAll(headings);

  late int resultId;
  database.writeTxnSync(() async {
    database.dictionarySearchResults.deleteBySearchTermSync(cleanTerm);
    resultId = database.dictionarySearchResults.putSync(unsortedResult);
  });

  preloadResultSync(resultId);

  headings = headings.sublist(0, min(headings.length, maximumHeadings));
  DictionarySearchResult result = DictionarySearchResult(
    id: resultId,
    searchTerm: cleanTerm,
    bestLength: bestLength,
    headingIds: headings.map((e) => e.id).toList(),
  );

  database.writeTxnSync(() async {
    resultId = database.dictionarySearchResults.putSync(result);
    int count = database.dictionarySearchResults.countSync();
    if (params.maximumDictionarySearchResults < count) {
      database.dictionarySearchResults
          .where()
          .limit(count - params.maximumDictionarySearchResults)
          .build()
          .deleteAllSync();
    }
  });

  return resultId;
}
