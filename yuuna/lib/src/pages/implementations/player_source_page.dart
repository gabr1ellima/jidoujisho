import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:ui';

import 'package:audio_service/audio_service.dart' as ag;
import 'package:audio_session/audio_session.dart';
import 'package:collection/collection.dart';
import 'package:filesystem_picker/filesystem_picker.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_vlc_player/flutter_vlc_player.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:multi_value_listenable_builder/multi_value_listenable_builder.dart';
import 'package:receive_intent/receive_intent.dart';
import 'package:share_plus/share_plus.dart';
import 'package:spaces/spaces.dart';
import 'package:subtitle/subtitle.dart';
import 'package:wakelock/wakelock.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';
import 'package:yuuna/creator.dart';
import 'package:yuuna/media.dart';
import 'package:yuuna/pages.dart';
import 'package:yuuna/src/pages/implementations/player_comments_page.dart';
import 'package:yuuna/utils.dart';
import 'package:path/path.dart' as path;

/// The media page used for the [PlayerMediaSource].
class PlayerSourcePage extends BaseSourcePage {
  /// Create an instance of this page.
  const PlayerSourcePage({
    required this.source,
    required this.useHistory,
    super.item,
    super.key,
  });

  /// The media source used for this page.
  final MediaSource source;

  /// Whether or not to add media items to history.
  final bool useHistory;

  @override
  BaseSourcePageState createState() => _PlayerSourcePageState();
}

