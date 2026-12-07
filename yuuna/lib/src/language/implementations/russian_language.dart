import 'dart:async';
import 'dart:math';

import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:isar/isar.dart';
import 'package:yuuna/dictionary.dart';
import 'package:yuuna/language.dart';
import 'package:yuuna/models.dart';

/// Language implementation of the Russian language.
///
/// Unlike Japanese, Russian is delimited by spaces, so a tap selects the
/// whole word under the finger. Unlike English, Cyrillic is kept when
/// cleaning the search term. Inflection is handled by the dictionary itself:
/// dictionaries made for this mode list every inflected form as its own
/// entry pointing back to the dictionary form (книгами → кни́га), so the
/// search only needs exact matches, tried from the longest phrase down to
/// the single tapped word.
class RussianLanguage extends Language {
  RussianLanguage._privateConstructor()
      : super(
          languageName: 'Русский',
          languageCode: 'ru',
          countryCode: 'RU',
          threeLetterCode: 'rus',
          preferVerticalReading: false,
          textDirection: TextDirection.ltr,
          isSpaceDelimited: true,
          textBaseline: TextBaseline.alphabetic,
          helloWorld: 'Привет, мир',
          prepareSearchResults: prepareSearchResultsRussianLanguage,
          standardFormat: YomichanFormat.instance,
          defaultFontFamily: 'Roboto',
        );

  /// Get the singleton instance of this language.
  static RussianLanguage get instance => _instance;

  static final RussianLanguage _instance =
      RussianLanguage._privateConstructor();

  @override
  Future<void> prepareResources() async {}

  /// Splits on whitespace and dashes used as punctuation, keeping the
  /// delimiters so that the words can be joined back into the original text.
  /// Hyphens inside words (что-то, по-русски) are kept.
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

  /// Shows the stressed form (the reading, e.g. кни́гами) as the headword,
  /// since for Russian the reading is the same word with stress marks.
  @override
  Widget getTermReadingOverrideWidget({
    required BuildContext context,
    required AppModel appModel,
    required DictionaryHeading heading,
    required Function(String) onSearch,
  }) {
    String title = heading.reading.isNotEmpty ? heading.reading : heading.term;
    return Text(
      title,
      style: Theme.of(context)
          .textTheme
          .titleLarge!
          .copyWith(fontWeight: FontWeight.bold),
    );
  }
}

/// Characters that may surround a word but are not part of it (any script).
final RegExp _russianEdgePunctuation = RegExp(
    r'^[^\p{L}\p{M}\p{N}]+|[^\p{L}\p{M}\p{N}]+$',
    unicode: true);

/// Stress marks written over Cyrillic letters (only there: in other scripts
/// combining accents are part of the letter).
final RegExp _cyrillicStress =
    RegExp(r'(?<=[\u0400-\u04FF])[\u0300\u0301]', unicode: true);

/// Clean one word of a search: lowercase, drop stress marks and punctuation.
/// Used by every space-delimited language.
String normaliseRussianWord(String word) {
  return word
      .toLowerCase()
      .replaceAll('’', "'")
      .replaceAll(_cyrillicStress, '')
      .replaceAll(_russianEdgePunctuation, '');
}

