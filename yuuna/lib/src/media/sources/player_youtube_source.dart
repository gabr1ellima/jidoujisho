import 'dart:ui';

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_vlc_player/flutter_vlc_player.dart';
import 'package:http/http.dart' as http;
import 'package:infinite_scroll_pagination/infinite_scroll_pagination.dart';
import 'package:material_floating_search_bar/material_floating_search_bar.dart';
import 'package:subtitle/subtitle.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';
import 'package:yuuna/language.dart';
import 'package:yuuna/media.dart';
import 'package:yuuna/models.dart';
import 'package:yuuna/pages.dart';
import 'package:yuuna/utils.dart';

/// Used to not block the UI isolate.
Future<ClosedCaptionManifest> computeCaptionsManifest(String videoId) async {
  YoutubeExplode yt = YoutubeExplode();
  ClosedCaptionManifest manifest = await yt.videos.closedCaptions.getManifest(
    videoId,
    formats: [ClosedCaptionFormat.vtt],
  );

  return manifest;
}

/// Used to not block the UI isolate.
Future<CommentsList?> computeCommentsList(CommentsList? commentsList) async {
  return commentsList?.nextPage();
}

/// Used to not block the UI isolate.
Future<Channel> computeChannel(String channelId) async {
  YoutubeExplode yt = YoutubeExplode();
  return yt.channels.get(channelId);
}

/// A global [Provider] for getting the paging controller for comments for a
/// video.
final commentsProvider =
    FutureProvider.family<PagingController<int, Comment>?, String>((ref, url) {
  return PlayerYoutubeSource.instance.getCommentsForVideo(url);
});

/// A global [Provider] for getting the paging controller for replies for a
/// comment.
final repliesProvider =
    FutureProvider.family<PagingController<int, Comment>?, Comment>(
        (ref, comment) {
  return PlayerYoutubeSource.instance.getRepliesForComment(comment);
});

/// A global [Provider] for getting the paging controller for replies for a
/// comment.
final channelProvider = FutureProvider.family<Channel, String>((ref, id) {
  return PlayerYoutubeSource.instance.getChannelFromId(id);
});

/// A media source that allows the user to stream a selected video from YouTube.
class PlayerYoutubeSource extends PlayerMediaSource {
  /// Define this media source.
  PlayerYoutubeSource._privateConstructor()
      : super(
          uniqueKey: 'player_youtube',
          sourceName: 'YouTube',
          description: 'Search and watch videos from YouTube.',
          icon: Icons.smart_display_rounded,
          implementsSearch: true,
          implementsHistory: true,
        );

  /// Get the singleton instance of this media type.
  static PlayerYoutubeSource get instance => _instance;

  static final PlayerYoutubeSource _instance =
      PlayerYoutubeSource._privateConstructor();

  /// HTTP client for search queries.
  final YoutubeHttpClient _client = YoutubeHttpClient();

  late final SearchClient _searchClient;
  late final VideoClient _videoClient;
  late final PlaylistClient _playlistClient;
  late final ChannelClient _channelClient;
  late final CommentsClient _commentsClient;

  final Map<String, Video> _videoCache = <String, Video>{};
  final Map<String, StreamManifest> _streamManifestCache =
      <String, StreamManifest>{};

  /// Videos whose owners do not allow the embedded YouTube player; these
  /// open in the classic player.
  final Set<String> _embedBlocked = {};

  /// Remember that a video cannot use the embedded YouTube player.
  void markEmbedBlocked(String videoId) {
    _embedBlocked.add(videoId);
  }

  /// User agent that each video's stream URLs were checked with.
  final Map<String, String> _userAgentCache = {};
  final Map<String, Map<int, VideoSearchList>> _searchListCache =
      <String, Map<int, VideoSearchList>>{};
  final Map<String, ClosedCaptionManifest> _closedCaptionManifestCache =
      <String, ClosedCaptionManifest>{};
  final Map<String, PagingController<int, MediaItem>> _pagingControllerCache =
      <String, PagingController<int, MediaItem>>{};
  final Map<String, Playlist> _playlistCache = <String, Playlist>{};
  final Map<String, PagingController<int, Comment>> _commentsPagingCache =
      <String, PagingController<int, Comment>>{};
  final Map<Comment, PagingController<int, Comment>> _repliesPagingCache =
      <Comment, PagingController<int, Comment>>{};
  final Map<String, Channel> _channelCache = {};
  final Map<String, SubtitleController> _subtitleControllerCache = {};

  @override
  Future<void> prepareResources() async {
    _searchClient = SearchClient(_client);
    _videoClient = VideoClient(_client);
    _playlistClient = PlaylistClient(_client);
    _channelClient = ChannelClient(_client);
    _commentsClient = CommentsClient(_client);
  }

  @override
  BaseMediaSearchBar? buildBar() {
    return const YoutubeMediaSearchBar();
  }

  @override
  BaseSourcePage buildLaunchPage({
    MediaItem? item,
  }) {
    return PlayerSourcePage(
      item: item,
      source: this,
      useHistory: true,
    );
  }