class _PlayerSourcePageState extends BaseSourcePageState<PlayerSourcePage>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  late final VlcPlayerController _playerController;
  late SubtitleItem _subtitleItem;
  late SubtitleItem _emptySubtitleItem;
  late List<SubtitleItem> _subtitleItems;

  late AnimationController _playPauseAnimationController;

  final ValueNotifier<Duration> _positionNotifier =
      ValueNotifier<Duration>(Duration.zero);
  final ValueNotifier<Duration> _durationNotifier =
      ValueNotifier<Duration>(Duration.zero);
  final ValueNotifier<bool> _playingNotifier = ValueNotifier<bool>(true);
  final ValueNotifier<bool> _endedNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _bufferingNotifier = ValueNotifier<bool>(false);

  final ValueNotifier<bool> _isMenuHidden = ValueNotifier<bool>(false);

  late final ValueNotifier<Subtitle?> _currentSubtitle;

  final ValueNotifier<Subtitle?> _shadowingSubtitle =
      ValueNotifier<Subtitle?>(null);
  final ValueNotifier<Subtitle?> _listeningSubtitle =
      ValueNotifier<Subtitle?>(null);
  final ValueNotifier<bool> _subtitleItemNotifier = ValueNotifier<bool>(false);

  /// Second subtitle track shown under the main one (e.g. the translation).
  /// Null when switched off.
  SubtitleItem? _secondarySubtitleItem;
  final ValueNotifier<Subtitle?> _secondarySubtitle =
      ValueNotifier<Subtitle?>(null);

  /// Current playback speed, shown on the speed button.
  late final ValueNotifier<double> _speedNotifier =
      ValueNotifier<double>(appModel.playerPlaybackSpeed);

  /// Whether the blurred translation line has been tapped to reveal it.
  final ValueNotifier<bool> _secondaryRevealed = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _transcriptOpenNotifier =
      ValueNotifier<bool>(false);
  final ValueNotifier<bool> _transcriptBackgroundNotifier =
      ValueNotifier<bool>(false);

  late final ValueNotifier<BlurOptions> _blurOptionsNotifier;
  late final ValueNotifier<SubtitleOptions> _subtitleOptionsNotifier;

  StreamSubscription<void>? _playPauseSubscription;
  StreamSubscription<Duration>? _seekSubscription;
  StreamSubscription<void>? _rewindSubscription;
  StreamSubscription<void>? _fastForwardSubscription;

  Timer? _notPlayingTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  /// Action to perform within the source page upon closing the media.
  @override
  Future<void> onSourcePagePop() async {
    if (_playerInitialised) {
      await _playerController.stop();
    }
  }

  @override
  void dispose() async {
    _playPauseSubscription?.cancel();
    _seekSubscription?.cancel();
    _rewindSubscription?.cancel();
    _fastForwardSubscription?.cancel();

    WidgetsBinding.instance.removeObserver(this);
    appModel.wordStatus.version.removeListener(refreshSubtitleWidget);

    _playerController.dispose();

    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) async {
    switch (state) {
      case AppLifecycleState.resumed:
        _lifecycleActive = true;

        if (!appModel.playerBackgroundPlay) {
          _session.setActive(true);
        } else {
          appModel.audioHandler?.mediaItem.add(
            appModel.audioHandler?.mediaItem.value?.copyWith.call(
              artist: widget.item!.author,
            ),
          );
        }

        if (mounted && appModel.isMediaOpen) {
          if (appModelNoUpdate.isPlayerOrientationPortrait) {
            SystemChrome.setPreferredOrientations([
              DeviceOrientation.portraitUp,
            ]);
          } else {
            SystemChrome.setPreferredOrientations([
              DeviceOrientation.landscapeLeft,
              DeviceOrientation.landscapeRight,
            ]);
          }

          Wakelock.enable();
        }

        break;
      case AppLifecycleState.inactive:
        _lifecycleActive = false;
        if (!appModel.playerBackgroundPlay) {
          _session.setActive(false);
        } else {
          if (appModel.showSubtitlesInNotification &&
              _currentSubtitle.value != null) {
            appModel.audioHandler?.mediaItem.add(
              appModel.audioHandler?.mediaItem.value?.copyWith.call(
                artist: _currentSubtitle.value?.data,
              ),
            );
          }
        }

        if (source is PlayerNetworkStreamSource) {
          await ReceiveIntent.setResult(
            kActivityResultOk,
            action: 'is.xyz.mpv.MPVActivity.result',
            data: {
              'position': _positionNotifier.value.inMilliseconds,
              'duration': _durationNotifier.value.inMilliseconds,
            },
          );
          appModel.shutdown();
        }
        break;
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
      case AppLifecycleState.hidden:
        _lifecycleActive = false;
        if (!appModel.playerBackgroundPlay) {
          _session.setActive(false);
        }
        break;
    }
  }

  /// Controls height of bottom menu.
  static const double _menuHeight = 48;

  /// Allows customisation of opacity of dictionary entries.
  @override
  double get dictionaryBackgroundOpacity => 0.75;

  @override
  double get dictionaryEntryOpacity => 0.5;

  Timer? _menuHideTimer;

  /// Allows programmatic changing of the current text selection.
  final JidoujishoSelectableTextController _selectableTextController =
      JidoujishoSelectableTextController();

  bool _unhideDuringInitFlag = false;

  bool _dialogSmartPaused = false;
  bool _dialogSmartFocusFlag = false;

  bool _lifecycleActive = true;

  /// Subtitle delay. May be temporarily different from saved value.
  Duration get subtitleDelay =>
      Duration(milliseconds: _subtitleOptionsNotifier.value.subtitleDelay);

  /// Current audio allowance. May be temporarily different from saved value.
  Duration get audioAllowance =>
      Duration(milliseconds: _subtitleOptionsNotifier.value.audioAllowance);

  /// This is used to control focus of selected text.
  final FocusNode _dragToSelectFocusNode = FocusNode();

  bool _playerInitialised = false;

  late final AudioSession _session;

  Duration? _bufferingDuration;

  PlayerMediaSource get source => widget.source as PlayerMediaSource;

  /// Executed on dictionary dismiss.
  @override
  void onDictionaryDismiss() {
    dialogSmartResume(
      isSmartFocus: true,
    );

    _selectableTextController.clearSelection();
    super.clearDictionaryResult();
  }

  /// This prepares the player for use and sets a lot of initial variables.
  void initialisePlayer() async {
    if (_playerInitialised) {
      return;
    }

    await Future.delayed(const Duration(seconds: 1), () {});

    appModel.currentMediaPauseStream.listen((event) {
      dialogSmartPause();
    });

    _emptySubtitleItem = SubtitleItem(
      controller: SubtitleController(
        provider: SubtitleProvider.fromString(
          data: '',
          type: SubtitleType.srt,
        ),
      ),
      type: SubtitleItemType.noneSubtitle,
    );

    _subtitleItem = _emptySubtitleItem;
    _playPauseAnimationController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 400),
      reverseDuration: const Duration(milliseconds: 400),
    );

    late final List<dynamic> futures;

    try {
      await source.prepareMediaResources(
          appModel: appModel, ref: ref, item: widget.item!);

      futures = await Future.wait(
        [
          source.preparePlayerController(
            appModel: appModel,
            ref: ref,
            item: widget.item!,
          ),
          source.prepareSubtitles(
            appModel: appModel,
            ref: ref,
            item: widget.item!,
          ),
        ],
      );
    } catch (e) {
      /// Any failure used to leave a black screen with a dead play button.
      /// Show what went wrong instead, so it can be reported.
      bool knownUnavailable =
          e is VideoUnavailableException || e is VideoUnplayableException;
      String errorText = e.toString();
      if (errorText.length > 1200) {
        errorText = '${errorText.substring(0, 1200)}…';
      }
      {
        if (mounted) {
          showDialog(
            barrierDismissible: false,
            context: context,
            builder: (context) {
              return AlertDialog(
                title: Text(
                  t.video_unavailable,
                ),
                content: SingleChildScrollView(
                  child: SelectableText(
                    knownUnavailable
                        ? '${t.video_unavailable_content}\n\n$errorText'
                        : errorText,
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () async {
                      if (mounted) {
                        Navigator.pop(context);
                      }

                      await onSourcePagePop();

                      if (mounted) {
                        Navigator.pop(context, true);
                      }
                      await appModel.closeMedia(
                        ref: ref,
                        mediaSource: appModel.currentMediaSource!,
                        item: widget.item,
                      );
                    },
                    child: Text(t.dialog_close),
                  ),
                ],
              );
            },
          );
          return;
        } else {
          rethrow;
        }
      }
    }

    _playerController = futures.elementAt(0) as VlcPlayerController;
    _subtitleItems = futures.elementAt(1) as List<SubtitleItem>;
    _transcriptBackgroundNotifier.value = appModel.isTranscriptOpaque;

    if (source is PlayerLocalMediaSource) {
      final videoFile = File(widget.item!.mediaIdentifier);
      if (!videoFile.existsSync()) {
        if (mounted) {
          showDialog(
            barrierDismissible: false,
            context: context,
            builder: (context) {
              return AlertDialog(
                title: Text(
                  t.video_file_error,
                ),
                content: Text(
                  t.video_file_error_content,
                  textAlign: TextAlign.justify,
                ),
                actions: [
                  TextButton(
                    onPressed: () async {
                      if (mounted) {
                        Navigator.pop(context);
                      }

                      await onSourcePagePop();

                      if (mounted) {
                        Navigator.pop(context, true);
                      }
                      await appModel.closeMedia(
                        ref: ref,
                        mediaSource: appModel.currentMediaSource!,
                        item: widget.item,
                      );
                    },
                    child: Text(t.dialog_close),
                  ),
                ],
              );
            },
          );
        }
      }
    }

    if (_subtitleItems.isNotEmpty) {
      _subtitleItem = _subtitleItems.first;
    }
    if (!_subtitleItem.controller.initialized) {
      _subtitleItem.controller.initial();
    }

    /// If another readable subtitle track looks like a translation (app
    /// language, English or Portuguese), show it as the second line. It is
    /// blurred until tapped by default, and can be changed or switched off in
    /// the player menu.
    _secondarySubtitleItem = guessTranslationSubtitle();
    if (_secondarySubtitleItem != null &&
        !_secondarySubtitleItem!.controller.initialized) {
      _secondarySubtitleItem!.controller.initial();
    }

    _blurOptionsNotifier = ValueNotifier<BlurOptions>(appModel.blurOptions);

    /// This is so cursed.
    appModel.currentPlayerController = _playerController;
    _currentSubtitle = appModel.currentSubtitle;
    _subtitleOptionsNotifier = appModel.currentSubtitleOptions!;

    _currentSubtitle.value = null;
    appModel.blockCreatorInitialMedia = true;

    final mediaItem = ag.MediaItem(
      id: widget.item!.uniqueKey,
      title: widget.item!.title,
      artist: widget.item!.author,
    );

    final playbackState = ag.PlaybackState(
      controls: [
        ag.MediaControl.rewind,
        if (_playingNotifier.value)
          ag.MediaControl.pause
        else
          ag.MediaControl.play,
        ag.MediaControl.fastForward,
      ],
      systemActions: const {
        ag.MediaAction.seek,
        ag.MediaAction.fastForward,
        ag.MediaAction.rewind,
      },
      androidCompactActionIndices: const [1],
      processingState: ag.AudioProcessingState.ready,
      updatePosition: Duration(seconds: widget.item!.position),
    );

    if (appModel.playerBackgroundPlay) {
      appModel.audioHandler?.mediaItem.add(mediaItem);
      appModel.audioHandler?.playbackState.add(playbackState);

      try {
        appModel.audioHandler?.mediaItem.add(
          appModel.audioHandler?.mediaItem.value?.copyWith.call(
            artUri: source is PlayerYoutubeSource
                ? Uri.parse(
                    widget.item!.extraUrl ?? widget.item!.imageUrl ?? '')
                : Uri.file(
                    source.getOverrideThumbnailFilename(
                      appModel: appModel,
                      item: widget.item!,
                    ),
                  ),
          ),
        );
      } finally {}
    }

    _playerController.addOnInitListener(() async {
      if (!mounted) {
        return;
      }

      initialiseEmbeddedSubtitles(_playerController);

      if (_speedNotifier.value != 1.0) {
        _playerController.setPlaybackSpeed(_speedNotifier.value);
      }

      Future.delayed(const Duration(seconds: 5), () {
        appModel.blockCreatorInitialMedia = false;
      });
    });

    if (mounted && appModel.isMediaOpen) {
      if (appModelNoUpdate.isPlayerOrientationPortrait) {
        await SystemChrome.setPreferredOrientations([
          DeviceOrientation.portraitUp,
        ]);
      } else {
        await SystemChrome.setPreferredOrientations([
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
      }
      await Wakelock.enable();
    }

    _playPauseSubscription = appModel.playStream.listen((_) {
      if (appModel.isCreatorOpen ||
          (_transcriptOpenNotifier.value && !appModel.isTranscriptPlayerMode)) {
        return;
      }
      playPause();
    });
    _seekSubscription = appModel.seekStream.listen((position) async {
      if (appModel.isCreatorOpen ||
          (_transcriptOpenNotifier.value && !appModel.isTranscriptPlayerMode)) {
        return;
      }
      await _playerController.seekTo(position);
      _listeningSubtitle.value = getNearestSubtitle();
      _autoPauseNotifier.value = null;
      _bufferingNotifier.value = true;
      _autoPauseMemory = null;
    });
    _rewindSubscription = appModel.rewindStream.listen((_) async {
      if (appModel.isCreatorOpen ||
          (_transcriptOpenNotifier.value && !appModel.isTranscriptPlayerMode)) {
        return;
      }
      await _playerController.seekTo(_positionNotifier.value -
          Duration(milliseconds: appModel.doubleTapSeekDuration));
      _autoPauseNotifier.value = null;
      _autoPauseMemory = null;
      _bufferingNotifier.value = true;
      _listeningSubtitle.value = getNearestSubtitle();
    });
    _fastForwardSubscription = appModel.fastForwardStream.listen((_) async {
      if (appModel.isCreatorOpen ||
          (_transcriptOpenNotifier.value && !appModel.isTranscriptPlayerMode)) {
        return;
      }
      await _playerController.seekTo(_positionNotifier.value +
          Duration(milliseconds: appModel.doubleTapSeekDuration));
      _autoPauseNotifier.value = null;
      _autoPauseMemory = null;
      _bufferingNotifier.value = true;
      _listeningSubtitle.value = getNearestSubtitle();
    });

    _session = await AudioSession.instance;
    await _session.configure(const AudioSessionConfiguration.music());

    _session.becomingNoisyEventStream.listen((event) async {
      await _playerController.pause();
      _session.setActive(false);
    });

    _session.setActive(true);

    setState(() {
      _playerInitialised = true;
    });

    _playerController.addListener(listener);
    appModel.wordStatus.version.addListener(refreshSubtitleWidget);

    startHideTimer();

    Future.delayed(const Duration(seconds: 3), () {
      _unhideDuringInitFlag = true;
    });
  }

  double _lastAspectRatio = 1;

  Subtitle? _autoPauseMemory;
  bool _lastPlayingState = true;

  bool _fallingBackToClassic = false;

  /// This is called each time the player ticks.
  void listener() async {
    if (!mounted) {
      return;
    }

    /// The owner of this video does not allow the embedded YouTube player:
    /// reopen it in the classic player.
    VlcPlayerController controller = _playerController;
    if (controller is YoutubeWebPlayerController &&
        controller.embedBlocked &&
        !_fallingBackToClassic &&
        widget.source is PlayerYoutubeSource) {
      _fallingBackToClassic = true;
      (widget.source as PlayerYoutubeSource)
          .markEmbedBlocked(controller.videoId);
      Fluttertoast.showToast(
        msg: 'Este vídeo não permite o player do YouTube. Abrindo no player clássico.',
      );
      await appModel.openMedia(
        ref: ref,
        mediaSource: widget.source,
        pushReplacement: true,
        item: widget.item!.copyWith(
          position: _positionNotifier.value.inSeconds,
          duration: _durationNotifier.value.inSeconds,
        ),
      );
      return;
    }

    if (_playerController.value.isInitialized) {
      if (_durationNotifier.value == Duration.zero) {
        appModel.audioHandler?.mediaItem.add(
          appModel.audioHandler?.mediaItem.value?.copyWith.call(
            duration: _playerController.value.duration,
          ),
        );
      }

      _positionNotifier.value = _playerController.value.position;
      _durationNotifier.value = _playerController.value.duration;
      _playingNotifier.value = _playerController.value.isPlaying;
      _endedNotifier.value = _playerController.value.isEnded;

      if (_playerController.value.aspectRatio != _lastAspectRatio) {
        _lastAspectRatio = _playerController.value.aspectRatio;
        setState(() {});
      }

      if (_playingNotifier.value) {
        if (_notPlayingTimer == null) {
          _bufferingDuration = _positionNotifier.value;
        }
        _notPlayingTimer ??= Timer(const Duration(milliseconds: 1000), () {
          _bufferingNotifier.value =
              _bufferingDuration == _positionNotifier.value;
          _notPlayingTimer?.cancel();
          _notPlayingTimer = null;
        });
      } else {
        _bufferingNotifier.value = false;
        _bufferingDuration = null;
      }

      Subtitle? newSubtitle = _subtitleItem.controller
          .durationSearch(_positionNotifier.value + subtitleDelay);

      SubtitleItem? secondaryItem = _secondarySubtitleItem;
      Subtitle? newSecondary = secondaryItem == null
          ? null
          : secondaryItem.controller
              .durationSearch(_positionNotifier.value + subtitleDelay);
      if (_secondarySubtitle.value?.data != newSecondary?.data) {
        _secondarySubtitle.value = newSecondary;
        _secondaryRevealed.value = false;
      }
      String sentence = _currentSubtitle.value?.data ?? '';
      String regex = _subtitleOptionsNotifier.value.regexFilter;
      if (regex.isNotEmpty) {
        sentence = sentence.replaceAll(RegExp(regex), '');
      }

      if (!_transcriptOpenNotifier.value &&
          widget.source.currentSentence.text != sentence) {
        widget.source.setCurrentSentence(
          selection: JidoujishoTextSelection(
            text: sentence,
          ),
        );
      }

      if (_currentSubtitle.value != newSubtitle) {
        if (_currentSubtitle.value != null &&
            newSubtitle == null &&
            appModel.playbackMode == PlaybackMode.condensedPlayback &&
            !_sliderBeingDragged &&
            _subtitleItem.controller.subtitles.length >
                _currentSubtitle.value!.index &&
            !_preventSpamSkip) {
          int index = _currentSubtitle.value!.index;

          Duration seekDuration =
              _subtitleItem.controller.subtitles[index].start - subtitleDelay;

          if ((_positionNotifier.value - seekDuration).abs() >
              const Duration(seconds: 2)) {
            _preventSpamSkip = true;
            _playerController.seekTo(
                _subtitleItem.controller.subtitles[index].start -
                    subtitleDelay);

            Future.delayed(const Duration(seconds: 1), () {
              _preventSpamSkip = false;
            });
          }
        }

        if (appModel.playbackMode == PlaybackMode.autoPausePlayback &&
            _autoPauseNotifier.value == null &&
            _autoPauseNotifier.value != _currentSubtitle.value &&
            !_sliderBeingDragged &&
            _currentSubtitle.value != null &&
            _autoPauseMemory != _currentSubtitle.value) {
          dialogSmartPause();
          _autoPauseMemory = _currentSubtitle.value;
          _autoPauseNotifier.value = _currentSubtitle.value;
        }

        if (_autoPauseNotifier.value != null) {
          _currentSubtitle.value = _autoPauseNotifier.value;
        } else {
          _currentSubtitle.value = newSubtitle;
          // For remembering the last subtitle even if it has disappeared.
        }

        if (appModel.playerBackgroundPlay &&
            appModel.showSubtitlesInNotification &&
            !_sliderBeingDragged &&
            _currentSubtitle.value != null &&
            !_lifecycleActive) {
          appModel.audioHandler?.mediaItem.add(
            appModel.audioHandler?.mediaItem.value?.copyWith.call(
              artist: _currentSubtitle.value?.data,
            ),
          );
        }
      }

      if (_shadowingSubtitle.value != null) {
        Duration allowance = audioAllowance;

        if (allowance == Duration.zero &&
            _subtitleItem.controller.subtitles.isEmpty) {
          allowance = const Duration(seconds: 5);
        }

        if (_positionNotifier.value <
                _shadowingSubtitle.value!.start -
                    subtitleDelay -
                    const Duration(seconds: 15) -
                    allowance ||
            _positionNotifier.value >
                _shadowingSubtitle.value!.end - subtitleDelay + allowance) {
          _playerController.seekTo(
              _shadowingSubtitle.value!.start + subtitleDelay - allowance);

          _bufferingNotifier.value = true;
        }
      }

      if (_listeningSubtitle.value != null) {
        if (_positionNotifier.value <
                _listeningSubtitle.value!.start +
                    subtitleDelay -
                    const Duration(seconds: 15) ||
            _positionNotifier.value >
                _listeningSubtitle.value!.end +
                    subtitleDelay +
                    const Duration(seconds: 5)) {
          _listeningSubtitle.value = null;
        }
      }

      if (_durationNotifier.value != Duration.zero &&
          _positionNotifier.value != Duration.zero) {
        updateHistory();
      }

      if (appModel.playerBackgroundPlay && !_sliderBeingDragged) {
        if (_lastPlayingState != _playingNotifier.value) {
          _lastPlayingState = _playingNotifier.value;

          appModel.audioHandler?.playbackState.add(
            appModel.audioHandler!.playbackState.value.copyWith(
              controls: [
                ag.MediaControl.rewind,
                if (_playingNotifier.value)
                  ag.MediaControl.pause
                else
                  ag.MediaControl.play,
                ag.MediaControl.fastForward,
              ],
              playing: _playingNotifier.value,
              updatePosition: _positionNotifier.value,
            ),
          );
        } else {
          final distance = (_positionNotifier.value.inSeconds -
                  appModel.audioHandler!.playbackState.value.position.inSeconds)
              .abs();

          if (distance > 3) {
            appModel.audioHandler?.playbackState.add(
              appModel.audioHandler!.playbackState.value.copyWith(
                updatePosition: _positionNotifier.value,
              ),
            );
          }
        }
      }
    }
  }

  bool _preventSpamSkip = false;

  final ValueNotifier<Subtitle?> _autoPauseNotifier =
      ValueNotifier<Subtitle?>(null);

  /// This prepares the subtitles included with the video for use.
  void initialiseEmbeddedSubtitles(VlcPlayerController controller) async {
    if (controller.dataSourceType != DataSourceType.file) {
      return;
    }
    appModel.isProcessingEmbeddedSubtitles = true;

    await SubtitleUtils.targetSubtitleFromVideo(
      file: File(controller.dataSource),
      language: appModel.targetLanguage,
      onItemComplete: (item) async {
        _subtitleItems.add(item);

        if (_subtitleItem.type == SubtitleItemType.noneSubtitle) {
          await item.controller.initial();

          _subtitleItem = item;
          _currentSubtitle.value = null;
          widget.source.clearCurrentSentence();
          refreshSubtitleWidget();
        }
        if (_secondarySubtitleItem == null) {
          _secondarySubtitleItem = guessTranslationSubtitle();
          if (_secondarySubtitleItem != null &&
              !_secondarySubtitleItem!.controller.initialized) {
            await _secondarySubtitleItem!.controller.initial();
          }
        }
        _subtitleItemNotifier.value = !_subtitleItemNotifier.value;
      },
    );

    await Future.delayed(const Duration(seconds: 2), () {});

    int embeddedTrackCount = await _playerController.getSpuTracksCount() ?? 0;

    await SubtitleUtils.subtitlesFromVideo(
      file: File(controller.dataSource),
      embeddedTrackCount: embeddedTrackCount,
      onItemComplete: (item) async {
        _subtitleItems.add(item);
        if (_subtitleItem.type == SubtitleItemType.noneSubtitle) {
          await item.controller.initial();
          _subtitleItem = item;
          _currentSubtitle.value = null;
          widget.source.clearCurrentSentence();
          refreshSubtitleWidget();
        }
        if (_secondarySubtitleItem == null) {
          _secondarySubtitleItem = guessTranslationSubtitle();
          if (_secondarySubtitleItem != null &&
              !_secondarySubtitleItem!.controller.initialized) {
            await _secondarySubtitleItem!.controller.initial();
          }
        }
        _subtitleItemNotifier.value = !_subtitleItemNotifier.value;
      },
    );

    appModel.isProcessingEmbeddedSubtitles = false;
  }

  /// This updates the media item to its new position and duration and also
  /// persists the change in media history.
  void updateHistory() async {
    if (source is PlayerNetworkStreamSource) {
      if (_positionNotifier.value.inMilliseconds != 0) {
        ReceiveIntent.setResult(
          kActivityResultOk,
          action: 'is.xyz.mpv.MPVActivity.result',
          data: {
            'position': _positionNotifier.value.inMilliseconds,
            'duration': _durationNotifier.value.inMilliseconds,
          },
        );
      }
    }

    if (!widget.useHistory) {
      return;
    }

    widget.item!.position = _positionNotifier.value.inSeconds;
    widget.item!.duration = _durationNotifier.value.inSeconds;

    if (widget.item!.position != 0) {
      appModel.updateMediaItem(widget.item!);
    }
  }

  @override
  Widget build(BuildContext context) {
    return WillPopScope(
      onWillPop: onWillPop,
      child: Scaffold(
        resizeToAvoidBottomInset: false,
        backgroundColor: Colors.black,
        body: buildBody(),
      ),
    );
  }

  /// This shows the loading indicator when uninitialised and shows
  /// the player once initialised.
  Widget buildBody() {
    if (!_playerInitialised) {
      initialisePlayer();
      return buildLoading();
    }

    if (isPortrait) {
      return buildPortraitBody();
    }

    /// The dictionary is docked to the top with a limited height and the
    /// subtitles are drawn above it, so another word can be tapped while the
    /// dictionary is open (as in Manatan).
    return Stack(
      alignment: Alignment.center,
      children: [
        buildPlayer(),
        buildGestureArea(),
        buildBlurWidget(),
        buildBuffering(),
        buildLandscapeOverlay(),
        Padding(
          padding: EdgeInsets.symmetric(
              horizontal: MediaQuery.of(context).size.width * 0.12),
          child: buildDictionary(),
        ),
        Center(
          child: AspectRatio(
            aspectRatio: 16 / 9,
            child: buildSubtitleArea(),
          ),
        ),
        buildTranscriptCover(),
      ],
    );
  }

  /// Landscape controls in the style of Manatan: no box, a light shade
  /// over the video, the buttons along the top, previous line / play /
  /// next line in the middle, and a thin seek bar with the time at the
  /// bottom. Shown on tap and hidden while playing.
  Widget buildLandscapeOverlay() {
    return ValueListenableBuilder<bool>(
      valueListenable: _isMenuHidden,
      builder: (context, hidden, _) {
        return IgnorePointer(
          ignoring: hidden,
          child: AnimatedOpacity(
            opacity: hidden ? 0.0 : 1.0,
            duration: const Duration(milliseconds: 200),
            child: Theme(
              data: theme.copyWith(
                iconTheme: const IconThemeData(color: Colors.white),
              ),
              child: Stack(
                children: [
                  const IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Color(0x99000000),
                            Color(0x00000000),
                            Color(0x00000000),
                            Color(0xAA000000),
                          ],
                          stops: [0, 0.28, 0.62, 1],
                        ),
                      ),
                      child: SizedBox.expand(),
                    ),
                  ),
                  Align(
                    alignment: Alignment.topCenter,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                      child: Row(
                        children: [
                          JidoujishoIconButton(
                            size: 24,
                            icon: Icons.arrow_back_rounded,
                            tooltip: t.back,
                            onTap: () async {
                              if (await onWillPop()) {
                                if (mounted) {
                                  Navigator.of(context).pop();
                                }
                              }
                            },
                          ),
                          const Spacer(),
                          buildLoopButton(),
                          buildSpeedButton(),
                          buildSourceButton(),
                          buildAudioSubtitlesButton(),
                          buildOptionsButton(),
                        ],
                      ),
                    ),
                  ),
                  Center(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        buildOverlayRoundButton(
                          icon: Icons.replay_rounded,
                          tooltip: 'Previous line / start of this line',
                          onTap: () => seekToAdjacentSubtitle(forward: false),
                        ),
                        const SizedBox(width: 28),
                        MultiValueListenableBuilder(
                          valueListenables: [_playingNotifier, _endedNotifier],
                          builder: (context, values, _) {
                            bool playing = values.elementAt(0);
                            bool ended = values.elementAt(1);
                            return buildOverlayRoundButton(
                              icon: ended
                                  ? Icons.replay_rounded
                                  : playing
                                      ? Icons.pause_rounded
                                      : Icons.play_arrow_rounded,
                              tooltip: playing ? t.pause : t.play,
                              size: 44,
                              onTap: playPause,
                            );
                          },
                        ),
                        const SizedBox(width: 28),
                        buildOverlayRoundButton(
                          icon: Icons.forward_rounded,
                          tooltip: 'Next line',
                          onTap: () => seekToAdjacentSubtitle(forward: true),
                        ),
                      ],
                    ),
                  ),
                  Align(
                    alignment: Alignment.bottomCenter,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
                      child: SizedBox(
                        height: _menuHeight,
                        child: SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            trackHeight: 3,
                            thumbShape: const RoundSliderThumbShape(
                                enabledThumbRadius: 6),
                            overlayShape: const RoundSliderOverlayShape(
                                overlayRadius: 14),
                            inactiveTrackColor: Colors.white24,
                          ),
                          child: Row(
                            children: [
                              buildDurationAndPosition(),
                              buildSlider(),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// Round translucent button in the middle of the landscape controls.
  Widget buildOverlayRoundButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    double size = 30,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.black.withOpacity(0.35),
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: () {
            cancelHideTimer();
            onTap();
            restartHideTimer();
          },
          child: Padding(
            padding: EdgeInsets.all(size * 0.35),
            child: Icon(icon, size: size, color: Colors.white),
          ),
        ),
      ),
    );
  }

  /// Fine adjustment of the subtitle timing in steps of 100 ms (as in
  /// Manatan), saved with the other subtitle options.
  Future<void> showSubtitleSyncSheet() async {
    await showModalBottomSheet(
      context: context,
      useRootNavigator: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          int delay = _subtitleOptionsNotifier.value.subtitleDelay;
          void change(int value) {
            SubtitleOptions options = _subtitleOptionsNotifier.value;
            options.subtitleDelay = value;
            _subtitleOptionsNotifier.value = options;
            appModel.setSubtitleOptions(options);
            refreshSubtitleWidget();
            setSheetState(() {});
          }

          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 20, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'Sincronia da legenda',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'Positivo: a legenda aparece antes. Negativo: depois.',
                    style: TextStyle(color: LinguifyColors.inkMuted),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      OutlinedButton(
                        onPressed: () => change(delay - 500),
                        child: const Text('−500'),
                      ),
                      const SizedBox(width: 6),
                      FilledButton.tonal(
                        onPressed: () => change(delay - 100),
                        child: const Text('−100'),
                      ),
                      SizedBox(
                        width: 96,
                        child: Text(
                          '$delay ms',
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                              fontSize: 18, fontWeight: FontWeight.w700),
                        ),
                      ),
                      FilledButton.tonal(
                        onPressed: () => change(delay + 100),
                        child: const Text('+100'),
                      ),
                      const SizedBox(width: 6),
                      OutlinedButton(
                        onPressed: () => change(delay + 500),
                        child: const Text('+500'),
                      ),
                    ],
                  ),
                  TextButton(
                    onPressed: () => change(0),
                    child: const Text('Zerar'),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  /// Whether the phone is held upright.
  bool get isPortrait =>
      MediaQuery.of(context).orientation == Orientation.portrait;

  /// Spinner shown while the video buffers.
  Widget buildBuffering() {
    return ValueListenableBuilder<bool>(
      valueListenable: _bufferingNotifier,
      builder: (context, isBuffering, _) {
        if (isBuffering) {
          return buildLoading();
        } else {
          return const SizedBox.shrink();
        }
      },
    );
  }

  /// Portrait layout (like Migaku, Manatan and Lexirise): the video on top,
  /// the controls under it, and below a panel with the subtitles and,
  /// under them, the dictionary — so the video and the subtitles are never
  /// covered and any word stays tappable.
  Widget buildPortraitBody() {
    return Container(
      color: LinguifyColors.navy950,
      child: SafeArea(
        bottom: false,
        child: Column(
          children: [
            AspectRatio(
              aspectRatio: 16 / 9,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  buildPlayer(),
                  buildGestureArea(),
                  buildBlurWidget(),
                  buildBuffering(),
                  buildCentralPlayPause(),
                ],
              ),
            ),
            buildPortraitControls(),
            Expanded(
              child: Column(
                children: [
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: MediaQuery.of(context).size.height * 0.3,
                    ),
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(12, 16, 12, 8),
                      child: Center(child: buildSubtitle()),
                    ),
                  ),
                  Expanded(child: buildDictionary()),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The player controls in portrait: the seek bar on one line and the
  /// buttons on another, always visible.
  Widget buildPortraitControls() {
    return Container(
      margin: const EdgeInsets.fromLTRB(8, 8, 8, 0),
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 4),
      decoration: BoxDecoration(
        color: theme.cardColor,
        borderRadius: BorderRadius.circular(LinguifyColors.radiusMedium),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: 36,
            child: Row(
              children: [
                buildSlider(),
                buildDurationAndPosition(),
                const Space.small(),
              ],
            ),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              buildStudyButton(
                icon: Icons.skip_previous_rounded,
                tooltip: 'Previous line / start of this line',
                onTap: () => seekToAdjacentSubtitle(forward: false),
              ),
              buildPlayButton(),
              buildStudyButton(
                icon: Icons.skip_next_rounded,
                tooltip: 'Next line',
                onTap: () => seekToAdjacentSubtitle(forward: true),
              ),
              buildLoopButton(),
              buildSpeedButton(),
              buildSourceButton(),
              buildAudioSubtitlesButton(),
              buildOptionsButton(),
            ],
          ),
        ],
      ),
    );
  }

  /// Dictionary in the player: docked to the top with the height chosen in
  /// the options (landscape), or filling the panel under the subtitles
  /// (portrait).
  @override
  Widget buildTopThreeFourths() {
    if (isPortrait) {
      return buildDictionaryResult();
    }
    return LayoutBuilder(
      builder: (context, constraints) => Align(
        alignment: Alignment.topCenter,
        child: SizedBox(
          height: constraints.maxHeight * appModel.playerDictionaryHeight,
          child: buildDictionaryResult(),
        ),
      ),
    );
  }

  /// Keeps the video alive when the layout changes with the orientation.
  final GlobalKey _playerViewKey = GlobalKey();

  /// This renders the backing player.
  Widget buildPlayer() {
    return Container(
      alignment: Alignment.center,
      height: double.maxFinite,
      width: double.maxFinite,
      color: Colors.black,
      child: Center(
        child: Transform.scale(
          key: _playerViewKey,
          scale: appModel.isStretchToFill && !isPortrait
              ? max(_playerController.value.aspectRatio,
                      MediaQuery.of(context).size.aspectRatio) /
                  min(_playerController.value.aspectRatio,
                      MediaQuery.of(context).size.aspectRatio)
              : 1,
          child: _playerController is YoutubeWebPlayerController
              ? AspectRatio(
                  aspectRatio: 16 / 9,
                  child: YoutubeWebPlayerView(
                    controller:
                        _playerController as YoutubeWebPlayerController,
                  ),
                )
              : VlcPlayer(
                  controller: _playerController,
                  aspectRatio: _playerController.value.aspectRatio,
                  placeholder: buildLoading(),
                  virtualDisplay: false,
                ),
        ),
      ),
    );
  }

  /// This renders over the player to hide it if the transcript is set to be
  /// opaque.
  Widget buildTranscriptCover() {
    return MultiValueListenableBuilder(
      valueListenables: [
        _transcriptBackgroundNotifier,
        _transcriptOpenNotifier,
      ],
      builder: (context, transcriptOpen, _) {
        return Visibility(
          visible: _transcriptOpenNotifier.value &&
              _transcriptBackgroundNotifier.value,
          child: Container(
            alignment: Alignment.center,
            height: double.maxFinite,
            width: double.maxFinite,
            color: Colors.black,
          ),
        );
      },
    );
  }

  bool _dragHorizontal = false;
  bool _dragVertical = false;

  /// This enables gestures for repeating the current subtitle
  /// and for showing the transcript.
  Widget buildGestureArea() {
    return GestureDetector(
      child: buildScrubDetectors(),
      onTapUp: (details) {
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);

        /// A tap outside the open dictionary closes it (and resumes playback
        /// if it was paused for the lookup), instead of toggling the menu.
        if (isDictionaryShown) {
          onDictionaryDismiss();
          return;
        }

        /// In portrait the controls are always shown: a tap plays / pauses.
        /// In landscape a tap on the top part of the screen does the same
        /// (as in Manatan) and elsewhere shows / hides the controls.
        double height = (context.findRenderObject() as RenderBox?)?.size.height ??
            MediaQuery.of(context).size.height;
        if (isPortrait ||
            (_isMenuHidden.value && details.localPosition.dy < height * 0.3)) {
          playPause();
          return;
        }
        toggleMenuVisibility();
      },
      onHorizontalDragStart: (details) {
        _dragHorizontal = false;
      },
      onHorizontalDragUpdate: (details) async {
        if (details.delta.dx.abs() > 20) {
          _dragHorizontal = true;
        }
      },
      onHorizontalDragEnd: (details) async {
        /// Swipe right: next line. Swipe left: previous line (or the start
        /// of the current one).
        if (_dragHorizontal) {
          _dragHorizontal = false;
          double velocity = details.primaryVelocity ?? 0;
          seekToAdjacentSubtitle(forward: velocity > 0);
        }
      },
      onVerticalDragStart: (details) {
        _dragVertical = false;
      },
      onVerticalDragUpdate: (details) async {
        if (details.delta.dy.abs() > 5) {
          _dragVertical = true;
        }
      },
      onVerticalDragEnd: (details) {
        if (_dragVertical) {
          _dragVertical = false;
          openTranscript();
        }
      },
    );
  }

  Future<void> repeatCurrentSubtitle() async {
    Subtitle? nearestSubtitle = getNearestSubtitle();

    _listeningSubtitle.value = nearestSubtitle;

    if (nearestSubtitle != null) {
      await _playerController.seekTo(nearestSubtitle.start - subtitleDelay);
      _bufferingNotifier.value = true;
    }
  }

  Future<void> openTranscript() async {
    clearDictionaryResult();

    bool exporting = false;
    bool shouldResume = !_dialogSmartPaused;
    if (!appModel.isTranscriptPlayerMode) {
      await dialogSmartPause();
    }

    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    await Future.delayed(const Duration(milliseconds: 5), () {});

    _transcriptOpenNotifier.value = true;

    _menuHideTimer?.cancel();
    _isMenuHidden.value = true;

    try {
      await appModel.temporarilyDisableStatusBarHiding(action: () async {
        await Navigator.push(
          context,
          PageRouteBuilder(
            opaque: false,
            pageBuilder: (context, _, __) => PlayerTranscriptPage(
              title: widget.item!.title,
              subtitleController: _subtitleItem.controller,
              subtitles: _subtitleItem.controller.subtitles,
              currentSubtitle: _currentSubtitle,
              autoPauseNotifier: _autoPauseNotifier,
              subtitleOptions: _subtitleOptionsNotifier.value,
              controller: _playerController,
              nearestSubtitle: getNearestSubtitle(),
              playingNotifier: _playingNotifier,
              endedNotifier: _endedNotifier,
              transcriptBackgroundNotifier: _transcriptBackgroundNotifier,
              alignMode: false,
              onTap: (index) async {
                final navigator = Navigator.of(context);
                await Future.delayed(const Duration(milliseconds: 5), () {});
                await SystemChrome.setEnabledSystemUIMode(
                    SystemUiMode.immersiveSticky);
                navigator.pop();
                await _playerController.seekTo(
                    _subtitleItem.controller.subtitles[index].start -
                        subtitleDelay);
                _autoPauseNotifier.value = null;
                _bufferingNotifier.value = true;
                _listeningSubtitle.value =
                    _subtitleItem.controller.subtitles[index];

                if (_shadowingSubtitle.value != null) {
                  _shadowingSubtitle.value =
                      _subtitleItem.controller.subtitles[index];
                }

                if (!_playingNotifier.value) {
                  _playerController.play();
                }
              },
              onLongPress: (index) async {
                Navigator.pop(context);
                exporting = true;

                await exportMultipleSubtitles(index);
                if (shouldResume) {
                  await dialogSmartResume();
                }
              },
            ),
          ),
        );
      });
    } finally {
      (widget.source as PlayerMediaSource).clearTranscriptSubtitle();
      widget.source.setCurrentSentence(
        selection: JidoujishoTextSelection(
          text: _currentSubtitle.value?.data ?? '',
        ),
      );
      _transcriptOpenNotifier.value = false;
    }

    if (!exporting) {
      if (shouldResume) {
        await dialogSmartResume();
      }

      await Future.delayed(const Duration(milliseconds: 5), () {});
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }
  }

  /// This allows export of multiple subtitles as one sentence and
  /// for multiple images.
  Future<void> exportMultipleSubtitles(int selectedIndex) async {
    int maxSubtitles = 10;

    Subtitle? nearestSubtitle = getNearestSubtitle();
    if (nearestSubtitle == null) {
      return;
    }

    List<Subtitle> subtitles = _subtitleItem.controller.subtitles;
    List<Subtitle> selectedSubtitles = [];

    if (selectedIndex < nearestSubtitle.index - 1) {
      for (int i = selectedIndex; i <= nearestSubtitle.index - 1; i++) {
        selectedSubtitles.add(subtitles[i]);
        if (selectedSubtitles.length == maxSubtitles) {
          break;
        }
      }
    } else if (selectedIndex > nearestSubtitle.index - 1) {
      for (int i = nearestSubtitle.index - 1; i <= selectedIndex; i++) {
        selectedSubtitles.add(subtitles[i]);
        if (selectedSubtitles.length == maxSubtitles) {
          break;
        }
      }
    } else {
      selectedSubtitles.add(nearestSubtitle);
    }
    await openCardCreator(selectedSubtitles);
  }

  /// This allows the user to double tap to seek.
  Widget buildScrubDetectors() {
    return Row(
      children: [
        Expanded(
          child: GestureDetector(
            onDoubleTap: () async {
              cancelHideTimer();

              await _playerController.seekTo(_positionNotifier.value -
                  Duration(milliseconds: appModel.doubleTapSeekDuration));
              _autoPauseNotifier.value = null;
              _autoPauseMemory = null;
              _bufferingNotifier.value = true;
              _listeningSubtitle.value = getNearestSubtitle();

              if (!_isMenuHidden.value) {
                _menuHideTimer = Timer(const Duration(seconds: 3), () {
                  if (_playingNotifier.value) {
                    _isMenuHidden.value = true;
                  }
                });
              }
            },
            child: const SizedBox.expand(
              child: ColoredBox(
                color: Colors.transparent,
              ),
            ),
          ),
        ),
        Expanded(
          child: GestureDetector(
            onDoubleTap: () async {
              cancelHideTimer();

              await _playerController.seekTo(_positionNotifier.value +
                  Duration(milliseconds: appModel.doubleTapSeekDuration));
              _autoPauseNotifier.value = null;
              _autoPauseMemory = null;
              _bufferingNotifier.value = true;
              _listeningSubtitle.value = getNearestSubtitle();

              if (!_isMenuHidden.value) {
                _menuHideTimer = Timer(const Duration(seconds: 3), () {
                  if (_playingNotifier.value) {
                    _isMenuHidden.value = true;
                  }
                });
              }
            },
            child: const SizedBox.expand(
              child: ColoredBox(
                color: Colors.transparent,
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// This renders the blur widget that can be used to mask
  /// burned in subtitles.
  Widget buildBlurWidget() {
    return ResizeableWidget(
      notifier: _blurOptionsNotifier,
    );
  }

  /// This affects the visibility of the bottom menu depending
  /// on the state of the menu timeout.
  Widget buildMenuArea() {
    return Align(
      alignment: Alignment.topCenter,
      child: ValueListenableBuilder<bool>(
        valueListenable: _isMenuHidden,
        builder: (context, value, _) {
          return AnimatedOpacity(
            opacity: value ? 0.0 : 1.0,
            duration: const Duration(milliseconds: 200),
            child: buildMenuContent(),
          );
        },
      ),
    );
  }

  /// This arranges the contents of the bottom menu.
  Widget buildMenuContent() {
    return Align(
      alignment: Alignment.bottomCenter,
      child: AbsorbPointer(
        absorbing: _isMenuHidden.value,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                height: _menuHeight,
                decoration: BoxDecoration(
                  color: theme.cardColor.withOpacity(0.92),
                  borderRadius:
                      BorderRadius.circular(LinguifyColors.radiusMedium),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x330A1730),
                      blurRadius: 16,
                      offset: Offset(0, 4),
                    ),
                  ],
                ),
                child: GestureDetector(
                  onTap: toggleMenuVisibility,
                  child: Row(
                    children: [
                      const Space.small(),
                      if (appModel.isPlayerStudyBarShown)
                        buildStudyButton(
                          icon: Icons.skip_previous_rounded,
                          tooltip: 'Previous line / start of this line',
                          onTap: () => seekToAdjacentSubtitle(forward: false),
                        ),
                      buildPlayButton(),
                      if (appModel.isPlayerStudyBarShown)
                        buildStudyButton(
                          icon: Icons.skip_next_rounded,
                          tooltip: 'Next line',
                          onTap: () => seekToAdjacentSubtitle(forward: true),
                        ),
                      /// In portrait there is no room for the time as well.
                      if (!appModel.isPlayerStudyBarShown ||
                          MediaQuery.of(context).orientation ==
                              Orientation.landscape)
                        buildDurationAndPosition(),
                      buildSlider(),
                      if (appModel.isPlayerStudyBarShown) buildLoopButton(),
                      if (appModel.isPlayerStudyBarShown) buildSpeedButton(),
                      buildSourceButton(),
                      buildAudioSubtitlesButton(),
                      buildOptionsButton(),
                      const Space.small(),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// A compact study control in the player bar.
  Widget buildStudyButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    bool active = false,
  }) {
    return Material(
      color: Colors.transparent,
      child: Tooltip(
        message: tooltip,
        child: InkWell(
          borderRadius: BorderRadius.circular(LinguifyColors.radiusSmall),
          onTap: () {
            cancelHideTimer();
            onTap();
            restartHideTimer();
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
            decoration: BoxDecoration(
              color: active ? LinguifyColors.gold : Colors.transparent,
              borderRadius: BorderRadius.circular(LinguifyColors.radiusSmall),
            ),
            child: Icon(icon,
                size: 24,
                color: active || isPortrait
                    ? LinguifyColors.navy
                    : Colors.white),
          ),
        ),
      ),
    );
  }

  /// Loops the current line (shadowing); gold while active.
  Widget buildLoopButton() {
    return ValueListenableBuilder<Subtitle?>(
      valueListenable: _shadowingSubtitle,
      builder: (context, looping, _) => buildStudyButton(
        icon: Icons.repeat_one_rounded,
        tooltip: 'Loop this line',
        active: looping != null,
        onTap: setShadowingSubtitle,
      ),
    );
  }

  /// Shows the playback speed; tap to change it.
  Widget buildSpeedButton() {
    return ValueListenableBuilder<double>(
      valueListenable: _speedNotifier,
      builder: (context, speed, _) => Material(
        color: Colors.transparent,
        child: Tooltip(
          message: 'Playback speed',
          child: InkWell(
            borderRadius: BorderRadius.circular(LinguifyColors.radiusSmall),
            onTap: () {
              cancelHideTimer();
              showSpeedSheet();
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              decoration: BoxDecoration(
                color: speed != 1.0 ? LinguifyColors.gold : Colors.transparent,
                borderRadius:
                    BorderRadius.circular(LinguifyColors.radiusSmall),
              ),
              child: Text(
                '${speed.toStringAsFixed(speed == speed.roundToDouble() ? 1 : 2)}×',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: speed != 1.0 || isPortrait
                      ? LinguifyColors.navy
                      : Colors.white,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Restarts the timer that hides the menu while playing.
  void restartHideTimer() {
    _menuHideTimer?.cancel();
    _menuHideTimer = Timer(const Duration(seconds: 3), () {
      if (_playingNotifier.value) {
        _isMenuHidden.value = true;
      }
    });
  }

  /// Jumps to the start of the next line, or to the start of the current or
  /// previous line (like the previous-track button of a music player).
  Future<void> seekToAdjacentSubtitle({required bool forward}) async {
    List<Subtitle> subtitles = _subtitleItem.controller.subtitles;
    if (subtitles.isEmpty) {
      return;
    }

    Duration position = _positionNotifier.value + subtitleDelay;
    Subtitle? target;

    if (forward) {
      target = subtitles.firstWhereOrNull(
          (e) => e.start > position + const Duration(milliseconds: 200));
    } else {
      Subtitle? current = subtitles.lastWhereOrNull((e) => e.start <= position);
      if (current == null) {
        target = subtitles.first;
      } else if (position - current.start > const Duration(milliseconds: 1500)) {
        target = current;
      } else {
        int index = subtitles.indexOf(current);
        target = index > 0 ? subtitles[index - 1] : current;
      }
    }

    if (target == null) {
      return;
    }

    _autoPauseNotifier.value = null;
    _autoPauseMemory = null;
    if (_shadowingSubtitle.value != null) {
      _shadowingSubtitle.value = target;
    }
    await _playerController.seekTo(target.start - subtitleDelay);
    _bufferingNotifier.value = true;
    _listeningSubtitle.value = target;
  }

  /// Lets the user pick a playback speed (remembered for next videos).
  Future<void> showSpeedSheet() async {
    const List<double> speeds = [0.5, 0.65, 0.75, 0.85, 1.0, 1.15, 1.25, 1.5];
    await showModalBottomSheet(
      context: context,
      useRootNavigator: true,
      builder: (_) => JidoujishoBottomSheet(
        scrollToExtent: false,
        options: speeds
            .map(
              (speed) => JidoujishoBottomSheetOption(
                label: speed == 1.0 ? '1.0× (normal)' : '$speed×',
                icon: Icons.speed_rounded,
                active: _speedNotifier.value == speed,
                action: () async {
                  _speedNotifier.value = speed;
                  appModel.setPlayerPlaybackSpeed(speed);
                  await _playerController.setPlaybackSpeed(speed);
                },
              ),
            )
            .toList(),
      ),
    );
    restartHideTimer();
  }

  /// This shows the play/pause button in the bottomleft of the screen.
  Widget buildPlayButton() {
    return MultiValueListenableBuilder(
      valueListenables: [
        _playingNotifier,
        _endedNotifier,
      ],
      builder: (context, values, _) {
        bool playing = values.elementAt(0);
        bool ended = values.elementAt(1);

        return Material(
          color: Colors.transparent,
          child: JidoujishoIconButton(
            size: 24,
            icon: ended
                ? Icons.replay_rounded
                : playing
                    ? Icons.pause_rounded
                    : Icons.play_arrow_rounded,
            tooltip: ended
                ? t.replay
                : playing
                    ? t.pause
                    : t.play,
            onTap: () async {
              await playPause();
            },
          ),
        );
      },
    );
  }

  /// This gets the icon for the central play/pause button.
  Widget getCentralIcon() {
    if (_playerController.value.isEnded) {
      return const Icon(Icons.replay_rounded, size: 32);
    } else {
      if (!_playerController.value.isInitialized) {
        return const Icon(Icons.play_arrow_rounded, color: Colors.transparent);
      }

      if (!_playerController.value.isPlaying) {
        return const Icon(Icons.play_arrow_rounded);
      }

      return AnimatedIcon(
        icon: AnimatedIcons.play_pause,
        progress: _playPauseAnimationController,
        size: 32,
      );
    }
  }

  /// Shows when the player is paused, and can be used to play/pause the player.
  Widget buildCentralPlayPause() {
    return MultiValueListenableBuilder(
      valueListenables: [
        _playingNotifier,
        _endedNotifier,
        _transcriptOpenNotifier,
      ],
      builder: (context, values, _) {
        bool playing = values.elementAt(0);
        bool ended = values.elementAt(1);
        bool transcriptOpen = values.elementAt(2);

        if (transcriptOpen) {
          return const SizedBox.shrink();
        }

        return Center(
          child: AnimatedOpacity(
            opacity: _unhideDuringInitFlag && (!playing || ended) ? 1.0 : 0.0,
            duration: const Duration(milliseconds: 300),
            child: GestureDetector(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Theme.of(context).cardColor.withOpacity(0.9),
                  borderRadius: BorderRadius.circular(48),
                ),
                child: Padding(
                  padding: Spacing.of(context).insets.all.normal,
                  child: IconButton(
                    icon: getCentralIcon(),
                    onPressed: () async {
                      await playPause();
                    },
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// Shows current position and duration.
  Widget buildDurationAndPosition() {
    return MultiValueListenableBuilder(
      valueListenables: [
        _durationNotifier,
        _positionNotifier,
        _endedNotifier,
        _shadowingSubtitle,
      ],
      builder: (context, values, _) {
        Duration duration = values.elementAt(0);
        Duration position = values.elementAt(1);
        bool isEnded = values.elementAt(2);
        Subtitle? shadowingSubtitle = values.elementAt(3);

        if (duration == Duration.zero) {
          return const SizedBox.shrink();
        }

        String getPositionText() {
          if (isEnded && shadowingSubtitle == null) {
            position = duration;
          }

          return JidoujishoTimeFormat.getVideoDurationText(position).trim();
        }

        String getDurationText() {
          Duration allowance = audioAllowance;
          if (allowance == Duration.zero &&
              _subtitleItem.controller.subtitles.isEmpty) {
            allowance = const Duration(seconds: 5);
          }

          if (shadowingSubtitle != null) {
            duration = shadowingSubtitle.end + subtitleDelay + allowance;
          }

          return JidoujishoTimeFormat.getVideoDurationText(duration).trim();
        }

        return Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: setShadowingSubtitle,
            child: Tooltip(
              message: t.shadowing_mode,
              child: Container(
                alignment: Alignment.center,
                height: _menuHeight,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Text(
                  '${getPositionText()} / ${getDurationText()}',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: (shadowingSubtitle != null)
                        ? LinguifyColors.goldDeep
                        : (appModel.isDarkMode || !isPortrait)
                            ? Colors.white
                            : Colors.black,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  bool _sliderBeingDragged = false;

  /// Shows the slider representing duration and position.
  Widget buildSlider() {
    return MultiValueListenableBuilder(
      valueListenables: [
        _durationNotifier,
        _positionNotifier,
        _endedNotifier,
      ],
      builder: (context, values, _) {
        Duration duration = values.elementAt(0);
        Duration position = values.elementAt(1);
        bool isEnded = values.elementAt(2);

        bool validPosition = duration.compareTo(position) >= 0;
        double sliderValue = validPosition ? position.inSeconds.toDouble() : 0;

        if (isEnded) {
          sliderValue = 1;
        }

        return Expanded(
          child: Slider(
            activeColor: LinguifyColors.goldDeep,
            inactiveColor:
                isPortrait ? Theme.of(context).unselectedWidgetColor : null,
            value: sliderValue,
            max: (!validPosition || isEnded)
                ? 1.0
                : _playerController.value.duration.inSeconds.toDouble(),
            onChangeStart: (value) {
              _dialogSmartPaused = false;
              _dialogSmartFocusFlag = false;
              _sliderBeingDragged = true;

              cancelHideTimer();
            },
            onChangeEnd: (value) {
              if (!_isMenuHidden.value) {
                _menuHideTimer = Timer(const Duration(seconds: 3), () {
                  if (_playingNotifier.value) {
                    _isMenuHidden.value = true;
                  }
                });
              }
              _sliderBeingDragged = false;
              _bufferingNotifier.value = true;
            },
            onChanged: validPosition
                ? (progress) {
                    cancelHideTimer();

                    sliderValue = progress.floor().toDouble();
                    _playerController.setTime(sliderValue.toInt() * 1000);
                    _listeningSubtitle.value = getNearestSubtitle();
                    _autoPauseNotifier.value = null;
                    _autoPauseMemory = null;
                  }
                : null,
          ),
        );
      },
    );
  }

  /// This builds the source-specific button.
  Widget buildSourceButton() {
    MediaSource source = widget.item!.getMediaSource(appModel: appModel);
    if (source is PlayerLocalMediaSource) {
      return buildPickVideoFileButton();
    } else if (source is PlayerYoutubeSource) {
      return Row(
        children: [
          buildCommentsButton(),
          buildChangeQualityButton(),
        ],
      );
    }
    return const SizedBox.shrink();
  }

  Widget buildPickVideoFileButton() {
    PlayerLocalMediaSource source = widget.item!
        .getMediaSource(appModel: appModel) as PlayerLocalMediaSource;

    return Material(
      color: Colors.transparent,
      child: JidoujishoIconButton(
        size: 24,
        icon: Icons.perm_media_rounded,
        tooltip: t.pick_video_file,
        onTap: () async {
          bool shouldResume = !_dialogSmartPaused;
          dialogSmartPause();

          await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
          await Future.delayed(const Duration(milliseconds: 5), () {});
          if (context.mounted) {
            await source.pickVideoFile(
              appModel: appModel,
              context: context,
              ref: ref,
              pushReplacement: true,
              onFileSelected: (path) async {
                await _playerController.stop();
              },
            );
          }

          if (mounted) {
            await Future.delayed(const Duration(milliseconds: 5), () {});
            await SystemChrome.setEnabledSystemUIMode(
                SystemUiMode.immersiveSticky);

            if (shouldResume) {
              await dialogSmartResume();
            }
          }
        },
      ),
    );
  }

  Widget buildChangeQualityButton() {
    PlayerYoutubeSource source =
        widget.item!.getMediaSource(appModel: appModel) as PlayerYoutubeSource;

    return Material(
      color: Colors.transparent,
      child: JidoujishoIconButton(
        size: 24,
        icon: Icons.video_settings_rounded,
        tooltip: t.change_quality,
        onTap: () async {
          StreamManifest manifest = source.getStreamManifest(widget.item!);

          await showModalBottomSheet(
            context: context,
            isScrollControlled: true,
            useRootNavigator: true,
            builder: (context) => JidoujishoBottomSheet(
              options: getQualityOptions(
                manifest: manifest,
              ),
            ),
          );
        },
      ),
    );
  }

  Widget buildCommentsButton() {
    return Material(
      color: Colors.transparent,
      child: JidoujishoIconButton(
        size: 24,
        icon: Icons.comment_outlined,
        tooltip: t.comments,
        onTap: () async {
          clearDictionaryResult();

          await dialogSmartPause();
          await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
          await Future.delayed(const Duration(milliseconds: 5), () {});

          try {
            widget.source.setShouldGenerateAudio(value: false);

            await appModel.temporarilyDisableStatusBarHiding(action: () async {
              await Navigator.of(context).push(
                PageRouteBuilder(
                  opaque: false,
                  pageBuilder: (context, _, __) =>
                      PlayerCommentsPage(videoUrl: widget.item!.uniqueKey),
                  settings: RouteSettings(
                    name: (PlayerCommentsPage).toString(),
                  ),
                ),
              );
            });
          } finally {
            widget.source.setShouldGenerateAudio(value: true);
            widget.source.setCurrentSentence(
              selection: JidoujishoTextSelection(
                text: _currentSubtitle.value?.data ?? '',
              ),
            );
          }

          await Future.delayed(const Duration(milliseconds: 5), () {});
          await SystemChrome.setEnabledSystemUIMode(
              SystemUiMode.immersiveSticky);
          await dialogSmartResume();
        },
      ),
    );
  }

  List<JidoujishoBottomSheetOption> getQualityOptions({
    required StreamManifest manifest,
  }) {
    PlayerYoutubeSource source =
        widget.item!.getMediaSource(appModel: appModel) as PlayerYoutubeSource;

    List<JidoujishoBottomSheetOption> options = [];

    List<VideoQuality> qualities = source.getVideoQualities(manifest);

    for (VideoQuality quality in qualities) {
      String currentQualityVideoUrl = source.getVideoUrlForQuality(
        manifest: manifest,
        quality: quality,
      );
      bool active = currentQualityVideoUrl == _playerController.dataSource;

      JidoujishoBottomSheetOption option = JidoujishoBottomSheetOption(
        label: quality.label,
        icon: quality.icon,
        active: currentQualityVideoUrl == _playerController.dataSource,
        action: () async {
          source.setPreferredQuality(quality);

          if (!active) {
            await _playerController.stop();

            appModel.openMedia(
              mediaSource: source,
              ref: ref,
              item: widget.item,
              pushReplacement: true,
            );
          }
        },
      );

      options.add(option);
    }

    return options;
  }

  /// This is the second bottomrightmost button in the menu.
  Widget buildAudioSubtitlesButton() {
    JidoujishoBottomSheetOption audioOption = JidoujishoBottomSheetOption(
      label: t.player_option_select_audio,
      icon: Icons.music_note_outlined,
      action: () async {
        Map<int, String> audioEmbeddedTracks =
            await _playerController.getAudioTracks();
        int audioTrack = await _playerController.getAudioTrack() ?? 0;
        if (context.mounted) {
          await showModalBottomSheet(
            context: context,
            isScrollControlled: true,
            useRootNavigator: true,
            builder: (_) => JidoujishoBottomSheet(
              options: getAudioDialogOptions(
                  embeddedTracks: audioEmbeddedTracks, audioTrack: audioTrack),
            ),
          );
        }
      },
    );
    List<JidoujishoBottomSheetOption> options = [];
    MediaSource source = widget.item!.getMediaSource(appModel: appModel);
    if (source is! PlayerYoutubeSource) {
      options.add(audioOption);
    }

    options.addAll([
      JidoujishoBottomSheetOption(
        label: t.player_option_select_subtitle,
        icon: Icons.subtitles_outlined,
        action: () async {
          Map<int, String> subtitleEmbeddedTracks =
              await _playerController.getSpuTracks();

          if (source is PlayerNetworkStreamSource) {
            Fluttertoast.showToast(msg: t.network_subtitles_warning);
          }
          if (context.mounted) {
            await showModalBottomSheet(
              context: context,
              isScrollControlled: true,
              useRootNavigator: true,
              builder: (_) => ValueListenableBuilder(
                valueListenable: _subtitleItemNotifier,
                builder: (_, __, child) {
                  return JidoujishoBottomSheet(
                    scrollToExtent: false,
                    options: getSubtitleDialogOptions(subtitleEmbeddedTracks),
                  );
                },
              ),
            );
          }

          refreshSubtitleWidget();
        },
      ),
      JidoujishoBottomSheetOption(
        label: 'Translation subtitle (second line)',
        icon: Icons.translate_rounded,
        action: () async {
          Map<int, String> subtitleEmbeddedTracks =
              await _playerController.getSpuTracks();
          if (context.mounted) {
            await showModalBottomSheet(
              context: context,
              isScrollControlled: true,
              useRootNavigator: true,
              builder: (_) => ValueListenableBuilder(
                valueListenable: _subtitleItemNotifier,
                builder: (_, __, child) {
                  return JidoujishoBottomSheet(
                    scrollToExtent: false,
                    options: getSecondarySubtitleDialogOptions(
                        subtitleEmbeddedTracks),
                  );
                },
              ),
            );
          }
          refreshSubtitleWidget();
        },
      ),
      JidoujishoBottomSheetOption(
        label: t.player_align_subtitle_transcript,
        icon: Icons.timer_rounded,
        action: () async {
          final navigator = Navigator.of(context);
          clearDictionaryResult();

          bool shouldResume = !_dialogSmartPaused;

          await dialogSmartPause();

          await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
          await Future.delayed(const Duration(milliseconds: 5), () {});

          _transcriptOpenNotifier.value = true;

          await navigator.push(
            PageRouteBuilder(
              opaque: false,
              pageBuilder: (context, _, __) => PlayerTranscriptPage(
                title: widget.item!.title,
                subtitles: _subtitleItem.controller.subtitles,
                subtitleController: _subtitleItem.controller,
                controller: _playerController,
                autoPauseNotifier: _autoPauseNotifier,
                playingNotifier: _playingNotifier,
                endedNotifier: _endedNotifier,
                nearestSubtitle: getNearestSubtitle(),
                currentSubtitle: _currentSubtitle,
                subtitleOptions: _subtitleOptionsNotifier.value,
                transcriptBackgroundNotifier: _transcriptBackgroundNotifier,
                alignMode: true,
                onTap: (index) async {
                  Navigator.pop(context);
                  Subtitle subtitle = _subtitleItem.controller.subtitles[index];

                  _subtitleOptionsNotifier.value.subtitleDelay =
                      subtitle.start.inMilliseconds -
                          _positionNotifier.value.inMilliseconds;
                  Fluttertoast.showToast(
                    msg: t.subtitle_delay_set(
                        ms: _subtitleOptionsNotifier.value.subtitleDelay),
                  );

                  refreshSubtitleWidget();
                },
                onLongPress: (index) async {
                  Navigator.pop(context);
                  Subtitle subtitle = _subtitleItem.controller.subtitles[index];

                  _subtitleOptionsNotifier.value.subtitleDelay =
                      subtitle.start.inMilliseconds -
                          _positionNotifier.value.inMilliseconds;
                  Fluttertoast.showToast(
                    msg: t.subtitle_delay_set(
                        ms: _subtitleOptionsNotifier.value.subtitleDelay),
                  );

                  refreshSubtitleWidget();
                },
              ),
            ),
          );

          _transcriptOpenNotifier.value = false;

          await Future.delayed(const Duration(milliseconds: 5), () {});
          await SystemChrome.setEnabledSystemUIMode(
              SystemUiMode.immersiveSticky);

          if (shouldResume) {
            await dialogSmartResume();
          }
        },
      ),
      JidoujishoBottomSheetOption(
        label: t.player_option_subtitle_appearance,
        icon: Icons.text_fields_rounded,
        action: () async {
          bool shouldResume = !_dialogSmartPaused;
          await dialogSmartPause();
          if (context.mounted) {
            await showDialog(
              context: context,
              builder: (context) => SubtitleOptionsDialogPage(
                notifier: _subtitleOptionsNotifier,
              ),
            );
          }

          if (shouldResume) {
            await dialogSmartResume();
          }
        },
      ),
      JidoujishoBottomSheetOption(
        label: t.player_option_blur_preferences,
        icon: Icons.blur_circular_sharp,
        action: () async {
          await showModalBottomSheet(
            context: context,
            isScrollControlled: true,
            useRootNavigator: true,
            builder: (context) => JidoujishoBottomSheet(
              options: getBlurOptions(),
            ),
          );
        },
      ),
      JidoujishoBottomSheetOption(
        label: t.player_option_load_subtitles,
        icon: Icons.upload_file_rounded,
        action: () async {
          bool shouldResume = !_dialogSmartPaused;
          await dialogSmartPause();
          await importExternalSubtitle();
          if (shouldResume) {
            await dialogSmartResume();
          }
        },
      ),
    ]);

    return Material(
      color: Colors.transparent,
      child: JidoujishoIconButton(
        size: 24,
        icon: Icons.queue_music_outlined,
        tooltip: t.audio_subtitles,
        onTap: () async {
          if (await _playerController.getAudioTracksCount() == 0) {
            options.remove(audioOption);
          }
          if (context.mounted) {
            await showModalBottomSheet(
              context: context,
              isScrollControlled: true,
              useRootNavigator: true,
              builder: (_) => JidoujishoBottomSheet(
                options: options,
              ),
            );
          }
        },
      ),
    );
  }

  /// These options are shown when having selected to view the
  /// blur widget options.
  List<JidoujishoBottomSheetOption> getBlurOptions() {
    List<JidoujishoBottomSheetOption> options = [
      JidoujishoBottomSheetOption(
        label: t.player_option_blur_use,
        active: appModel.blurOptions.visible,
        icon: appModel.blurOptions.visible
            ? Icons.blur_on_outlined
            : Icons.blur_off_outlined,
        action: () async {
          BlurOptions options = appModel.blurOptions;
          options.visible = !options.visible;
          appModel.setBlurOptions(options);
          _blurOptionsNotifier.value = options;
        },
      ),
      JidoujishoBottomSheetOption(
        label: t.player_option_blur_options,
        icon: Icons.blur_circular_sharp,
        action: () async {
          bool shouldResume = !_dialogSmartPaused;
          await dialogSmartPause();
          if (context.mounted) {
            await showDialog(
              context: context,
              builder: (context) => const BlurOptionsDialogPage(),
            );
          }
          _blurOptionsNotifier.value = appModel.blurOptions;
          if (shouldResume) {
            await dialogSmartResume();
          }
        },
      ),
      JidoujishoBottomSheetOption(
        label: t.player_option_blur_reset,
        icon: Icons.timer_sharp,
        action: () async {
          BlurOptions options = appModel.blurOptions;
          options.left = -1;
          options.top = -1;
          options.width = 200;
          options.height = 200;

          appModel.setBlurOptions(options);
          _blurOptionsNotifier.value = options;
        },
      ),
    ];

    return options;
  }

  /// This lists all the current available audio tracks.
  List<JidoujishoBottomSheetOption> getAudioDialogOptions({
    required Map<int, String> embeddedTracks,
    required int audioTrack,
  }) {
    List<JidoujishoBottomSheetOption> options = [];

    embeddedTracks.forEach((index, label) {
      JidoujishoBottomSheetOption option = JidoujishoBottomSheetOption(
        label: '${t.player_option_audio} - $label',
        icon: Icons.music_note_outlined,
        active: audioTrack == index,
        action: () async {
          await _playerController.setAudioTrack(index);
        },
      );

      options.add(option);
    });

    return options;
  }

  /// This appropriately labels a given subtitle item.
  String getSubtitleLabel({
    required SubtitleItem item,
    required Map<int, String> embeddedTracks,
  }) {
    switch (item.type) {
      case SubtitleItemType.externalSubtitle:
        if (item.metadata != null) {
          return '${t.player_option_subtitle} - ${t.player_option_subtitle_external} [${item.metadata}]';
        } else {
          return '${t.player_option_subtitle} - ${t.player_option_subtitle_external}';
        }
      case SubtitleItemType.embeddedSubtitle:
        if (item.index != null) {
          return '${t.player_option_subtitle} - ${embeddedTracks.values.toList()[item.index!]}';
        } else {
          return '${t.player_option_subtitle} - ${t.default_option}';
        }
      case SubtitleItemType.webSubtitle:
        if (item.metadata != null) {
          return '${t.player_option_subtitle} - ${item.metadata}';
        } else {
          return t.player_option_subtitle;
        }
      case SubtitleItemType.noneSubtitle:
        return '${t.player_option_subtitle} - ${t.player_option_subtitle_none}';
    }
  }

  /// This lists all the current available subtitles.
  List<JidoujishoBottomSheetOption> getSubtitleDialogOptions(
      Map<int, String> embeddedTracks) {
    List<JidoujishoBottomSheetOption> options = [];
    for (SubtitleItem item in _subtitleItems) {
      JidoujishoBottomSheetOption option = JidoujishoBottomSheetOption(
        label: getSubtitleLabel(item: item, embeddedTracks: embeddedTracks),
        icon: Icons.subtitles_outlined,
        active: _subtitleItem == item,
        action: () {
          _subtitleItem = item;
          if (!_subtitleItem.controller.initialized) {
            _subtitleItem.controller.initial();
          }
          _currentSubtitle.value = null;
          widget.source.clearCurrentSentence();
          refreshSubtitleWidget();
        },
      );

      options.add(option);
    }

    options.add(
      JidoujishoBottomSheetOption(
        label: getSubtitleLabel(
            item: _emptySubtitleItem, embeddedTracks: embeddedTracks),
        icon: Icons.subtitles_off_outlined,
        active: _subtitleItem == _emptySubtitleItem,
        action: () {
          _subtitleItem = _emptySubtitleItem;
          _currentSubtitle.value = null;
          widget.source.clearCurrentSentence();
          refreshSubtitleWidget();
        },
      ),
    );

    return options;
  }

  /// Picks a subtitle track that is likely a translation of the main one.
  SubtitleItem? guessTranslationSubtitle() {
    /// The user switched the translation line off: keep it off.
    if (!appModel.isPlayerTranslationEnabled) {
      return null;
    }
    if (_subtitleItems.length < 2) {
      return null;
    }
    List<String> wanted = [
      'pt',
      appModel.appLocale.languageCode,
      'en',
    ];
    const Map<String, List<String>> names = {
      'pt': ['portuguese', 'português', 'portugues', 'por'],
      'en': ['english', 'eng'],
    };

    bool matches(SubtitleItem item, String code) {
      String meta = (item.metadata ?? '').toLowerCase();
      if (meta.contains('[$code]') ||
          meta == code ||
          meta.startsWith('$code-') ||
          meta.startsWith('$code ') ||
          meta.contains('($code)')) {
        return true;
      }
      return (names[code] ?? []).any(meta.contains);
    }

    for (String code in wanted) {
      for (SubtitleItem item in _subtitleItems) {
        if (item == _subtitleItem) {
          continue;
        }
        if (matches(item, code)) {
          return item;
        }
      }
    }
    return null;
  }

  /// This lists the subtitles that can be shown as the second (translation)
  /// line under the main subtitle.
  List<JidoujishoBottomSheetOption> getSecondarySubtitleDialogOptions(
      Map<int, String> embeddedTracks) {
    List<JidoujishoBottomSheetOption> options = [
      JidoujishoBottomSheetOption(
        label: appModel.isPlayerTranslationBlurred
            ? 'Blurred until tapped (tap to show always)'
            : 'Always visible (tap to blur until tapped)',
        icon: appModel.isPlayerTranslationBlurred
            ? Icons.blur_on_rounded
            : Icons.blur_off_rounded,
        active: appModel.isPlayerTranslationBlurred,
        action: () async {
          appModel.togglePlayerTranslationBlurred();
          _secondaryRevealed.value = false;
          refreshSubtitleWidget();
        },
      ),
    ];
    for (SubtitleItem item in _subtitleItems) {
      options.add(
        JidoujishoBottomSheetOption(
          label: getSubtitleLabel(item: item, embeddedTracks: embeddedTracks),
          icon: Icons.translate_rounded,
          active: _secondarySubtitleItem == item,
          action: () {
            appModel.setPlayerTranslationEnabled(true);
            _secondarySubtitleItem = item;
            if (!item.controller.initialized) {
              item.controller.initial();
            }
            _secondarySubtitle.value = null;
            _secondaryRevealed.value = false;
            refreshSubtitleWidget();
          },
        ),
      );
    }

    options.add(
      JidoujishoBottomSheetOption(
        label: 'Translation subtitle - None (remembered for next videos)',
        icon: Icons.subtitles_off_outlined,
        active: _secondarySubtitleItem == null,
        action: () {
          appModel.setPlayerTranslationEnabled(false);
          _secondarySubtitleItem = null;
          _secondarySubtitle.value = null;
          refreshSubtitleWidget();
        },
      ),
    );

    return options;
  }

  /// This is the bottomrightmost button in the menu.
  Widget buildOptionsButton() {
    return Material(
      color: Colors.transparent,
      child: JidoujishoIconButton(
        size: 24,
        icon: Icons.more_vert_rounded,
        tooltip: t.show_options,
        onTap: () async {
          await showModalBottomSheet(
            context: context,
            isScrollControlled: true,
            useRootNavigator: true,
            builder: (context) => JidoujishoBottomSheet(
              options: getOptions(),
            ),
          );
        },
      ),
    );
  }

  /// List of options when changing playback modes.
  List<JidoujishoBottomSheetOption> getPlaybackModeOptions() {
    Map<PlaybackMode, String> playbackModeByLabel = {
      PlaybackMode.normalPlayback: t.playback_normal,
      PlaybackMode.condensedPlayback: t.playback_condensed,
      PlaybackMode.autoPausePlayback: t.playback_auto_pause,
    };

    Map<PlaybackMode, IconData> playbackModeByIcon = {
      PlaybackMode.normalPlayback: Icons.play_arrow_rounded,
      PlaybackMode.condensedPlayback: Icons.skip_next_rounded,
      PlaybackMode.autoPausePlayback: Icons.pause_rounded,
    };

    return [
      ...PlaybackMode.values.map(
        (mode) => JidoujishoBottomSheetOption(
          label: playbackModeByLabel[mode]!,
          icon: playbackModeByIcon[mode]!,
          active: appModel.playbackMode == mode,
          action: () {
            appModel.setPlaybackMode(mode);
            _autoPauseNotifier.value == null;
            refreshSubtitleWidget();
          },
        ),
      ),
    ];
  }

  /// This lists the options available when the bottom-right option is tapped.
  List<JidoujishoBottomSheetOption> getOptions() {
    List<JidoujishoBottomSheetOption> options = [
      JidoujishoBottomSheetOption(
        label: 'Study controls in the player bar (previous / next / loop / speed)',
        icon: Icons.school_rounded,
        active: appModel.isPlayerStudyBarShown,
        action: () async {
          appModel.togglePlayerStudyBarShown();
          _isMenuHidden.value = !_isMenuHidden.value;
          _isMenuHidden.value = !_isMenuHidden.value;
          setState(() {});
        },
      ),
      if (widget.source is PlayerYoutubeSource)
        JidoujishoBottomSheetOption(
          label: appModel.isYoutubeHdPlayer
              ? 'Player: HD (YouTube) — tap for classic (360p)'
              : 'Player: classic (360p) — tap for HD (YouTube)',
          icon: appModel.isYoutubeHdPlayer
              ? Icons.hd_rounded
              : Icons.sd_rounded,
          active: appModel.isYoutubeHdPlayer,
          action: () async {
            appModel.toggleYoutubeHdPlayer();
            await _playerController.stop();
            await appModel.openMedia(
              ref: ref,
              mediaSource: widget.source,
              pushReplacement: true,
              item: widget.item!.copyWith(
                position: _positionNotifier.value.inSeconds,
                duration: _durationNotifier.value.inSeconds,
              ),
            );
          },
        ),
      JidoujishoBottomSheetOption(
        label:
            'Altura do dicionário (paisagem): ${(appModel.playerDictionaryHeight * 100).round()}%',
        icon: Icons.height_rounded,
        action: () async {
          await showModalBottomSheet(
            context: context,
            useRootNavigator: true,
            builder: (_) => JidoujishoBottomSheet(
              scrollToExtent: false,
              options: [
                for (double h in const [0.35, 0.45, 0.55, 0.65])
                  JidoujishoBottomSheetOption(
                    label: '${(h * 100).round()}% da tela',
                    icon: Icons.vertical_align_top_rounded,
                    active: (appModel.playerDictionaryHeight - h).abs() < 0.01,
                    action: () => appModel.setPlayerDictionaryHeight(h),
                  ),
              ],
            ),
          );
        },
      ),
      JidoujishoBottomSheetOption(
        label:
            'Sincronia da legenda: ${_subtitleOptionsNotifier.value.subtitleDelay} ms',
        icon: Icons.av_timer_rounded,
        action: showSubtitleSyncSheet,
      ),
      JidoujishoBottomSheetOption(
        label: 'Mídia do cartão: ${appModel.cardMediaModeLabel}',
        icon: appModel.cardMediaMode == 'image'
            ? Icons.image_rounded
            : Icons.movie_rounded,
        action: () async {
          await showModalBottomSheet(
            context: context,
            useRootNavigator: true,
            builder: (_) => JidoujishoBottomSheet(
              scrollToExtent: false,
              options: [
                for (MapEntry<String, String> mode in const {
                  'image': 'Print da frase',
                  'video': 'Vídeo da frase',
                  'both': 'Print + vídeo da frase',
                }.entries)
                  JidoujishoBottomSheetOption(
                    label: mode.value,
                    icon: mode.key == 'image'
                        ? Icons.image_rounded
                        : mode.key == 'video'
                            ? Icons.movie_rounded
                            : Icons.perm_media_rounded,
                    active: appModel.cardMediaMode == mode.key,
                    action: () => appModel.setCardMediaMode(mode.key),
                  ),
              ],
            ),
          );
        },
      ),
      JidoujishoBottomSheetOption(
        label: 'Highlight new words / words being learned',
        icon: Icons.format_color_text_rounded,
        active: appModel.isWordHighlightingEnabled,
        action: () async {
          appModel.toggleWordHighlighting();
          _wordStylesText = null;
          refreshSubtitleWidget();
        },
      ),
      JidoujishoBottomSheetOption(
        label: t.player_option_change_mode,
        icon: Icons.play_circle_outline,
        action: () async {
          await showModalBottomSheet(
            context: context,
            isScrollControlled: true,
            useRootNavigator: true,
            builder: (context) => JidoujishoBottomSheet(
              options: getPlaybackModeOptions(),
            ),
          );
          refreshSubtitleWidget();
        },
      ),
      JidoujishoBottomSheetOption(
        label: t.player_option_listening_comprehension,
        icon: appModel.isPlayerListeningComprehensionMode
            ? Icons.hearing_rounded
            : Icons.hearing_disabled_rounded,
        active: appModel.isPlayerListeningComprehensionMode,
        action: () async {
          appModel.togglePlayerListeningComprehensionMode();
          refreshSubtitleWidget();
        },
      ),
      JidoujishoBottomSheetOption(
        label: t.player_change_player_orientation,
        icon: appModel.isPlayerOrientationPortrait
            ? Icons.stay_current_landscape_rounded
            : Icons.stay_current_portrait_rounded,
        action: () async {
          appModel.togglePlayerOrientationPortrait();

          await _playerController.stop();

          await appModel.openMedia(
            ref: ref,
            mediaSource: widget.source,
            pushReplacement: true,
            item: widget.item!.copyWith(
              position: _positionNotifier.value.inSeconds,
              duration: _durationNotifier.value.inSeconds,
            ),
          );
        },
      ),
      JidoujishoBottomSheetOption(
        label: t.stretch_to_fill_screen,
        icon: appModel.isStretchToFill
            ? Icons.fit_screen_rounded
            : Icons.fit_screen_outlined,
        active: appModel.isStretchToFill,
        action: () async {
          appModel.toggleStretchToFill();

          await _playerController.stop();

          await appModel.openMedia(
            ref: ref,
            mediaSource: widget.source,
            pushReplacement: true,
            item: widget.item!.copyWith(
              position: _positionNotifier.value.inSeconds,
              duration: _durationNotifier.value.inSeconds,
            ),
          );
        },
      ),
      JidoujishoBottomSheetOption(
        label: t.player_option_share_subtitle,
        icon: Icons.share_rounded,
        action: () async {
          await Share.share(getNearestSubtitle()?.data ?? '');
        },
      ),
      JidoujishoBottomSheetOption(
        label: t.player_option_export,
        icon: Icons.mobile_screen_share_rounded,
        action: () async {
          List<Subtitle> subtitles = [];
          Subtitle? singleSubtitle = getNearestSubtitle();
          if (singleSubtitle != null) {
            subtitles.add(singleSubtitle);
          }

          if (subtitles.isEmpty) {
            subtitles.add(
              Subtitle(
                index: 0,
                data: '',
                start: _positionNotifier.value -
                    Duration(
                        milliseconds: max(
                            _subtitleOptionsNotifier.value.audioAllowance,
                            2500)),
                end: _positionNotifier.value +
                    Duration(
                        milliseconds: max(
                            _subtitleOptionsNotifier.value.audioAllowance,
                            2500)),
              ),
            );
          }

          bool shouldResume = !_dialogSmartPaused;
          await dialogSmartPause();
          await openCardCreator(subtitles);
          if (shouldResume) {
            await dialogSmartResume();
          }
        },
      ),
    ];

    return options;
  }

  /// This renders the subtitle area with padding, reactive to whether or not
  /// the menu is shown.
  Widget buildSubtitleArea() {
    return ValueListenableBuilder<bool>(
      valueListenable: _isMenuHidden,
      child: buildSubtitle(),
      builder: (context, isMenuHidden, child) {
        return Align(
          alignment: Alignment.bottomCenter,
          child: Padding(
            padding: _isMenuHidden.value &&
                    !_subtitleOptionsNotifier.value.alwaysAboveBottomBar
                ? const EdgeInsets.only(bottom: 20)
                : const EdgeInsets.only(bottom: _menuHeight + 8),
            child: child,
          ),
        );
      },
    );
  }

  /// This renders the current subtitle.
  Widget buildSubtitle() {
    return MultiValueListenableBuilder(
      valueListenables: [
        _currentSubtitle,
        _listeningSubtitle,
        _playingNotifier,
        _transcriptOpenNotifier,
        _secondarySubtitle,
        _secondaryRevealed,
      ],
      builder: (context, values, _) {
        Subtitle? currentSubtitle = values.elementAt(0);
        Subtitle? listeningSubtitle = values.elementAt(1);
        bool isPlaying = values.elementAt(2);
        bool transcriptOpen = values.elementAt(3);
        Subtitle? secondarySubtitle = values.elementAt(4);
        bool secondaryRevealed = values.elementAt(5);

        if (transcriptOpen) {
          return const SizedBox.shrink();
        }

        if (appModel.isPlayerListeningComprehensionMode &&
            !(listeningSubtitle != null || !isPlaying)) {
          return const SizedBox.shrink();
        }

        String regex = _subtitleOptionsNotifier.value.regexFilter;

        Widget? primary;
        if (currentSubtitle != null) {
          String subtitleText = currentSubtitle.data;
          if (regex.isNotEmpty) {
            subtitleText = subtitleText.replaceAll(RegExp(regex), '');
          }
          primary = tapToSelectSubtitle(subtitleText);
        }

        Widget? secondary;
        if (secondarySubtitle != null &&
            secondarySubtitle.data.trim().isNotEmpty) {
          String secondaryText = secondarySubtitle.data;
          if (regex.isNotEmpty) {
            secondaryText = secondaryText.replaceAll(RegExp(regex), '');
          }
          secondary = buildSecondarySubtitle(
            secondaryText.trim(),
            revealed: secondaryRevealed || !appModel.isPlayerTranslationBlurred,
          );
        }

        if (primary == null && secondary == null) {
          return const SizedBox.shrink();
        }

        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (primary != null) primary,
            if (primary != null && secondary != null) const SizedBox(height: 4),
            if (secondary != null) secondary,
          ],
        );
      },
    );
  }

  /// The translation line: smaller, not tappable for the dictionary, and
  /// optionally blurred until tapped so it is only used when needed.
  Widget buildSecondarySubtitle(String text, {required bool revealed}) {
    double blurRadius =
        _subtitleOptionsNotifier.value.subtitleBackgroundBlurRadius;
    TextStyle style = subtitleTextStyle.copyWith(
      fontSize: _subtitleOptionsNotifier.value.fontSize * 0.75,
      color: Colors.white.withOpacity(0.85),
    );

    Widget label = Text(
      text,
      textAlign: TextAlign.center,
      style: style,
    );

    if (!revealed) {
      label = ImageFiltered(
        imageFilter: ImageFilter.blur(sigmaX: 6, sigmaY: 6),
        child: label,
      );
    }

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        _secondaryRevealed.value = !_secondaryRevealed.value;
      },
      child: ClipRRect(
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: blurRadius, sigmaY: blurRadius),
          child: Container(
            color: Colors.black.withOpacity(
              _subtitleOptionsNotifier.value.subtitleBackgroundOpacity,
            ),
            padding: EdgeInsets.symmetric(
              vertical: Spacing.of(context).spaces.extraSmall,
              horizontal: Spacing.of(context).spaces.small,
            ),
            child: label,
          ),
        ),
      ),
    );
  }

  /// This renders the subtitle with a [SelectableText] widget.
  Widget tapToSelectSubtitle(String subtitleText) {
    double blurRadius =
        _subtitleOptionsNotifier.value.subtitleBackgroundBlurRadius;
    return ClipRRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: blurRadius, sigmaY: blurRadius),
        child: Container(
          color: Colors.black.withOpacity(
            _subtitleOptionsNotifier.value.subtitleBackgroundOpacity,
          ),
          padding: EdgeInsets.only(
            top: Spacing.of(context).spaces.small * 0.6,
            bottom: Spacing.of(context).spaces.extraSmall,
            left: Spacing.of(context).spaces.small,
            right: Spacing.of(context).spaces.small * 0.4,
          ),
          child: Stack(
            alignment: Alignment.bottomCenter,
            children: <Widget>[
              JidoujishoSelectableText.rich(
                TextSpan(children: getSubtitleOutlineSpans(subtitleText)),
                textAlign: TextAlign.center,
                contextMenuBuilder: (_, __) {
                  return const SizedBox.shrink();
                },
                enableInteractiveSelection: false,
              ),
              JidoujishoSelectableText.rich(
                TextSpan(children: getSubtitleSpans(subtitleText)),
                textAlign: TextAlign.center,
                controller: _selectableTextController,
                focusNode: _dragToSelectFocusNode,
                selectionControls: EmptyTextSelectionControls(),
                contextMenuBuilder: (_, __) {
                  return const SizedBox.shrink();
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// This renders the subtitle and assigns each character an action
  /// according to its index.
  List<InlineSpan> getSubtitleSpans(String text) {
    List<InlineSpan> spans = [];
    List<TextStyle?> wordStyles = getWordStatusStyles(text);
    TextStyle baseStyle = subtitleTextStyle;

    text.runes.forEachIndexed((index, rune) {
      String character = String.fromCharCode(rune);
      TextStyle? wordStyle =
          index < wordStyles.length ? wordStyles[index] : null;
      spans.add(
        TextSpan(
          text: character,
          style: wordStyle == null ? baseStyle : baseStyle.merge(wordStyle),
          recognizer: TapGestureRecognizer()
            ..onTapDown = (details) async {
              onTapDown(
                character: character,
                text: text,
                index: index,
              );
            },
        ),
      );
    });

    return spans;
  }

  String? _wordStylesText;
  int _wordStylesVersion = -1;
  List<TextStyle?> _wordStylesCache = [];

  /// Style per character (by rune index) from the status of the word it
  /// belongs to: new words underlined in gold, words being learned with a
  /// soft gold background, known and ignored words left as they are.
  List<TextStyle?> getWordStatusStyles(String text) {
    if (!appModel.isWordHighlightingEnabled ||
        !appModel.targetLanguage.isSpaceDelimited) {
      return const [];
    }
    int version = appModel.wordStatus.version.value;
    if (_wordStylesText == text && _wordStylesVersion == version) {
      return _wordStylesCache;
    }

    List<int> runes = text.runes.toList();
    List<TextStyle?> styles = List<TextStyle?>.filled(runes.length, null);
    final RegExp letter = RegExp(r"[\p{L}\p{M}\-'’]", unicode: true);

    TextStyle newWord = TextStyle(
      decoration: TextDecoration.underline,
      decorationStyle: TextDecorationStyle.dotted,
      decorationColor: LinguifyColors.gold.withOpacity(0.85),
      decorationThickness: 1.5,
    );
    TextStyle learningWord = TextStyle(
      backgroundColor: LinguifyColors.gold.withOpacity(0.35),
    );

    int start = 0;
    while (start < runes.length) {
      if (!letter.hasMatch(String.fromCharCode(runes[start]))) {
        start++;
        continue;
      }
      int end = start;
      while (end < runes.length &&
          letter.hasMatch(String.fromCharCode(runes[end]))) {
        end++;
      }
      String word = String.fromCharCodes(runes.sublist(start, end))
          .replaceAll(RegExp(r"^[-'’]+|[-'’]+$"), '');
      if (word.length > 1) {
        String? form = appModel.dictionaryFormOfWord(word);
        if (form != null) {
          WordStatus? status = appModel.wordStatus.statusOf(form);
          TextStyle? style = status == null
              ? newWord
              : status == WordStatus.learning
                  ? learningWord
                  : null;
          for (int i = start; i < end; i++) {
            styles[i] = style;
          }
        }
      }
      start = end;
    }

    _wordStylesText = text;
    _wordStylesVersion = version;
    _wordStylesCache = styles;
    return styles;
  }

  void onTapDown({
    required String text,
    required String character,
    required int index,
  }) {
    bool wholeWordCondition =
        _selectableTextController.selection.start <= index &&
            _selectableTextController.selection.end > index;

    if (wholeWordCondition && currentResult != null) {
      dialogSmartResume(
        isSmartFocus: true,
        hideInstantly: false,
      );

      _selectableTextController.clearSelection();
      clearDictionaryResult();
      return;
    } else {
      _selectableTextController.clearSelection();

      String searchTerm = appModel.targetLanguage.getSearchTermFromIndex(
        text: text,
        index: index,
      );

      setSearchTerm(
        searchTerm: searchTerm,
        text: text,
        index: index,
      );
    }
  }

  /// Used for subtitle outline design.
  List<InlineSpan> getSubtitleOutlineSpans(String subtitleText) {
    List<InlineSpan> spans = [];

    subtitleText.runes.forEachIndexed((index, rune) {
      String character = String.fromCharCode(rune);
      spans.add(TextSpan(
        text: character,
        style: subtitleOutlineStyle,
      ));
    });

    return spans;
  }

  /// Subtitle paint style.
  Paint get subtitlePaintStyle => Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = _subtitleOptionsNotifier.value.subtitleOutlineWidth
    ..color = Colors.black.withOpacity(
        _subtitleOptionsNotifier.value.subtitleOutlineWidth == 0 ? 0 : 0.75);

  /// Subtitle outline text style.
  ///
  TextStyle get subtitleOutlineStyle =>
      _subtitleOptionsNotifier.value.fontName.trim().isEmpty
          ? TextStyle(
              fontSize: _subtitleOptionsNotifier.value.fontSize,
              foreground: subtitlePaintStyle,
            )
          : GoogleFonts.getFont(
              _subtitleOptionsNotifier.value.fontName,
              fontSize: _subtitleOptionsNotifier.value.fontSize,
              foreground: subtitlePaintStyle,
            );

  /// Subtitle text style.
  TextStyle get subtitleTextStyle =>
      _subtitleOptionsNotifier.value.fontName.trim().isEmpty
          ? TextStyle(
              fontSize: _subtitleOptionsNotifier.value.fontSize,
              color: Colors.white,
            )
          : GoogleFonts.getFont(
              _subtitleOptionsNotifier.value.fontName,
              fontSize: _subtitleOptionsNotifier.value.fontSize,
              color: Colors.white,
            );

  /// This is used to set the search term upon pressing on a character
  /// or selecting text.
  void setSearchTerm({
    required String text,
    required String searchTerm,
    required int index,
  }) {
    /// If we cut off at a lone surrogate, offset the index back by 1. The
    /// selection meant to select the index before.
    RegExp loneSurrogate = RegExp(
      '[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?:[^\uD800-\uDBFF]|^)[\uDC00-\uDFFF]',
    );
    if (index != 0 && text.substring(index).startsWith(loneSurrogate)) {
      index = index - 1;
    }

    int whitespaceOffset = searchTerm.length - searchTerm.trimLeft().length;
    int offsetIndex =
        appModel.targetLanguage.getStartingIndex(text: text, index: index) +
            whitespaceOffset;
    int length = appModel.targetLanguage.getGuessHighlightLength(
      searchTerm: searchTerm,
    );
    _selectableTextController.setSelection(offsetIndex, offsetIndex + length);
    if (searchTerm.isNotEmpty) {
      dialogSmartPause();
    }

    searchDictionaryResult(
      searchTerm: searchTerm,
      position: JidoujishoPopupPosition.topThreeFourths,
    ).then((result) {
      length = appModel.targetLanguage.getFinalHighlightLength(
        result: currentResult,
        searchTerm: searchTerm,
      );

      final range = TextRange(start: offsetIndex, end: offsetIndex + length);

      source.setCurrentSentence(
        selection: JidoujishoTextSelection(
          text: text,
          range: range,
        ),
      );

      Future.delayed(const Duration(milliseconds: 50), () {
        _selectableTextController.setSelection(
            offsetIndex, offsetIndex + length);
      });
    });
  }

  /// This is used to invoke opening the card creator given possibly
  /// multiple subtitles. See the transcript multiple subtitles long
  /// press action and the menu option for exporting.
  Future<void> openCardCreator(List<Subtitle> subtitles) async {
    StringBuffer buffer = StringBuffer();
    for (Subtitle subtitle in subtitles) {
      String subtitleText = subtitle.data;
      String regex = _subtitleOptionsNotifier.value.regexFilter;
      if (regex.isNotEmpty) {
        subtitleText = subtitleText.replaceAll(RegExp(regex), '');
      }
      buffer.writeln(subtitleText);
    }

    String sentence = buffer.toString().trim();

    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    await Future.delayed(const Duration(milliseconds: 5), () {});

    await appModel.openCreator(
      ref: ref,
      killOnPop: false,
      subtitles: subtitles,
      creatorFieldValues: CreatorFieldValues(
        textValues: {
          SentenceField.instance: sentence,
          TermField.instance: '',
          ClozeAfterField.instance: '',
          ClozeBeforeField.instance: '',
          ClozeInsideField.instance: '',
        },
      ),
    );

    await Future.delayed(const Duration(milliseconds: 5), () {});
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  /// This makes the subtitle widget force to reflect a change, for example
  /// in settings and reflect that in its appearance.
  void refreshSubtitleWidget() {
    Subtitle? holder = _currentSubtitle.value;
    _currentSubtitle.value = null;
    _currentSubtitle.value = holder;
    if (holder != null) {
      String sentence = _currentSubtitle.value?.data ?? '';
      String regex = _subtitleOptionsNotifier.value.regexFilter;
      if (regex.isNotEmpty) {
        sentence = sentence.replaceAll(RegExp(regex), '');
      }

      if (!_transcriptOpenNotifier.value) {
        source.setCurrentSentence(
          selection: JidoujishoTextSelection(
            text: sentence,
          ),
        );
      }
    } else {
      widget.source.clearCurrentSentence();
    }
  }

  /// Used to start the timeout that hides the menu. Called when the screen
  /// is tapped.
  void startHideTimer() {
    _menuHideTimer = Timer(const Duration(seconds: 3), toggleMenuVisibility);
  }

  /// Used to cancel the timeout that hides the menu. Called when the screen
  /// is tapped.
  void cancelHideTimer() {
    _menuHideTimer?.cancel();
    _isMenuHidden.value = false;
  }

  /// This hides or shows the menu.
  void toggleMenuVisibility() async {
    Wakelock.enable();
    _menuHideTimer?.cancel();
    _isMenuHidden.value = !_isMenuHidden.value;
    if (!_isMenuHidden.value) {
      _menuHideTimer = Timer(const Duration(seconds: 3), () {
        if (_playingNotifier.value) {
          _isMenuHidden.value = true;
        }
      });
    }
  }

  /// This plays or pauses the player.
  Future<void> playPause() async {
    _autoPauseNotifier.value = null;

    _dialogSmartPaused = false;

    final isFinished = _playerController.value.isEnded;

    if (_playerController.value.isPlaying) {
      _playPauseAnimationController.reverse();
      _menuHideTimer?.cancel();
      _isMenuHidden.value = false;

      await _playerController.pause();
      _session.setActive(false);
    } else {
      if (!_playerController.value.isInitialized) {
        _playerController.initialize().then((_) async {
          await _playerController.play();
          _session.setActive(true);
          _playPauseAnimationController.forward();

          _menuHideTimer?.cancel();
          _isMenuHidden.value = true;
        });
      } else {
        _playPauseAnimationController.forward();

        if (isFinished) {
          await _playerController.stop();
          await _playerController.play();
          _session.setActive(true);
          await Future.delayed(const Duration(seconds: 2), () async {
            _menuHideTimer?.cancel();
            _isMenuHidden.value = true;

            await _playerController.seekTo(Duration.zero);
            _autoPauseNotifier.value = null;
            _autoPauseMemory = null;
            _bufferingNotifier.value = true;
          });
        } else {
          _menuHideTimer?.cancel();
          _isMenuHidden.value = true;

          await _playerController.play();
          _session.setActive(true);
        }
      }
    }
  }

  /// This fetches the nearest relevant subtitle for highlighting and
  /// exporting and seeking purposes.
  Subtitle? getNearestSubtitle() {
    if (_currentSubtitle.value != null) {
      return _currentSubtitle.value!;
    } else {
      if (_subtitleItem.controller.subtitles.isEmpty) {
        return null;
      }

      Subtitle? lastSubtitle;
      for (Subtitle subtitle in _subtitleItem.controller.subtitles) {
        if (_positionNotifier.value < subtitle.start + subtitleDelay) {
          return lastSubtitle;
        }

        lastSubtitle = subtitle;
      }

      return null;
    }
  }

  /// This sets the subtitle to be repeated.
  void setShadowingSubtitle() {
    if (_shadowingSubtitle.value != null) {
      _shadowingSubtitle.value = null;
    } else {
      if (_subtitleItem.controller.subtitles.isEmpty) {
        _shadowingSubtitle.value = Subtitle(
          data: '',
          start: _positionNotifier.value,
          end: _positionNotifier.value,
          index: 0,
        );
      } else {
        _shadowingSubtitle.value = getNearestSubtitle();
      }
    }
  }

  /// This is called when opening dialogs such as the transcript and the
  /// creator, where it is appropriate to pause the player.
  Future<void> dialogSmartPause() async {
    if (_playerController.value.isPlaying) {
      _menuHideTimer?.cancel();
      _dialogSmartPaused = true;
      await _playerController.pause();
      _session.setActive(false);
    }
  }

  /// Resumes the dialog only if smart paused. This is called when dialogs
  /// are closed after being smart paused.
  Future<void> dialogSmartResume({
    bool isSmartFocus = false,
    bool hideInstantly = true,
  }) async {
    _autoPauseNotifier.value = null;
    if (_dialogSmartFocusFlag && !isSmartFocus) {
      return;
    }

    if (isSmartFocus) {
      _dialogSmartFocusFlag = false;
    }

    if (_dialogSmartPaused) {
      if (hideInstantly) {
        _menuHideTimer?.cancel();
        _isMenuHidden.value = true;
      } else {
        _menuHideTimer = Timer(const Duration(seconds: 3), () {
          if (_playingNotifier.value) {
            _isMenuHidden.value = true;
          }
        });
      }

      await _playerController.play();
      _session.setActive(true);
    }

    _dialogSmartPaused = false;
  }

  /// Shows the dialog for importing an external subtitle.
  Future<void> importExternalSubtitle() async {
    final themeData = Theme.of(context);

    Iterable<String>? filePaths = await FilesystemPicker.open(
      title: '',
      allowedExtensions: ['.ass', '.srt'],
      pickText: t.dialog_select,
      cancelText: t.dialog_cancel,
      context: context,
      rootDirectories: await appModel
          .getFilePickerDirectoriesForMediaType(PlayerMediaType.instance),
      fsType: FilesystemType.file,
      folderIconColor: LinguifyColors.goldDeep,
      themeData: themeData,
    );

    if (filePaths == null || filePaths.isEmpty) {
      return;
    }

    String filePath = filePaths.first;

    appModel.setLastPickedDirectory(
      type: PlayerMediaType.instance,
      directory: Directory(path.dirname(filePath)),
    );

    File file = File(filePath);

    String fileExtension = path.extension(filePath);

    SubtitleItem? item = await SubtitleUtils.subtitlesFromFile(
      file: file,
      type: SubtitleItemType.externalSubtitle,
      metadata: fileExtension,
    );

    await item.controller.initial();

    _subtitleItems.add(item);
    _subtitleItem = item;
    _currentSubtitle.value = null;
    widget.source.clearCurrentSentence();
    refreshSubtitleWidget();
  }
}
