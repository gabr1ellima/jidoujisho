import 'dart:ui';

import 'package:yuuna/dictionary.dart';
import 'package:isar/isar.dart';

part 'dictionary_tag.g.dart';

/// A database entity for tags, heavily based on the Yomichan format.
@Collection()
class DictionaryTag {
  /// Initiates a tag with given parameters.
  DictionaryTag({
    required this.dictionaryId,
    required this.name,
    required this.category,
    required this.sortingOrder,
    required this.notes,
    required this.popularity,
  });

  /// Makes a tag for a dictionary.
  factory DictionaryTag.dictionary(Dictionary dictionary) {
    return DictionaryTag(
      dictionaryId: dictionary.id,
      name: dictionary.name,
      notes: '',
      sortingOrder: -100000000000,
      category: 'frequent',
      popularity: 0,
    );
  }

  /// Dictionary ID for hashing this tag.
  final int dictionaryId;

  /// Function to generate a lookup ID for heading by its unique string key.
  static int hash({required int dictionaryId, required String name}) {
    return fastHash('$dictionaryId/$name');
  }

  /// Identifier for database purposes.
  Id get isarId => hash(dictionaryId: dictionaryId, name: name);

  /// Display name for the tag.
  @Index()
  final String name;

  /// Category for the tag.
  final String category;

  /// Sorting order for the tag.
  final int sortingOrder;

  /// Notes for this tag.
  final String notes;

  /// Score used to determine popularity.
  /// Negative values are more rare and positive values are more frequent.
  /// This score is also used to sort search results.
  final double popularity;

  /// Get the color for this tag based on its category.
  @ignore
  Color get color {
    /// Grammatical gender and aspect get their own colours, a common aid
    /// for learners of Russian and other inflected languages.
    switch (name) {
      case 'masc':
        return const Color(0xFF2F6FD6);
      case 'fem':
        return const Color(0xFFD6457A);
      case 'neutro':
        return const Color(0xFF2E9E6B);
      case 'm/f':
        return const Color(0xFF7E57C2);
      case 'imperf':
        return const Color(0xFFC2741B);
      case 'perf':
        return const Color(0xFF8E5BB5);
      case 'imperf/perf':
        return const Color(0xFFA0658A);
      case 'forma':
        return const Color(0xFF8A97B4);
    }

    switch (category) {
      case 'name':
        return const Color(0xFF8E5BB5);
      case 'expression':
        return const Color(0xFF2E7D6B);
      case 'popular':
        return const Color(0xFFD08A1C);
      case 'partOfSpeech':
        return const Color(0xFF274A83);
      case 'archaism':
        return const Color(0xFF7A869A);
      case 'dictionary':
        return const Color(0xFF0A1730);
      case 'frequency':
        return const Color(0xFFC2741B);
      case 'frequent':
        return const Color(0xFFB5651D);
      case 'search':
        return const Color(0xFF8A97B4);
    }

    return const Color(0xFF7A869A);
  }

  /// A value is yielded from a single key.
  final IsarLink<Dictionary> dictionary = IsarLink<Dictionary>();

  @override
  bool operator ==(Object other) =>
      other is DictionaryTag && isarId == other.isarId;

  @override
  int get hashCode => isarId.hashCode;
}
