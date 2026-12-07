import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:hive/hive.dart';
import 'package:yuuna/dictionary.dart';
import 'package:yuuna/src/utils/linguify_colors.dart';

/// How well the user knows a word.
enum WordStatus {
  /// Already known: shown as normal text.
  known,

  /// Being learned: highlighted in subtitles.
  learning,

  /// Names, foreign words and the like: never highlighted.
  ignored,
}

/// Labels, icons and colours for [WordStatus].
extension WordStatusUi on WordStatus {
  /// Short label for buttons.
  String get label {
    switch (this) {
      case WordStatus.known:
        return 'Conheço';
      case WordStatus.learning:
        return 'Aprendendo';
      case WordStatus.ignored:
        return 'Ignorar';
    }
  }

  /// Plural label for lists and counters.
  String get pluralLabel {
    switch (this) {
      case WordStatus.known:
        return 'Conhecidas';
      case WordStatus.learning:
        return 'Aprendendo';
      case WordStatus.ignored:
        return 'Ignoradas';
    }
  }

  /// Icon for buttons.
  IconData get icon {
    switch (this) {
      case WordStatus.known:
        return Icons.check_circle_rounded;
      case WordStatus.learning:
        return Icons.auto_stories_rounded;
      case WordStatus.ignored:
        return Icons.visibility_off_rounded;
    }
  }

  /// Colour used when the status is selected.
  Color get color {
    switch (this) {
      case WordStatus.known:
        return const Color(0xFF2E9E6B);
      case WordStatus.learning:
        return LinguifyColors.gold;
      case WordStatus.ignored:
        return const Color(0xFF8A97B4);
    }
  }
}

/// One saved word.
class SavedWord {
  /// Create a saved word.
  const SavedWord({
    required this.key,
    required this.status,
    required this.updated,
    this.display,
  });

  /// Normalised dictionary form, used as the key (lowercase, no stress
  /// marks, ё written as е).
  final String key;

  /// The word as it should be shown (e.g. with stress marks).
  final String? display;

  /// Status of the word.
  final WordStatus status;

  /// When the status was last changed.
  final DateTime updated;
}

/// Stores which words the user knows, locally on the device (Hive box).
/// Words are stored by their dictionary form, so marking книга also covers
/// книги, книгой and книгами.
class WordStatusStore {
  WordStatusStore._(this._box);

  /// Opens the store.
  /// Each language has its own list; Russian keeps the original box name.
  static Future<WordStatusStore> open({String languageCode = 'ru'}) async {
    Box box = await Hive.openBox(
        languageCode == 'ru' ? 'word_status' : 'word_status_$languageCode');
    return WordStatusStore._(box);
  }

  final Box _box;

  /// Increments whenever a status changes, so subtitles and lists can
  /// refresh.
  final ValueNotifier<int> version = ValueNotifier<int>(0);

  /// Normalises a word to its storage key.
  static String normalise(String word) {
    return word
        .toLowerCase()
        .replaceAll('́', '')
        .replaceAll('̀', '')
        .replaceAll('ё', 'е')
        .trim();
  }

  /// Removes stress marks for display-independent comparisons.
  static String stripStress(String word) {
    return word.replaceAll('́', '').replaceAll('̀', '');
  }

  /// Status of a word, or null if the user has not marked it (new word).
  WordStatus? statusOf(String word) {
    dynamic value = _box.get(normalise(word));
    if (value is Map) {
      int? index = value['s'] as int?;
      if (index != null && index >= 0 && index < WordStatus.values.length) {
        return WordStatus.values[index];
      }
    }
    return null;
  }

  /// Sets (or clears, with null) the status of a word.
  Future<void> setStatus(String word, WordStatus? status,
      {String? display}) async {
    String key = normalise(word);
    if (key.isEmpty) {
      return;
    }
    if (status == null) {
      await _box.delete(key);
    } else {
      await _box.put(key, {
        's': status.index,
        't': DateTime.now().millisecondsSinceEpoch,
        if (display != null) 'd': display,
      });
    }
    version.value++;
  }

  /// All saved words, newest first.
  List<SavedWord> get all {
    List<SavedWord> words = [];
    for (dynamic key in _box.keys) {
      dynamic value = _box.get(key);
      if (value is! Map) {
        continue;
      }
      int index = (value['s'] as int?) ?? 0;
      words.add(
        SavedWord(
          key: key.toString(),
          display: value['d'] as String?,
          status: WordStatus.values[index.clamp(0, WordStatus.values.length - 1)],
          updated: DateTime.fromMillisecondsSinceEpoch(
              (value['t'] as int?) ?? 0),
        ),
      );
    }
    words.sort((a, b) => b.updated.compareTo(a.updated));
    return words;
  }

  /// Number of words with each status.
  Map<WordStatus, int> get counts {
    Map<WordStatus, int> counts = {
      for (WordStatus status in WordStatus.values) status: 0,
    };
    for (SavedWord word in all) {
      counts[word.status] = counts[word.status]! + 1;
    }
    return counts;
  }

  /// JSON backup of every saved word.
  String exportJson() {
    return const JsonEncoder.withIndent(' ').convert({
      'app': 'Linguify',
      'version': 1,
      'words': all
          .map((e) => {
                'word': e.display ?? e.key,
                'key': e.key,
                'status': e.status.name,
                'updated': e.updated.toIso8601String(),
              })
          .toList(),
    });
  }

  /// Imports a backup made by [exportJson], or a plain list of words (one
  /// per line, all marked known). Returns the number of words imported.
  Future<int> importText(String text,
      {WordStatus plainListStatus = WordStatus.known}) async {
    int count = 0;
    String trimmed = text.trim();
    if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
      dynamic json = jsonDecode(trimmed);
      List<dynamic> words = json is Map ? (json['words'] ?? []) : json;
      for (dynamic item in words) {
        if (item is String) {
          await setStatus(item, plainListStatus);
          count++;
        } else if (item is Map) {
          String word = (item['word'] ?? item['key'] ?? '').toString();
          WordStatus status = WordStatus.values.firstWhere(
            (e) => e.name == item['status'],
            orElse: () => plainListStatus,
          );
          if (word.isNotEmpty) {
            await setStatus(word, status, display: word);
            count++;
          }
        }
      }
    } else {
      for (String line in trimmed.split(RegExp(r'[\r\n]+'))) {
        String word = line.split(RegExp(r'[\t;,]')).first.trim();
        if (word.isNotEmpty) {
          await setStatus(word, plainListStatus, display: word);
          count++;
        }
      }
    }
    return count;
  }

  /// The dictionary form a dictionary result points to. For inflected forms
  /// the Linguify dictionary starts the first definition with
  /// "→ кни́га  (instr. pl.)"; otherwise the headword itself is used.
  static String dictionaryFormOf(DictionaryHeading heading) {
    for (DictionaryEntry entry in heading.entries) {
      if (entry.definitions.isEmpty) {
        continue;
      }
      String first = entry.definitions.first.trim();
      if (first.startsWith('→')) {
        String rest = first.substring(1).trim();
        int bracket = rest.indexOf('  (');
        if (bracket != -1) {
          rest = rest.substring(0, bracket);
        }
        rest = rest.split(' / ').first.trim();
        if (rest.isNotEmpty) {
          return rest;
        }
      }
    }
    String word = heading.reading.isNotEmpty ? heading.reading : heading.term;
    return word.split(' / ').first.trim();
  }
}