  @override
  List<Widget> getActions({
    required BuildContext context,
    required WidgetRef ref,
    required AppModel appModel,
  }) {
    return [
      buildSettingsButton(
        appModel: appModel,
        context: context,
        ref: ref,
      ),
      buildTrendingButton(
        context: context,
        ref: ref,
        appModel: appModel,
      ),
      buildCaptionFilterButton(
        context: context,
        ref: ref,
        appModel: appModel,
      ),
    ];
  }

  /// Allows user to launch trending playlists page.
  Widget buildTrendingButton({
    required BuildContext context,
    required WidgetRef ref,
    required AppModel appModel,
  }) {
    return FloatingSearchBarAction(
      child: JidoujishoIconButton(
        size: Theme.of(context).textTheme.titleLarge?.fontSize,
        tooltip: t.trending,
        icon: Icons.whatshot_rounded,
        onTap: () => showTrendingVideos(
          context: context,
          appModel: appModel,
        ),
      ),
    );
  }

  /// Allows user to toggle whether or not to filter for videos with
  /// closed captions.
  Widget buildCaptionFilterButton({
    required BuildContext context,
    required WidgetRef ref,
    required AppModel appModel,
  }) {
    ValueNotifier<bool> notifier = ValueNotifier<bool>(isCaptionFilterOn);

    return FloatingSearchBarAction(
      showIfOpened: true,
      showIfClosed: false,
      child: ValueListenableBuilder<bool>(
        valueListenable: notifier,
        builder: (context, value, child) {
          return JidoujishoIconButton(
            size: Theme.of(context).textTheme.titleLarge?.fontSize,
            tooltip: t.caption_filter,
            enabledColor: value ? LinguifyColors.goldDeep : null,
            icon: Icons.closed_caption_rounded,
            onTap: () {
              toggleCaptionFilter();
              notifier.value = !value;
            },
          );
        },
      ),
    );
  }

  @override
  Future<List<MediaItem>?> searchMediaItems({
    required BuildContext context,
    required String searchTerm,
    required int pageKey,
  }) async {
    late VideoSearchList? searchList;

    searchTerm = searchTerm.trim();

    String storeKey = searchTerm;
    if (isCaptionFilterOn) {
      storeKey = '$searchTerm [filter:cc]';
    }

    _searchListCache[storeKey] ??= {};
    Map<int, VideoSearchList> store = _searchListCache[storeKey]!;

    if (pageKey == 1) {
      if (store[1] == null) {
        searchList = await _searchClient.search(searchTerm,
            filter: isCaptionFilterOn
                ? FeatureFilters.subTitles
                : TypeFilters.video);
      } else {
        searchList = store[1];
      }
    } else {
      VideoSearchList lastList = store[pageKey - 1]!;
      searchList = await lastList.nextPage();
    }

    if (searchList == null) {
      return null;
    } else {
      store[pageKey] = searchList;
    }

    List<MediaItem> items = [];
    List<Video> videos = [];

    for (Video video in searchList) {
      if (video.duration == null ||
          video.duration == Duration.zero ||
          video.isLive) {
        continue;
      }

      videos.add(video);
      _videoCache[video.url] = video;
      items.add(getMediaItem(video));
    }

    return items;
  }

  @override
  Future<List<String>> generateSearchSuggestions(String searchTerm) async {
    return _searchClient.getQuerySuggestions(searchTerm);
  }

  /// Gets a Video instance from a Uri with caching.
  String getChannelIdFromVideo(String videoUrl) {
    Video video = _videoCache[videoUrl]!;
    return video.channelId.value;
  }

  /// Gets a Video instance from a Uri with caching.
  Future<Video> getVideoFromUrl(String url) async {
    Video? video = _videoCache[url];
    if (video == null) {
      video = await _videoClient.get(url);
      _videoCache[url] = video;
    }

    return video;
  }

  /// Creatres a media item from a URL.
  Future<MediaItem> getMediaItemFromUrl(String url) async {
    Video video = await getVideoFromUrl(url);
    return getMediaItem(video);
  }

  /// Creates a media item from a YouTube [Video] entity.
  MediaItem getMediaItem(Video video) {
    return MediaItem(
      title: video.title,
      mediaIdentifier: video.url,
      mediaSourceIdentifier: uniqueKey,
      mediaTypeIdentifier: mediaType.uniqueKey,
      position: 0,
      duration: video.duration?.inSeconds ?? 0,
      canDelete: true,
      canEdit: false,
      imageUrl: video.thumbnails.maxResUrl,
      extraUrl: video.thumbnails.mediumResUrl,
      author: video.author,
      authorIdentifier: video.channelId.value,
    );
  }

