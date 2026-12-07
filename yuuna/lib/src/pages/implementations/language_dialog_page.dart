import 'package:flutter/material.dart';
import 'package:spaces/spaces.dart';
import 'package:yuuna/language.dart';
import 'package:yuuna/pages.dart';
import 'package:yuuna/utils.dart';

/// The content of the dialog used for changing the target language or app
/// locale.
class LanguageDialogPage extends BasePage {
  /// Create an instance of this page.
  const LanguageDialogPage({
    required this.isFirstTimeSetup,
    super.key,
  });

  /// Whether or not it is the first time setup.
  final bool isFirstTimeSetup;

  @override
  BasePageState createState() => _LanguageDialogPageState();
}

class _LanguageDialogPageState extends BasePageState<LanguageDialogPage> {
  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: widget.isFirstTimeSetup ? Text(t.first_time_setup) : null,
      titlePadding: Spacing.of(context)
          .insets
          .all
          .big
          .copyWith(bottom: Spacing.of(context).spaces.semiBig),
      contentPadding: widget.isFirstTimeSetup
          ? Spacing.of(context).insets.horizontal.big
          : MediaQuery.of(context).orientation == Orientation.portrait
              ? Spacing.of(context).insets.exceptBottom.big
              : Spacing.of(context).insets.exceptBottom.normal,
      content: buildContent(),
      actions: actions,
    );
  }

  Widget buildLanguageGrid() {
    List<Language> languages = appModel.languages.values.toList();
    Language selected = appModel.targetLanguage;
    return Wrap(
      spacing: 8,
      runSpacing: 12,
      children: [
        for (Language language in languages)
          SizedBox(
            width: 84,
            child: InkWell(
              borderRadius: BorderRadius.circular(LinguifyColors.radiusMedium),
              onTap: () async {
                await appModel.setTargetLanguage(language);
                appModel.clearDictionaryResultsCache();
                appModel.populateDefaultMapping(language);
                setState(() {});
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      padding: const EdgeInsets.all(3),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          width: 3,
                          color: language == selected
                              ? LinguifyColors.gold
                              : Colors.transparent,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: LinguifyColors.navy.withOpacity(0.12),
                            blurRadius: 6,
                            offset: const Offset(0, 2),
                          ),
                        ],
                      ),
                      child: ClipOval(
                        child: Image.asset(
                          LinguifyLanguages.flagOf(language),
                          width: 52,
                          height: 52,
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => CircleAvatar(
                            radius: 26,
                            backgroundColor: LinguifyColors.navy,
                            child: Text(
                              language.languageCode.toUpperCase(),
                              style: const TextStyle(color: Colors.white),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      language.languageName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: language == selected
                            ? FontWeight.bold
                            : FontWeight.w500,
                        color: LinguifyColors.ink,
                      ),
                    ),
                    Text(
                      LinguifyLanguages.portugueseNameOf(language),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11,
                        color: LinguifyColors.inkMuted,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }

  List<Widget> get actions => [
        buildCloseButton(),
      ];

  Widget buildCloseButton() {
    return TextButton(
      child: Text(t.dialog_close),
      onPressed: () => Navigator.pop(context),
    );
  }

  Widget buildContent() {
    ScrollController contentController = ScrollController();

    return SizedBox(
      width: double.maxFinite,
      child: RawScrollbar(
        thumbVisibility: true,
        thickness: 3,
        controller: contentController,
        child: SingleChildScrollView(
          controller: contentController,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (widget.isFirstTimeSetup)
                Text(
                  t.first_time_setup_description,
                  style: TextStyle(
                    fontSize: textTheme.bodySmall?.fontSize,
                  ),
                  textAlign: TextAlign.justify,
                ),
              if (widget.isFirstTimeSetup) const Space.semiBig(),
              Padding(
                padding: Spacing.of(context).insets.onlyLeft.small,
                child: Text(
                  t.target_language,
                  style: TextStyle(
                    fontSize: 10,
                    color: theme.unselectedWidgetColor,
                  ),
                ),
              ),
              const Space.small(),
              buildLanguageGrid(),
              const Space.small(),
              Padding(
                padding: Spacing.of(context).insets.onlyLeft.small,
                child: Text(
                  t.app_locale,
                  style: TextStyle(
                    fontSize: 10,
                    color: theme.unselectedWidgetColor,
                  ),
                ),
              ),
              JidoujishoDropdown<String>(
                options: JidoujishoLocalisations.localeNames.keys.toList(),
                initialOption: appModel.appLocale.toLanguageTag(),
                generateLabel: (languageTag) =>
                    JidoujishoLocalisations.localeNames[languageTag]!,
                onChanged: (languageTag) {
                  appModel.setAppLocale(languageTag!);
                  setState(() {});
                },
              ),
              const Space.small(),
              ListTile(
                dense: true,
                title: Text.rich(
                  TextSpan(
                    text: '',
                    children: <InlineSpan>[
                      WidgetSpan(
                        child: Icon(
                          Icons.info_rounded,
                          size: textTheme.bodySmall?.fontSize,
                        ),
                      ),
                      const WidgetSpan(
                        child: SizedBox(width: 8),
                      ),
                      TextSpan(
                        text: t.app_locale_warning,
                        style: TextStyle(
                          fontSize: textTheme.bodySmall?.fontSize,
                        ),
                      ),
                    ],
                  ),
                  textAlign: TextAlign.justify,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
