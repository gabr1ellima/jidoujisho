import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:yuuna/src/models/app_model.dart';
import 'package:yuuna/utils.dart';

/// "Minhas palavras": counts and the list of words the user marked as
/// known, learning or ignored, with search, filters, status changes and
/// backup (export/import).
class MyWordsPage extends ConsumerStatefulWidget {
  /// Create the page.
  const MyWordsPage({super.key});

  @override
  ConsumerState<MyWordsPage> createState() => _MyWordsPageState();
}

class _MyWordsPageState extends ConsumerState<MyWordsPage> {
  WordStatus? _filter;
  String _query = '';

  @override
  Widget build(BuildContext context) {
    AppModel appModel = ref.watch(appProvider);
    WordStatusStore store = appModel.wordStatus;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Minhas palavras'),
        actions: [
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert_rounded),
            onSelected: (value) async {
              if (value == 'export') {
                await exportWords(store);
              } else if (value == 'import') {
                await importWords(store);
              }
            },
            itemBuilder: (context) => const [
              PopupMenuItem(
                value: 'export',
                child: ListTile(
                  leading: Icon(Icons.ios_share_rounded),
                  title: Text('Exportar backup'),
                ),
              ),
              PopupMenuItem(
                value: 'import',
                child: ListTile(
                  leading: Icon(Icons.file_download_rounded),
                  title: Text('Importar (backup ou lista de palavras)'),
                ),
              ),
            ],
          ),
        ],
      ),
      body: ValueListenableBuilder<int>(
        valueListenable: store.version,
        builder: (context, _, __) {
          List<SavedWord> words = store.all;
          Map<WordStatus, int> counts = {
            for (WordStatus status in WordStatus.values) status: 0,
          };
          for (SavedWord word in words) {
            counts[word.status] = counts[word.status]! + 1;
          }

          String query = WordStatusStore.normalise(_query);
          List<SavedWord> shown = words
              .where((e) => _filter == null || e.status == _filter)
              .where((e) => query.isEmpty || e.key.contains(query))
              .toList();

          return CustomScrollView(
            slivers: [
              SliverToBoxAdapter(child: buildCounters(counts)),
              SliverToBoxAdapter(child: buildSearchField()),
              SliverToBoxAdapter(child: buildFilters(counts, words.length)),
              if (shown.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: buildEmpty(words.isEmpty),
                )
              else
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
                  sliver: SliverList(
                    delegate: SliverChildBuilderDelegate(
                      (context, index) => buildWordTile(store, shown[index]),
                      childCount: shown.length,
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget buildCounters(Map<WordStatus, int> counts) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: Row(
        children: [
          for (WordStatus status in WordStatus.values)
            Expanded(
              child: Card(
                margin: const EdgeInsets.symmetric(horizontal: 4),
                child: InkWell(
                  borderRadius:
                      BorderRadius.circular(LinguifyColors.radiusMedium),
                  onTap: () => setState(() {
                    _filter = _filter == status ? null : status;
                  }),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                        vertical: 14, horizontal: 8),
                    child: Column(
                      children: [
                        Icon(status.icon, color: status.color),
                        const SizedBox(height: 6),
                        Text(
                          '${counts[status]}',
                          style: Theme.of(context)
                              .textTheme
                              .headlineSmall
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        Text(
                          status.pluralLabel,
                          style: Theme.of(context)
                              .textTheme
                              .labelMedium
                              ?.copyWith(color: LinguifyColors.inkMuted),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget buildSearchField() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: TextField(
        decoration: const InputDecoration(
          prefixIcon: Icon(Icons.search_rounded),
          hintText: 'Buscar palavra',
        ),
        onChanged: (value) => setState(() => _query = value),
      ),
    );
  }

  Widget buildFilters(Map<WordStatus, int> counts, int total) {
    Widget chip(String label, WordStatus? status) {
      bool selected = _filter == status;
      return Padding(
        padding: const EdgeInsets.only(right: 6),
        child: ChoiceChip(
          label: Text(label),
          selected: selected,
          selectedColor: LinguifyColors.navy,
          labelStyle: TextStyle(
            color: selected ? Colors.white : LinguifyColors.navy,
            fontWeight: FontWeight.w600,
          ),
          backgroundColor: Colors.white,
          onSelected: (_) => setState(() => _filter = status),
        ),
      );
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Row(
        children: [
          chip('Todas ($total)', null),
          for (WordStatus status in WordStatus.values)
            chip('${status.pluralLabel} (${counts[status]})', status),
        ],
      ),
    );
  }

  Widget buildWordTile(WordStatusStore store, SavedWord word) {
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 3),
      child: ListTile(
        dense: false,
        leading: Icon(word.status.icon, color: word.status.color),
        title: Text(
          word.display ?? word.key,
          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
        ),
        subtitle: Text(
          '${word.status.label} · ${formatDate(word.updated)}',
          style: const TextStyle(color: LinguifyColors.inkMuted),
        ),
        trailing: PopupMenuButton<WordStatus?>(
          icon: const Icon(Icons.edit_rounded),
          onSelected: (status) async {
            await store.setStatus(word.key, status,
                display: word.display ?? word.key);
          },
          itemBuilder: (context) => [
            for (WordStatus status in WordStatus.values)
              PopupMenuItem<WordStatus?>(
                value: status,
                child: ListTile(
                  leading: Icon(status.icon, color: status.color),
                  title: Text(status.label),
                ),
              ),
            const PopupMenuItem<WordStatus?>(
              value: null,
              child: ListTile(
                leading: Icon(Icons.delete_outline_rounded),
                title: Text('Remover da lista'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget buildEmpty(bool nothingSaved) {
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.auto_stories_rounded,
              size: 56, color: LinguifyColors.gold),
          const SizedBox(height: 12),
          Text(
            nothingSaved
                ? 'Nenhuma palavra marcada ainda.\nToque numa palavra da legenda e use '
                    '"Conheço", "Aprendendo" ou "Ignorar" na janela do dicionário.'
                : 'Nenhuma palavra encontrada.',
            textAlign: TextAlign.center,
            style: const TextStyle(color: LinguifyColors.inkMuted),
          ),
        ],
      ),
    );
  }

  String formatDate(DateTime date) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(date.day)}/${two(date.month)}/${date.year}';
  }

  Future<void> exportWords(WordStatusStore store) async {
    Directory directory = await getTemporaryDirectory();
    String two(int n) => n.toString().padLeft(2, '0');
    DateTime now = DateTime.now();
    File file = File(path.join(directory.path,
        'linguify-palavras-${now.year}${two(now.month)}${two(now.day)}.json'));
    await file.writeAsString(store.exportJson());
    // ignore: deprecated_member_use
    await Share.shareFiles([file.path],
        text: 'Backup das minhas palavras (Linguify)');
  }

  Future<void> importWords(WordStatusStore store) async {
    FilePickerResult? result = await FilePicker.platform.pickFiles();
    String? filePath = result?.files.single.path;
    if (filePath == null) {
      return;
    }
    try {
      String text = await File(filePath).readAsString();
      int count = await store.importText(text);
      Fluttertoast.showToast(msg: '$count palavras importadas');
    } catch (e) {
      Fluttertoast.showToast(msg: 'Não foi possível importar: $e');
    }
    await HapticFeedback.lightImpact();
  }
}