  @override
  Future<void> prepareMediaResources({
    required AppModel appModel,
    required WidgetRef ref,
    required MediaItem item,
  }) async {
    String videoId = VideoId(item.mediaIdentifier).value;
    /// An empty list means the last attempt found nothing (or failed), so
    /// captions are fetched again rather than staying empty forever.
    bool subtitlesCached = (getSubtitleItems(videoId)?.isNotEmpty ?? false) &&
        (getSubtitleMetadata(videoId)?.isNotEmpty ?? false);
    bool streamCached = _streamManifestCache[videoId] != null;

    if (!subtitlesCached || !streamCached) {
      String targetCode = appModel.targetLanguage.languageCode;
      String deviceCode = PlatformDispatcher.instance.locale.languageCode;
      String translationCode = deviceCode != targetCode
          ? deviceCode
          : appModel.appLocale.languageCode;
      ComputeManifestParams params = ComputeManifestParams(
        videoId: videoId,
        subtitlesCached: subtitlesCached,
        closedCaptionsManifest: _closedCaptionManifestCache[videoId],
        targetLanguageCode: targetCode,
        translationLanguageCode: translationCode,
      );
      VideoManifest videoManifest = await compute(computeManifests, params);
      if (videoManifest.streamError != null && !appModel.isYoutubeHdPlayer) {
        throw Exception(videoManifest.streamError);
      }
      _streamManifestCache[videoId] = videoManifest.streamManifest;
      if (videoManifest.userAgent != null) {
        _userAgentCache[videoId] = videoManifest.userAgent!;
      }
      _closedCaptionManifestCache[videoId] ??=
          videoManifest.closedCaptionManifest;

      if (!subtitlesCached) {
        setSubtitleMetadata(
          videoId: videoId,
          metadata: videoManifest.subtitlesByLanguageCache.keys.toList(),
        );
        setSubtitleItems(
          videoId: videoId,
          subtitles: videoManifest.subtitlesByLanguageCache.values.toList(),
        );
      }
    }
  }

  @override
  Future<VlcPlayerController> preparePlayerController({
    required AppModel appModel,
    required WidgetRef ref,
    required MediaItem item,
  }) async {
    int startTime = item.position;
    if (item.duration - item.position < 60) {
      startTime = 0;
    }

    String videoId = VideoId(item.mediaIdentifier).value;
    if (appModel.isYoutubeHdPlayer && !_embedBlocked.contains(videoId)) {
      /// HD: YouTube's own player. The combined 360p stream (which YouTube
      /// still serves) is kept as the source for card audio and images.
      StreamManifest manifest = getStreamManifest(item);
      String exportUrl = preferAvc(manifest.muxed).firstOrNull?.url.toString() ??
          preferAvc(manifest.videoOnly).firstOrNull?.url.toString() ??
          '';
      return YoutubeWebPlayerController(
        exportUrl: exportUrl,
        videoId: videoId,
        startTime: startTime,
      );
    }

    String dataSource = await getDataSource(item);
    String audioUrl = await getAudioUrl(item, dataSource);

    List<String> videoParams = [
      VlcVideoOptions.dropLateFrames(false),
      VlcVideoOptions.skipFrames(false),
    ];
    String? userAgent =
        _userAgentCache[VideoId(item.mediaIdentifier).value];
    List<String> advancedParams = [
      '--start-time=$startTime',
      VlcAdvancedOptions.networkCaching(20000),
      if (userAgent != null) '--http-user-agent=$userAgent',
    ];
    List<String> soutParams = [
      '--start-time=$startTime',
      VlcStreamOutputOptions.soutMuxCaching(20000),
    ];
    List<String> audioParams = [
      '--input-slave=$audioUrl',
      '--sub-track=99999',
      if (appModel.playerUseOpenSLES) '--aout=opensles',
    ];

    return VlcPlayerController.network(
      dataSource,
      hwAcc: appModel.playerHardwareAcceleration ? HwAcc.auto : HwAcc.disabled,
      allowBackgroundPlayback: appModel.playerBackgroundPlay,
      options: VlcPlayerOptions(
        advanced: VlcAdvancedOptions(advancedParams),
        audio: VlcAudioOptions(audioParams),
        sout: VlcStreamOutputOptions(soutParams),
        video: VlcVideoOptions(videoParams),
      ),
    );
  }

  /// Gets the [StreamManifest] if in cache and fetches it
  /// and stores it if otherwise.
  StreamManifest getStreamManifest(MediaItem item) {
    String videoId = VideoId(item.mediaIdentifier).value;
    return _streamManifestCache[videoId]!;
  }

  /// Gets the [ClosedCaptionManifest] if in cache and fetches it
  /// and stores it if otherwise.
  Future<ClosedCaptionManifest> getClosedCaptionsManifest(
      MediaItem item) async {
    String videoId = VideoId(item.mediaIdentifier).value;

    ClosedCaptionManifest? manifest = _closedCaptionManifestCache[videoId];

    if (manifest == null) {
      manifest = await compute(computeCaptionsManifest, videoId);
      _closedCaptionManifestCache[videoId] = manifest!;
    }

    return manifest;
  }

