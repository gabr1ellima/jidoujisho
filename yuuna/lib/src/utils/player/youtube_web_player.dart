import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_vlc_player/flutter_vlc_player.dart';

/// Plays a YouTube video with YouTube's own embedded player (IFrame API) in
/// a web view, in HD and without the stream restrictions YouTube puts on
/// third-party players.
///
/// It extends [VlcPlayerController] so the existing player page (subtitles,
/// dictionary, transcript, card creator) works unchanged: playback commands
/// go to the YouTube player through JavaScript, and position, duration and
/// state come back the same way. [dataSource] stays a direct 360p stream
/// URL, used only to cut audio and images for Anki cards.
class YoutubeWebPlayerController extends VlcPlayerController {
  /// Create a controller for [videoId], starting at [startTime].
  YoutubeWebPlayerController({
    required String exportUrl,
    required this.videoId,
    required this.startTime,
  }) : super.network(
          exportUrl,
          autoInitialize: false,
          autoPlay: true,
        );

  /// YouTube video ID.
  final String videoId;

  /// Where to start, in seconds.
  final int startTime;

  /// Origin the embed is loaded from. YouTube refuses embeds without a
  /// valid referrer, so the page is given the Linguify site as its origin.
  static const String origin = 'https://linguify.la';

  InAppWebViewController? _web;
  final List<VoidCallback> _initListeners = [];
  bool _ready = false;
  bool _disposedWeb = false;
  double _speed = 1;

  /// Set when the video owner does not allow embedding (errors 101/150),
  /// so the page can fall back to the classic player.
  bool embedBlocked = false;

  /// Last error code reported by the YouTube player, if any.
  int? errorCode;

  @override
  void addOnInitListener(VoidCallback listener) {
    _initListeners.add(listener);
  }

  @override
  void removeOnInitListener(VoidCallback listener) {
    _initListeners.remove(listener);
  }

  /// The web player initialises itself when the page has loaded.
  @override
  Future<void> initialize() async {}

  /// Called by [YoutubeWebPlayerView] once the web view exists.
  void attach(InAppWebViewController controller) {
    _web = controller;
    controller.addJavaScriptHandler(
      handlerName: 'yt',
      callback: (args) {
        if (_disposedWeb || args.isEmpty) {
          return null;
        }
        String type = args[0].toString();
        Map data = args.length > 1 && args[1] is Map ? args[1] as Map : {};
        _onMessage(type, data);
        return null;
      },
    );
  }

  Duration _seconds(dynamic value) {
    double seconds = value is num ? value.toDouble() : 0;
    return Duration(milliseconds: (seconds * 1000).round());
  }

  void _onMessage(String type, Map data) {
    switch (type) {
      case 'ready':
        _ready = true;
        value = value.copyWith(
          isInitialized: true,
          duration: _seconds(data['duration']),
          size: const Size(1280, 720),
          playbackSpeed: _speed,
        );
        for (VoidCallback listener in List.of(_initListeners)) {
          listener();
        }
        break;
      case 'time':
        Duration duration = _seconds(data['d']);
        value = value.copyWith(
          position: _seconds(data['t']),
          duration: duration > Duration.zero ? duration : value.duration,
        );
        break;
      case 'state':
        int state = data['state'] is int ? data['state'] as int : -1;
        // -1 unstarted, 0 ended, 1 playing, 2 paused, 3 buffering, 5 cued
        value = value.copyWith(
          isPlaying: state == 1 || state == 3,
          isBuffering: state == 3,
          isEnded: state == 0,
          playingState: state == 1
              ? PlayingState.playing
              : state == 2
                  ? PlayingState.paused
                  : state == 3
                      ? PlayingState.buffering
                      : state == 0
                          ? PlayingState.ended
                          : value.playingState,
        );
        break;
      case 'error':
        errorCode = data['code'] is int ? data['code'] as int : null;
        embedBlocked = errorCode == 101 || errorCode == 150 || errorCode == 153;
        value = value.copyWith(
          playingState: PlayingState.error,
          errorDescription: 'YouTube error $errorCode',
        );
        break;
    }
  }

  Future<void> _js(String source) async {
    if (_disposedWeb || _web == null) {
      return;
    }
    try {
      await _web!.evaluateJavascript(source: source);
    } catch (e) {
      debugPrint('YouTube web player: $e');
    }
  }

  @override
  Future<void> play() async {
    await _js('if (window.player) { player.playVideo(); }');
    value = value.copyWith(isPlaying: true, isEnded: false);
  }

  @override
  Future<void> pause() async {
    await _js('if (window.player) { player.pauseVideo(); }');
    value = value.copyWith(isPlaying: false);
  }

  @override
  Future<void> stop() async {
    await _js('if (window.player) { player.pauseVideo(); player.seekTo(0, true); }');
    value = value.copyWith(isPlaying: false, position: Duration.zero);
  }