/// Top-level function for use in compute. See [Language] for details.
Future<int?> prepareSearchResultsRussianLanguage(
    DictionarySearchParams params) async {
  final Isar database = await Isar.open(
    globalSchemas,
    directory: params.directoryPath,
    maxSizeMiB: 8192,
  );

  String searchTerm = params.searchTerm.trim();
  if (searchTerm.isEmpty) {
    return null;
  }

  /// The first words after the tap, cleaned. A word ending in sentence
  /// punctuation ends the phrase, so a search never runs across sentences.
  List<String> words = [];
  for (String raw in searchTerm.split(RegExp(r'\s+'))) {
    String word = normaliseRussianWord(raw);
    if (word.isEmpty) {
      if (words.isEmpty) {
        continue;
      }
      break;
    }
    words.add(word);
    if (words.length >= 5 || RegExp(r'[.!?…;:,]$').hasMatch(raw)) {
      break;
    }
  }

  if (words.isEmpty) {
    return null;
  }

  String cleanTerm = words.join(' ');
  int maximumHeadings = params.maximumDictionaryTermsInResult;
  Map<int, DictionaryHeading> uniqueHeadingsById = {};
  int bestLength = 0;

  int limit() => max(0, maximumHeadings - uniqueHeadingsById.length);

  /// Exact lookups. The term index is case-insensitive, so proper nouns
  /// (Россия) are found from lowercase input too. ё and е are tried both ways
  /// because subtitles often write е where the dictionary has ё.
  List<DictionaryHeading> exact(String term) {
    Set<String> keys = {
      term,
      term.replaceAll('ё', 'е'),
      if (term.contains("'")) term.replaceAll("'", '’'),
    };
    List<DictionaryHeading> results = database.dictionaryHeadings
        .where()
        .anyOf<String, String>(keys, (q, key) => q.termEqualTo(key))
        .limit(max(1, limit()))
        .findAllSync()
        .where((e) => e.entries.isNotEmpty)
        .toList();
    results.sort((a, b) => b.popularitySum.compareTo(a.popularitySum));
    return results;
  }

  /// Phrases first (потому что, в течение), then the single word.
  for (int n = words.length; n >= 1 && limit() > 0; n--) {
    String phrase = words.sublist(0, n).join(' ');
    List<DictionaryHeading> results = exact(phrase);
    if (results.isNotEmpty) {
      if (bestLength == 0) {
        bestLength = phrase.length;
      }
      uniqueHeadingsById.addEntries(results.map((e) => MapEntry(e.id, e)));
    }
  }

  /// French / Italian elision (l'homme, dell'anno): look up the word after
  /// the apostrophe, then the article before it.
  String first = words.first;
  int apostrophe = first.indexOf("'");
  if (uniqueHeadingsById.isEmpty &&
      apostrophe > 0 &&
      apostrophe < first.length - 1) {
    List<DictionaryHeading> after = exact(first.substring(apostrophe + 1));
    if (after.isNotEmpty) {
      bestLength = first.length;
      uniqueHeadingsById.addEntries(after.map((e) => MapEntry(e.id, e)));
    }
    if (limit() > 0) {
      List<DictionaryHeading> before = exact(first.substring(0, apostrophe + 1));
      uniqueHeadingsById.addEntries(before.map((e) => MapEntry(e.id, e)));
    }
  }

  /// Nothing found for the word itself: it may be a form missing from the
  /// dictionary, so try shorter prefixes of the first word (at least 3
  /// letters), longest first. These come after any exact result.
  if (uniqueHeadingsById.isEmpty) {
    for (int length = first.length - 1; length >= 3 && limit() > 0; length--) {
      List<DictionaryHeading> results = exact(first.substring(0, length));
      if (results.isNotEmpty) {
        bestLength = first.length;
        uniqueHeadingsById.addEntries(results.map((e) => MapEntry(e.id, e)));
        break;
      }
    }
  }

  /// Wildcard / starts-with results, only when the user asks for them.
  if (params.searchWithWildcards && limit() > 0 && first.length >= 3) {
    List<DictionaryHeading> startsWith = database.dictionaryHeadings
        .where()
        .termStartsWith(first)
        .filter()
        .entriesIsNotEmpty()
        .sortByTermLength()
        .limit(limit())
        .findAllSync();
    uniqueHeadingsById.addEntries(startsWith.map((e) => MapEntry(e.id, e)));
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

  headings = headings.sublist(
      0, min(headings.length, params.maximumDictionaryTermsInResult));
  List<int> headingIds = headings.map((e) => e.id).toList();

  DictionarySearchResult result = DictionarySearchResult(
    id: resultId,
    searchTerm: cleanTerm,
    bestLength: bestLength,
    headingIds: headingIds,
  );

  database.writeTxnSync(() async {
    resultId = database.dictionarySearchResults.putSync(result);

    int countInSameHistory = database.dictionarySearchResults.countSync();

    if (params.maximumDictionarySearchResults < countInSameHistory) {
      int surplus = countInSameHistory - params.maximumDictionarySearchResults;
      database.dictionarySearchResults
          .where()
          .limit(surplus)
          .build()
          .deleteAllSync();
    }
  });

  return resultId;
}