  @override
  Future<List<SubtitleItem>> prepareSubtitles({
    required AppModel appModel,
    required WidgetRef ref,
    required MediaItem item,
  }) async {
    String videoId = VideoId(item.mediaIdentifier).value;
    List<String> subtitlesList = [...getSubtitleItems(videoId)!];
    List<String> metadataList = [...getSubtitleMetadata(videoId)!];

    String? targetLanguageItem;
    String? appLanguageItem;
    String? targetLanguageMeta;
    String? appLanguageMeta;
    int targetLanguageIndex = -1;
    int appLanguageIndex = -1;

    targetLanguageIndex = metadataList.indexWhere(
        (e) => e.contains('[${appModel.targetLanguage.languageCode}]'));
    appLanguageIndex = metadataList
        .indexWhere((e) => e.contains('[${appModel.appLocale.languageCode}]'));

    if (targetLanguageIndex != -1) {
      targetLanguageMeta = metadataList.removeAt(targetLanguageIndex);
      targetLanguageItem = subtitlesList.removeAt(targetLanguageIndex);
    }

    targetLanguageIndex = metadataList.indexWhere(
        (e) => e.contains('[${appModel.targetLanguage.languageCode}]'));
    appLanguageIndex = metadataList
        .indexWhere((e) => e.contains('[${appModel.appLocale.languageCode}]'));

    if (appLanguageIndex != -1 && targetLanguageIndex != appLanguageIndex) {
      appLanguageMeta = metadataList.removeAt(appLanguageIndex);
      appLanguageItem = subtitlesList.removeAt(appLanguageIndex);
    }

    subtitlesList = [
      if (targetLanguageItem != null) targetLanguageItem,
      if (appLanguageItem != null) appLanguageItem,
      ...subtitlesList,
    ];

    metadataList = [
      if (targetLanguageMeta != null) targetLanguageMeta,
      if (appLanguageMeta != null) appLanguageMeta,
      ...metadataList,
    ];

    return subtitlesList.mapIndexed((index, subtitles) {
      String metadata = metadataList[index];

      _subtitleControllerCache.putIfAbsent(
        subtitles,
        () => SubtitleController(
          provider: SubtitleProvider.fromString(
            data: subtitles,
            type: SubtitleType.vtt,
          ),
        ),
      );
      SubtitleController controller = _subtitleControllerCache[subtitles]!;

      return SubtitleItem(
        controller: controller,
        metadata: metadata,
        type: SubtitleItemType.webSubtitle,
      );
    }).toList();
  }

  /// Get cached item.
  List<String>? getSubtitleItems(String videoId) {
    return getPreference<List<String>?>(
      key: 'subs_cache/$videoId',
      defaultValue: null,
    );
  }

  /// Set cached item.
  void setSubtitleItems(
      {required String videoId, required List<String> subtitles}) async {
    await setPreference<List<String>?>(
      key: 'subs_cache/$videoId',
      value: subtitles,
    );
  }

  /// Get cached item.
  List<String>? getSubtitleMetadata(String videoId) {
    return getPreference<List<String>?>(
      key: 'subs_meta_cache/$videoId',
      defaultValue: null,
    );
  }

  /// Set cached item.
  void setSubtitleMetadata(
      {required String videoId, required List<String> metadata}) async {
    await setPreference<List<String>?>(
      key: 'subs_meta_cache/$videoId',
      value: metadata,
    );
  }

  /// Gets the network URL for a certain video quality.
  String getVideoUrlForQuality({
    required StreamManifest manifest,
    required VideoQuality quality,
  }) {
    List<VideoStreamInfo> muxed = preferAvc(manifest.muxed)
        .where((e) => e.videoQuality == quality)
        .toList();
    if (muxed.isNotEmpty) {
      return muxed.withHighestBitrate().url.toString();
    }

    return preferAvc(manifest.videoOnly)
        .where((e) => e.videoQuality == quality)
        .withHighestBitrate()
        .url
        .toString();
  }

  /// Used to get the data source to use as the video URL. This also sets the
  /// caching for both manifests.
  Future<String> getDataSource(MediaItem item) async {
    StreamManifest manifest = getStreamManifest(item);

    List<VideoQuality> qualities = getVideoQualities(manifest);
    VideoQuality currentQuality = preferredQuality;
    while (!qualities.contains(currentQuality)) {
      if (currentQuality.index == 0) {
        currentQuality = qualities.first;
        break;
      }
      VideoQuality fallbackQuality =
          VideoQuality.values[currentQuality.index - 1];
      qualities.remove(currentQuality);
      currentQuality = fallbackQuality;
    }

    return getVideoUrlForQuality(
      manifest: manifest,
      quality: currentQuality,
    );
  }

  /// Used to get the audio source for a video.
  Future<String> getAudioUrl(MediaItem item, String dataSource) async {
    StreamManifest manifest = getStreamManifest(item);

    if (manifest.muxed.map((e) => e.url.toString()).contains(dataSource)) {
      return dataSource;
    } else {
      AudioStreamInfo streamAudioInfo =
          manifest.audioOnly.sortByBitrate().first;
      return streamAudioInfo.url.toString();
    }
  }

  /// Used to get the audio source for a video.
  Future<String> getAudioExportUrl(MediaItem item, String dataSource) async {
    StreamManifest manifest = getStreamManifest(item);
    if (manifest.audio.isEmpty) {
      return dataSource;
    }
    return manifest.audio.first.url.toString();
  }

  /// Gets the video qualities available for a [StreamManifest].
  List<VideoQuality> getVideoQualities(
    StreamManifest manifest,
  ) {
    List<VideoQuality> muxed =
        preferAvc(manifest.muxed).map((e) => e.videoQuality).toList();
    List<VideoQuality> videoOnly =
        preferAvc(manifest.videoOnly).map((e) => e.videoQuality).toList();

    List<VideoQuality> qualities = [
      ...muxed,
      ...videoOnly,
    ];

    qualities = qualities.toSet().toList();
    qualities.sort((a, b) => a.index.compareTo(b.index));
    return qualities;
  }