  @override
  Future<void> seekTo(Duration position) async {
    Duration target = position < Duration.zero ? Duration.zero : position;
    if (value.duration > Duration.zero && target > value.duration) {
      target = value.duration;
    }
    double seconds = target.inMilliseconds / 1000;
    await _js('if (window.player) { player.seekTo($seconds, true); }');
    value = value.copyWith(position: target, isEnded: false);
  }

  @override
  Future<void> setTime(int time) async {
    await seekTo(Duration(milliseconds: time));
  }

  @override
  Future<Duration> getPosition() async => value.position;

  @override
  Future<int> getTime() async => value.position.inMilliseconds;

  @override
  Future<Duration> getDuration() async => value.duration;

  @override
  Future<bool?> isPlaying() async => value.isPlaying;

  @override
  Future<bool?> isSeekable() async => _ready;

  @override
  Future<void> setPlaybackSpeed(double speed) async {
    _speed = speed;
    await _js('if (window.player) { player.setPlaybackRate($speed); }');
    value = value.copyWith(playbackSpeed: speed);
  }

  @override
  Future<double?> getPlaybackSpeed() async => _speed;

  @override
  Future<void> setVolume(int volume) async {
    await _js('if (window.player) { player.setVolume($volume); }');
  }

  @override
  Future<void> setLooping(bool looping) async {}

  @override
  Future<int?> getSpuTracksCount() async => 0;

  @override
  Future<Map<int, String>> getSpuTracks() async => {};

  @override
  Future<void> setSpuTrack(int spuTrackNumber) async {}

  @override
  Future<int?> getSpuTrack() async => null;

  @override
  Future<int?> getAudioTracksCount() async => 0;

  @override
  Future<Map<int, String>> getAudioTracks() async => {};

  @override
  Future<int?> getAudioTrack() async => null;

  @override
  Future<void> setAudioTrack(int audioTrackNumber) async {}

  @override
  Future<void> dispose() async {
    _disposedWeb = true;
    _initListeners.clear();
    _web = null;
    try {
      // The VLC part was never created; its platform dispose is skipped by
      // the error this throws after the notifier itself is disposed.
      await super.dispose();
    } catch (_) {}
  }

  /// HTML page hosting the YouTube IFrame player.
  String get html {
    String id = jsonEncode(videoId);
    return '''
<!DOCTYPE html>
<html>
<head>
<meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no">
<style>
  html, body { margin: 0; padding: 0; background: #000; height: 100%; overflow: hidden; }
  #player { position: absolute; top: 0; left: 0; width: 100%; height: 100%; }
</style>
</head>
<body>
<div id="player"></div>
<script>
  function send(type, data) {
    if (window.flutter_inappwebview) {
      window.flutter_inappwebview.callHandler('yt', type, data || {});
    }
  }
  var tag = document.createElement('script');
  tag.src = 'https://www.youtube.com/iframe_api';
  document.head.appendChild(tag);
  window.onYouTubeIframeAPIReady = function () {
    window.player = new YT.Player('player', {
      width: '100%',
      height: '100%',
      videoId: $id,
      host: 'https://www.youtube.com',
      playerVars: {
        autoplay: 1,
        controls: 0,
        disablekb: 1,
        fs: 0,
        iv_load_policy: 3,
        modestbranding: 1,
        playsinline: 1,
        rel: 0,
        cc_load_policy: 0,
        start: $startTime,
        origin: '$origin'
      },
      events: {
        onReady: function (e) {
          try { player.unloadModule('captions'); player.unloadModule('cc'); } catch (err) {}
          send('ready', { duration: player.getDuration() });
          player.playVideo();
        },
        onStateChange: function (e) {
          if (e.data === 1) {
            try { player.unloadModule('captions'); player.unloadModule('cc'); } catch (err) {}
          }
          send('state', { state: e.data });
        },
        onError: function (e) { send('error', { code: e.data }); }
      }
    });
    setInterval(function () {
      if (window.player && player.getCurrentTime) {
        send('time', { t: player.getCurrentTime(), d: player.getDuration() });
      }
    }, 200);
  };
</script>
</body>
</html>
''';
  }
}

/// Shows the YouTube player of a [YoutubeWebPlayerController].
class YoutubeWebPlayerView extends StatelessWidget {
  /// Create the view.
  const YoutubeWebPlayerView({required this.controller, super.key});

  /// The controller to attach.
  final YoutubeWebPlayerController controller;

  @override
  Widget build(BuildContext context) {
    return InAppWebView(
      initialData: InAppWebViewInitialData(
        data: controller.html,
        baseUrl: WebUri(YoutubeWebPlayerController.origin),
        historyUrl: WebUri(YoutubeWebPlayerController.origin),
      ),
      initialSettings: InAppWebViewSettings(
        mediaPlaybackRequiresUserGesture: false,
        allowsInlineMediaPlayback: true,
        javaScriptEnabled: true,
        transparentBackground: true,
        supportZoom: false,
        disableContextMenu: true,
        useHybridComposition: true,
        verticalScrollBarEnabled: false,
        horizontalScrollBarEnabled: false,
      ),
      onWebViewCreated: controller.attach,
    );
  }
}