  /// Add your target language country under this Trending 20 playlist support.
  String? getTrendingPlaylistId(Language language) {
    // Language Customizable
    switch (language.languageCountryCode) {
      case 'ja-JP': // Japanese (Japan)
        return 'PLuXL6NS58Dyx-wTr5o7NiC7CZRbMA91DC';
      case 'en-US': // English (United States)
        return 'PLrEnWoR732-DtKgaDdnPkezM_nDidBU9H';
      default:
        return null;
    }
  }

  /// Get the preferred quality.
  VideoQuality get preferredQuality {
    int index = getPreference<int>(
        key: 'preferred_quality', defaultValue: VideoQuality.medium480.index);
    return VideoQuality.values[index];
  }

  /// Set the preferred quality.
  void setPreferredQuality(VideoQuality quality) async {
    setPreference<int>(key: 'preferred_quality', value: quality.index);
  }

  /// Gets a video's cached caption languages.
  List<String>? getCaptionsLanguages({
    required MediaItem item,
    required bool autoGenerated,
  }) {
    return getPreference<List<String>?>(
      key: 'captions/$autoGenerated/${item.mediaIdentifier}',
      defaultValue: null,
    );
  }

  /// Persists a video's caption languages.
  void setCaptionsLanguages({
    required MediaItem item,
    required List<String> captionsLanguages,
    required bool autoGenerated,
  }) {
    setPreference<List<String>?>(
      key: 'captions/$autoGenerated/${item.mediaIdentifier}',
      value: captionsLanguages,
    );
  }

  /// Get the caption filter on the history page.
  bool get isCaptionFilterOn {
    return getPreference<bool>(key: 'caption_filter', defaultValue: false);
  }

  /// Toggle the caption filter on the history page.
  void toggleCaptionFilter() async {
    setPreference<bool>(key: 'caption_filter', value: !isCaptionFilterOn);
  }

  @override
  String getDisplaySubtitleFromMediaItem(MediaItem item) {
    return item.author ?? '';
  }

  /// Caches fetched playlists.
  Future<Playlist> getPlaylistFromId(String playlistId) async {
    Playlist? playlist = _playlistCache[playlistId];
    if (playlist == null) {
      playlist = await _playlistClient.get(playlistId);
      _playlistCache[playlistId] ??= playlist;
    }

    return playlist;
  }

  /// Launch a trending videos page.
  Future<void> showTrendingVideos({
    required AppModel appModel,
    required BuildContext context,
  }) async {
    final navigator = Navigator.of(context);
    String playlistId = getTrendingPlaylistId(appModel.targetLanguage)!;
    Playlist trendingPlaylist = await getPlaylistFromId(playlistId);

    PagingController<int, MediaItem>? pagingController =
        _pagingControllerCache[playlistId];
    if (pagingController == null) {
      pagingController = PagingController(firstPageKey: 1);

      pagingController.addPageRequestListener((pageKey) async {
        List<MediaItem> items = [];
        List<Video> videos = [];

        try {
          videos = await _playlistClient
              .getVideos(playlistId)
              .where((e) => e.duration != null)
              .toList();
          for (Video video in videos) {
            items.add(getMediaItem(video));
          }
        } finally {
          pagingController?.appendLastPage(items);
        }
      });

      _pagingControllerCache[playlistId] = pagingController;
    }

    // Prevent recursion.
    navigator.popUntil((route) => route.isFirst);
    await navigator.push(
      MaterialPageRoute<void>(
        builder: (context) => YoutubeVideoResultsPage(
          showAppBar: true,
          title: trendingPlaylist.title,
          pagingController: pagingController!,
        ),
      ),
    );
  }

  /// Used to cache media identifiers that have had their channel IDs cached
  /// manually if the author identifier is null.
  final Map<String, String> _channelIdFetchedFromVideoCache = {};

  /// Launch a channel and view its videos in a page.
  Future<void> showChannelPage({
    required AppModel appModel,
    required BuildContext context,
    required MediaItem item,
  }) async {
    final navigator = Navigator.of(context);
    late String channelId;
    if (item.authorIdentifier == null) {
      String? fetchedId = _channelIdFetchedFromVideoCache[item.mediaIdentifier];
      if (fetchedId != null) {
        channelId = fetchedId;
      } else {
        Navigator.of(context)
            .push(MaterialPageRoute(builder: (context) => const LoadingPage()));

        Channel channel = await _channelClient.getByVideo(item.mediaIdentifier);
        _channelIdFetchedFromVideoCache[item.mediaIdentifier] =
            channel.id.value;
        channelId = channel.id.value;
      }
    } else {
      channelId = item.authorIdentifier!;
    }

    PagingController<int, MediaItem>? pagingController =
        _pagingControllerCache[channelId];
    if (pagingController == null) {
      pagingController = PagingController(firstPageKey: 1);
      pagingController.addPageRequestListener((pageKey) async {
        List<MediaItem> items = [];
        List<Video> videos = [];

        try {
          videos = await _channelClient
              .getUploads(channelId)
              .skip(pagingController?.itemList?.length ?? 0)
              .take(20)
              .where((e) => e.duration != null)
              .toList();
          for (Video video in videos) {
            items.add(getMediaItem(video));
          }
        } finally {
          if (items.isEmpty) {
            pagingController?.appendLastPage(items);
          } else {
            pagingController?.appendPage(items, pageKey + 1);
          }
        }
      });
      _pagingControllerCache[channelId] = pagingController;
    }

    // Prevent recursion.
    navigator.popUntil((route) => route.isFirst);
    await navigator.push(
      MaterialPageRoute<void>(
        builder: (context) => YoutubeVideoResultsPage(
          showAppBar: true,
          title: item.author ?? '',
          pagingController: pagingController!,
        ),
      ),
    );
  }

  /// This is a list of captions that are currently being fetched. This is used
  /// to slow down and control the slowdown of calling
  /// [getAvailableCaptionLanguages].
  final List<String> _fetchingCaptions = [];

  /// Get the available languages for a video's closed captions with caching.
  Future<void> getAvailableCaptionLanguages({
    required MediaItem item,
    required bool Function() checkMounted,
    required bool autoGenerated,
  }) async {
    while (!checkMounted() || _fetchingCaptions.isNotEmpty) {
      await Future.delayed(const Duration(milliseconds: 200), () {});
    }

    String url = item.mediaIdentifier;

    try {
      _fetchingCaptions.add(url);
      ClosedCaptionManifest manifest = await getClosedCaptionsManifest(item);
      List<String> autoLanguageCodes = [];
      List<String> ccLanguageCodes = [];

      for (ClosedCaptionTrackInfo trackInfo in manifest.tracks) {
        String languageCode = trackInfo.language.code;

        if (trackInfo.isAutoGenerated) {
          autoLanguageCodes.add(languageCode);
        } else {
          ccLanguageCodes.add(languageCode);
        }
      }

      setCaptionsLanguages(
        item: item,
        captionsLanguages: autoLanguageCodes,
        autoGenerated: true,
      );
      setCaptionsLanguages(
        item: item,
        captionsLanguages: ccLanguageCodes,
        autoGenerated: false,
      );
    } finally {
      _fetchingCaptions.remove(url);
    }
  }

  /// Gets channel from ID.
  Future<Channel> getChannelFromId(String id) async {
    Channel? channel = _channelCache[id];
    if (channel != null) {
      return channel;
    }

    channel = await computeChannel(id);
    _channelCache[id] = channel;
    return channel;
  }

  /// Returns the paging controller for a video's comments.
  Future<PagingController<int, Comment>?> getCommentsForVideo(
      String videoUrl) async {
    Video video = await getVideoFromUrl(videoUrl);
    PagingController<int, Comment>? pagingController =
        _commentsPagingCache[video.id.value];
    if (pagingController != null) {
      return pagingController;
    }

    CommentsList? commentsList = await _commentsClient.getComments(video);
    pagingController = PagingController(firstPageKey: 1);

    pagingController.addPageRequestListener((pageKey) async {
      List<Comment> comments = [];

      try {
        comments.addAll(commentsList!.toList());
        commentsList = await compute(computeCommentsList, commentsList);
      } finally {
        if (comments.isEmpty) {
          pagingController?.appendLastPage(comments);
        } else {
          pagingController?.appendPage(comments, pageKey + 1);
        }
      }
    });
    _commentsPagingCache[video.id.value] = pagingController;

    return pagingController;
  }

  /// Returns the paging controller for a comment's replies.
  Future<PagingController<int, Comment>?> getRepliesForComment(
      Comment comment) async {
    PagingController<int, Comment>? pagingController =
        _repliesPagingCache[comment];
    if (pagingController != null) {
      return pagingController;
    }

    CommentsList? commentsList = await _commentsClient.getReplies(comment);
    pagingController = PagingController(firstPageKey: 1);

    pagingController.addPageRequestListener((pageKey) async {
      List<Comment> comments = [];

      try {
        comments.addAll(commentsList!.toList());
        commentsList = await commentsList?.nextPage();
      } finally {
        if (comments.isEmpty) {
          pagingController?.appendLastPage(comments);
        } else {
          pagingController?.appendPage(comments, pageKey + 1);
        }
      }
    });
    _repliesPagingCache[comment] = pagingController;

    return pagingController;
  }
}

/// Used to perform grabbing both manifests in a single isolate.
class VideoManifest {
  /// Initialise this object.
  const VideoManifest({
    required this.streamManifest,
    required this.closedCaptionManifest,
    required this.subtitlesByLanguageCache,
    this.userAgent,
    this.streamError,
  });

  /// User agent the stream URLs were checked with, passed on to the player.
  final String? userAgent;

  /// Set when no stream could be used.
  final String? streamError;

  /// Contains streaming URL information.
  final StreamManifest streamManifest;

  /// Contains subtitles information.
  final ClosedCaptionManifest closedCaptionManifest;

  /// For each language.
  final Map<String, String> subtitlesByLanguageCache;
}

/// Used for [computeManifests].
RegExp vttRegex = RegExp(
  r'(\d+)?\n(\d{1,}:)?(\d{1,2}:)?(\d{1,2}).(\d+)\s?-->\s?(\d{1,}:)?(\d{1,2}:)?(\d{1,2}).(\d+)(.*(?:\r?(?!\r?).*)*)\n(.*(?:\r?\n(?!\r?\n).*)*)',
  caseSensitive: false,
  multiLine: true,
);

/// For allowing manifest to be used.
class ComputeManifestParams {
  /// Initialise this object.
  const ComputeManifestParams({
    required this.videoId,
    required this.subtitlesCached,
    this.closedCaptionsManifest,
    this.targetLanguageCode,
    this.translationLanguageCode,
  });

  /// Manifest if it is already fetched.
  final ClosedCaptionManifest? closedCaptionsManifest;

  /// Video ID.
  final String videoId;

  /// Whether or not cached.
  final bool subtitlesCached;

  /// Language being learned (e.g. 'ru'). Its captions are also machine
  /// translated by YouTube into [translationLanguageCode] when the video has
  /// no captions in that language, for the second subtitle line.
  final String? targetLanguageCode;

  /// Language of the translation line (e.g. 'pt').
  final String? translationLanguageCode;
}

/// Downloads one caption track and converts it to WebVTT. Uses YouTube's
/// plain timed-text format (one <text start dur> per line), which is clean
/// for both manual and auto-generated captions. [translateTo] asks YouTube
/// to machine translate the track. Returns null if nothing could be read.
Future<String?> fetchCaptionTrackAsVtt(
  ClosedCaptionTrackInfo trackInfo, {
  required String videoId,
  String? translateTo,
}) async {
  Map<String, String> query = Map.of(trackInfo.url.queryParameters)
    ..remove('fmt');
  if (translateTo != null) {
    query['tlang'] = translateTo;
  }
  Uri url = trackInfo.url.replace(queryParameters: query);

  List<Caption> captions = [];
  try {
    http.Response response = await http.get(url);
    if (response.statusCode == 200) {
      captions = CaptionParser.parseXml(response.body);
    }
  } catch (e) {
    debugPrint('Caption download failed: $e');
  }

  /// Fall back to the standalone fetcher (Android InnerTube client).
  if (captions.isEmpty && translateTo == null) {
    try {
      String xml = await YouTubeTranscriptFetcher().fetchCaptions(
        videoId,
        languageCode: trackInfo.language.code,
        autoGenerated: trackInfo.isAutoGenerated,
      );
      captions = CaptionParser.parseXml(xml);
    } catch (e) {
      debugPrint('Caption fallback failed: $e');
    }
  }

  if (captions.isEmpty) {
    return null;
  }

  final sb = StringBuffer('WEBVTT\n');
  for (final caption in captions) {
    sb.write(caption.vtt);
  }
  return sb.toString().trim();
}

/// Used to be able to get both manifests at the same time.
Future<VideoManifest> computeManifests(ComputeManifestParams params) async {
  YoutubeExplode yt = YoutubeExplode();

  /// Captions are optional: if they fail, the video must still open.
  Future<ClosedCaptionManifest> captionsFuture() async {
    if (params.closedCaptionsManifest != null) {
      return params.closedCaptionsManifest!;
    }
    try {
      return await yt.videos.closedCaptions.getManifest(
        params.videoId,
        formats: [ClosedCaptionFormat.vtt],
      );
    } catch (e) {
      debugPrint('Could not get captions manifest: $e');
      return ClosedCaptionManifest(const []);
    }
  }

  final results = await Future.wait([
    getPlayableStreamManifest(yt, params.videoId),
    captionsFuture(),
  ]);
  PlayableStreamManifest playable =
      results.elementAt(0) as PlayableStreamManifest;
  StreamManifest streamManifest = playable.manifest;
  ClosedCaptionManifest closedCaptionManifest =
      results.elementAt(1) as ClosedCaptionManifest;

  /// One track per language: manual captions first, auto-generated ones
  /// (very common on Russian videos) when there is no manual track.
  Map<String, ClosedCaptionTrackInfo> tracksByLanguage = {};
  List<ClosedCaptionTrackInfo> ccTracks =
      closedCaptionManifest.tracks.where((e) => !e.isAutoGenerated).toList();
  List<ClosedCaptionTrackInfo> autoTracks =
      closedCaptionManifest.tracks.where((e) => e.isAutoGenerated).toList();

  for (ClosedCaptionTrackInfo track in [...ccTracks, ...autoTracks]) {
    String code = track.language.code;
    String shortCode = code.length >= 2 ? code.substring(0, 2) : code;
    tracksByLanguage.putIfAbsent(shortCode, () => track);
  }

  List<MapEntry<String, String>?> entries = [];

  if (!params.subtitlesCached) {
    List<Future<MapEntry<String, String>?>> downloads = [];

    tracksByLanguage.forEach((shortCode, trackInfo) {
      downloads.add(() async {
        String? vtt = await fetchCaptionTrackAsVtt(
          trackInfo,
          videoId: params.videoId,
        );
        if (vtt == null) {
          return null;
        }
        String kind = trackInfo.isAutoGenerated ? 'Auto' : 'CC';
        return MapEntry('YouTube - $kind - [$shortCode]', vtt);
      }());
    });

    /// Machine translation of the target-language track for the second line.
    String? target = params.targetLanguageCode;
    String? translation = params.translationLanguageCode;
    final ClosedCaptionTrackInfo? targetTrack =
        target == null ? null : tracksByLanguage[target];
    if (targetTrack != null &&
        translation != null &&
        translation != target &&
        !tracksByLanguage.containsKey(translation)) {
      downloads.add(() async {
        String? vtt = await fetchCaptionTrackAsVtt(
          targetTrack,
          videoId: params.videoId,
          translateTo: translation,
        );
        if (vtt == null) {
          return null;
        }
        return MapEntry('YouTube - Translated - [$translation]', vtt);
      }());
    }

    entries.addAll(await Future.wait(downloads));
  }

  Map<String, String> subtitlesByLanguageCache = {};
  for (MapEntry<String, String> entry in entries.whereNotNull()) {
    subtitlesByLanguageCache.putIfAbsent(entry.key, () => entry.value);
  }

  return VideoManifest(
    streamManifest: streamManifest,
    closedCaptionManifest: closedCaptionManifest,
    subtitlesByLanguageCache: subtitlesByLanguageCache,
    userAgent: playable.userAgent,
    streamError: playable.error,
  );
}

/// A stream manifest together with the user agent its URLs work with.
class PlayableStreamManifest {
  /// Initialise this object.
  const PlayableStreamManifest(this.manifest, this.userAgent, {this.error});

  /// Why no stream could be used (the HD player can still play the video).
  final String? error;

  /// The streams.
  final StreamManifest manifest;

  /// User agent to send when playing the streams.
  final String userAgent;
}

/// Desktop browser user agent, used for clients that do not declare one.
const String _browserUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/96.0.4664.18 Safari/537.36';

/// H.264 streams play everywhere; use other codecs only if there is no H.264.
List<T> preferAvc<T extends VideoStreamInfo>(Iterable<T> streams) {
  List<T> avc = streams.where((e) => e.videoCodec.contains('avc1')).toList();
  return avc.isNotEmpty ? avc : streams.toList();
}

/// YouTube keeps changing which of its own app clients give streams that can
/// be played without extra tokens, and often refuses the separate
/// video/audio streams (higher qualities) while still serving the combined
/// 360p one. Try several clients and check real URLs before playing:
///   1. a client whose separate video and audio streams answer: all qualities
///   2. otherwise a client whose combined stream answers: 360p only
/// Handing the player a refused URL is what shows as a black screen.
Future<PlayableStreamManifest> getPlayableStreamManifest(
    YoutubeExplode yt, String videoId) async {
  List<YoutubeApiClient> clients = [
    YoutubeApiClient.visionOs,
    YoutubeApiClient.androidSdkless,
    YoutubeApiClient.androidVr,
    YoutubeApiClient.ios,
    YoutubeApiClient.mweb,
  ];

  PlayableStreamManifest? muxedOnly;
  List<String> errors = [];

  for (YoutubeApiClient client in clients) {
    String clientName =
        '${client.payload['context']?['client']?['clientName'] ?? '?'}';
    try {
      StreamManifest manifest =
          await yt.videos.streamsClient.getManifest(videoId, ytClients: [
        client,
      ]);

      String userAgent =
          (client.payload['context']?['client']?['userAgent'] as String?) ??
              _browserUserAgent;

      List<MuxedStreamInfo> muxed = preferAvc(manifest.muxed);
      List<VideoOnlyStreamInfo> videoOnly = preferAvc(manifest.videoOnly);
      List<AudioOnlyStreamInfo> audioOnly = manifest.audioOnly.toList();

      if (muxed.isEmpty && videoOnly.isEmpty) {
        errors.add('$clientName: no video streams');
        continue;
      }
      List<bool> checks = await Future.wait([
        muxed.isEmpty
            ? Future.value(false)
            : isStreamUrlReachable(muxed.first.url, userAgent: userAgent),
        videoOnly.isEmpty || audioOnly.isEmpty
            ? Future.value(false)
            : isStreamUrlReachable(videoOnly.first.url, userAgent: userAgent),
        audioOnly.isEmpty
            ? Future.value(false)
            : isStreamUrlReachable(audioOnly.first.url, userAgent: userAgent),
      ]);
      bool muxedOk = checks[0];
      bool adaptiveOk = checks[1] && checks[2];

      if (adaptiveOk) {
        debugPrint('YouTube: all qualities from client $clientName');
        return PlayableStreamManifest(manifest, userAgent);
      }
      if (muxedOk) {
        /// Keep only the combined streams, so no refused quality is offered.
        muxedOnly ??=
            PlayableStreamManifest(StreamManifest(manifest.muxed), userAgent);
        errors.add('$clientName: only combined (360p) stream answers');
      } else {
        errors.add('$clientName: stream URLs refused');
      }
    } catch (e) {
      errors.add('$clientName: $e');
    }
  }

  if (muxedOnly != null) {
    debugPrint('YouTube: 360p only. ${errors.join(' | ')}');
    return muxedOnly;
  }

  return PlayableStreamManifest(
    StreamManifest(const []),
    _browserUserAgent,
    error: 'YouTube refused every stream.\n\n${errors.join('\n')}',
  );
}

/// Asks for the first bytes of a stream to see if YouTube serves it.
Future<bool> isStreamUrlReachable(Uri url, {required String userAgent}) async {
  try {
    http.Response response = await http.get(url, headers: {
      'User-Agent': userAgent,
      'Range': 'bytes=0-1023',
    }).timeout(const Duration(seconds: 10));
    return response.statusCode == 200 || response.statusCode == 206;
  } catch (e) {
    return false;
  }
}
