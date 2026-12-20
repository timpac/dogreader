import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart' show ProcessingState;
import 'package:path_provider/path_provider.dart';

import 'dogreader_audio_handler.dart';

/// Metadata for a book or article surfaced on the Android home screen widget.
class HomeWidgetBookInfo {
  const HomeWidgetBookInfo({
    required this.id,
    required this.title,
    required this.author,
    required this.chapterTitles,
    this.coverBytes,
    this.defaultChapterIndex = 0,
    this.progressPercent = -1,
    this.progressLabel = '',
    this.hasAudio = false,
  });

  final String id;
  final String title;
  final String author;
  final List<String> chapterTitles;
  final Uint8List? coverBytes;
  final int defaultChapterIndex;
  final int progressPercent;
  final String progressLabel;
  final bool hasAudio;

  String chapterTitleAt(int index, {String fallback = ''}) {
    if (index >= 0 && index < chapterTitles.length) {
      final value = chapterTitles[index].trim();
      if (value.isNotEmpty) return value;
    }
    return fallback;
  }
}

/// Launch request delivered when the user taps the widget while Dog Reader
/// needs to open a screen or start playback from a cold/stopped state.
class HomeWidgetLaunchRequest {
  const HomeWidgetLaunchRequest({
    required this.action,
    required this.bookId,
    required this.chapterIndex,
  });

  final String action;
  final String bookId;
  final int chapterIndex;

  static HomeWidgetLaunchRequest? fromDynamic(Object? raw) {
    if (raw is! Map) return null;
    final action = raw['action'];
    if (action is! String || action.isEmpty) return null;
    final bookId = raw['bookId'] is String ? raw['bookId'] as String : '';
    final chapterRaw = raw['chapterIndex'];
    final chapterIndex = chapterRaw is num ? chapterRaw.toInt() : 0;
    return HomeWidgetLaunchRequest(
      action: action,
      bookId: bookId,
      chapterIndex: chapterIndex < 0 ? 0 : chapterIndex,
    );
  }
}

/// Serializable state pushed to Android's HomeWidgetBridge.
class HomeWidgetSnapshot {
  const HomeWidgetSnapshot({
    this.bookId = '',
    this.bookTitle = '',
    this.chapterTitle = '',
    this.author = '',
    this.chapterIndex = 0,
    this.coverPath = '',
    this.isPlaying = false,
    this.hasAudio = false,
    this.hasActiveSession = false,
    this.progressPercent = -1,
    this.progressLabel = '',
  });

  final String bookId;
  final String bookTitle;
  final String chapterTitle;
  final String author;
  final int chapterIndex;
  final String coverPath;
  final bool isPlaying;
  final bool hasAudio;
  final bool hasActiveSession;
  final int progressPercent;
  final String progressLabel;

  Map<String, Object?> toMap() => {
    'bookId': bookId,
    'bookTitle': bookTitle,
    'chapterTitle': chapterTitle,
    'author': author,
    'chapterIndex': chapterIndex,
    'coverPath': coverPath,
    'isPlaying': isPlaying,
    'hasAudio': hasAudio,
    'hasActiveSession': hasActiveSession,
    'progressPercent': progressPercent,
    'progressLabel': progressLabel,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HomeWidgetSnapshot &&
          bookId == other.bookId &&
          bookTitle == other.bookTitle &&
          chapterTitle == other.chapterTitle &&
          author == other.author &&
          chapterIndex == other.chapterIndex &&
          coverPath == other.coverPath &&
          isPlaying == other.isPlaying &&
          hasAudio == other.hasAudio &&
          hasActiveSession == other.hasActiveSession &&
          progressPercent == other.progressPercent &&
          progressLabel == other.progressLabel;

  @override
  int get hashCode => Object.hash(
    bookId,
    bookTitle,
    chapterTitle,
    author,
    chapterIndex,
    coverPath,
    isPlaying,
    hasAudio,
    hasActiveSession,
    progressPercent,
    progressLabel,
  );
}

({String bookId, int chapterIndex})? parseWidgetMediaId(String id) {
  final split = id.lastIndexOf(':');
  if (split <= 0 || split >= id.length - 1) return null;
  final bookId = id.substring(0, split);
  final chapterIndex = int.tryParse(id.substring(split + 1));
  if (chapterIndex == null || chapterIndex < 0) return null;
  return (bookId: bookId, chapterIndex: chapterIndex);
}

String formatWidgetDuration(Duration duration) {
  final totalSeconds = duration.inSeconds < 0 ? 0 : duration.inSeconds;
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  final ss = seconds.toString().padLeft(2, '0');
  if (hours > 0) {
    final mm = minutes.toString().padLeft(2, '0');
    return '$hours:$mm:$ss';
  }
  return '$minutes:$ss';
}

/// Synchronizes Dog Reader playback and library state with the Android home
/// screen widget without modifying playback ownership or media-session lifecycle.
class HomeWidgetController {
  HomeWidgetController({
    required this.handler,
    MethodChannel? channel,
    Future<Directory> Function()? supportDirectory,
    this.positionThrottle = const Duration(seconds: 10),
  }) : _channel = channel ?? const MethodChannel(channelName),
       _supportDirectory = supportDirectory ?? getApplicationSupportDirectory;

  static const channelName = 'dogreader/home_widget';

  final DogreaderAudioHandler handler;
  final MethodChannel _channel;
  final Future<Directory> Function() _supportDirectory;
  final Duration positionThrottle;

  final List<StreamSubscription<dynamic>> _subscriptions = [];
  final Map<String, HomeWidgetBookInfo> _booksById = {};
  HomeWidgetBookInfo? _mostRecentBook;
  void Function(HomeWidgetLaunchRequest)? _onLaunch;

  bool _started = false;
  bool _disposed = false;
  HomeWidgetSnapshot? _lastSent;
  Duration? _lastPositionBroadcast;
  DateTime? _lastPositionPushAt;
  String? _cachedCoverKey;
  String _cachedCoverPath = '';
  Future<void> _pushQueue = Future<void>.value();

  void start() {
    if (_started || _disposed) return;
    _started = true;
    _channel.setMethodCallHandler(_handleMethodCall);
    _subscriptions.add(
      handler.mediaItem.listen((_) => _schedulePush(force: true)),
    );
    _subscriptions.add(
      handler.playbackState.listen((_) => _schedulePush(force: true)),
    );
    _subscriptions.add(
      handler.player.positionStream.listen(_onPositionTick),
    );
    _schedulePush(force: true);
  }

  void updateLibrary(List<HomeWidgetBookInfo> books) {
    _booksById
      ..clear()
      ..addEntries(books.map((book) => MapEntry(book.id, book)));
    _mostRecentBook = books.isNotEmpty ? books.first : null;
    _schedulePush(force: true);
  }

  void setLaunchListener(void Function(HomeWidgetLaunchRequest)? listener) {
    _onLaunch = listener;
    if (listener != null) {
      unawaited(takePendingLaunch());
    }
  }

  Future<void> takePendingLaunch() async {
    if (_disposed || _onLaunch == null) return;
    try {
      final raw = await _channel.invokeMethod<Object?>('takePendingLaunch');
      final request = HomeWidgetLaunchRequest.fromDynamic(raw);
      if (request != null) {
        _onLaunch?.call(request);
      }
    } on MissingPluginException {
      /* Non-Android host or widget test without platform channel. */
    } catch (_) {
      /* Never interrupt app startup on a widget bridge error. */
    }
  }

  Future<dynamic> _handleMethodCall(MethodCall call) async {
    if (_disposed) return null;
    switch (call.method) {
      case 'widgetControl':
        final args = call.arguments;
        final action = args is Map ? args['action'] : null;
        if (action is String) {
          await handleControl(action);
        }
        return null;
      case 'widgetLaunch':
        final request = HomeWidgetLaunchRequest.fromDynamic(call.arguments);
        if (request != null) {
          _onLaunch?.call(request);
        }
        return null;
      default:
        return null;
    }
  }

  @visibleForTesting
  Future<void> handleControl(String action) async {
    if (_disposed) return;
    try {
      switch (action) {
        case 'play_pause':
          if (handler.playbackState.value.playing) {
            await handler.pause(origin: 'home widget');
          } else {
            await handler.play(origin: 'home widget');
          }
          break;
        case 'rewind':
          // Avoid seeking against a stopped/released decoder while paused so we
          // never overwrite the retained resume position with zero.
          if (handler.player.processingState != ProcessingState.idle) {
            await handler.rewind();
          }
          break;
        case 'fast_forward':
          if (handler.player.processingState != ProcessingState.idle) {
            await handler.fastForward();
          }
          break;
      }
    } catch (_) {
      /* Playback errors are already captured by handler diagnostics. */
    }
  }

  void _onPositionTick(Duration position) {
    if (_disposed) return;
    final state = handler.playbackState.value;
    if (!state.playing) return;
    final now = DateTime.now();
    final jumped =
        _lastPositionBroadcast != null &&
        (position - _lastPositionBroadcast!).abs() >= const Duration(seconds: 5);
    final elapsed =
        _lastPositionPushAt == null ||
        now.difference(_lastPositionPushAt!) >= positionThrottle;
    if (!jumped && !elapsed) return;
    _lastPositionBroadcast = position;
    _lastPositionPushAt = now;
    _schedulePush(force: false);
  }

  void _schedulePush({required bool force}) {
    if (_disposed || !_started) return;
    _pushQueue = _pushQueue
        .then((_) => _pushSnapshot(force: force))
        .catchError((Object _, StackTrace _) {});
  }

  Future<void> _pushSnapshot({required bool force}) async {
    if (_disposed) return;
    final snapshot = await _buildSnapshot();
    if (_disposed) return;
    if (!force && snapshot == _lastSent) return;
    if (snapshot == _lastSent) return;
    _lastSent = snapshot;
    try {
      await _channel.invokeMethod<void>('updateState', snapshot.toMap());
    } on MissingPluginException {
      /* Non-Android host or widget test. */
    } catch (_) {
      /* Widget refresh failures must never affect reading or playback. */
    }
  }

  Future<HomeWidgetSnapshot> _buildSnapshot() async {
    final item = handler.mediaItem.value;
    final state = handler.playbackState.value;
    final parsed = item != null ? parseWidgetMediaId(item.id) : null;
    final isPreview = parsed?.bookId == '__preview__';
    final hasActiveSession =
        !isPreview &&
        parsed != null &&
        state.processingState != AudioProcessingState.idle;

    if (hasActiveSession) {
      final book = _booksById[parsed.bookId];
      final chapterTitle =
          book?.chapterTitleAt(parsed.chapterIndex, fallback: item!.title) ??
          item!.title;
      final bookTitle = book?.title.trim().isNotEmpty == true
          ? book!.title.trim()
          : (item!.artist?.trim().isNotEmpty == true
                ? item.artist!.trim()
                : chapterTitle);
      final author = book?.author ?? item?.artist ?? '';
      final coverPath = await _ensureCoverFile(parsed.bookId, book?.coverBytes);

      final duration = item?.duration ?? handler.player.duration;
      final rawPosition =
          handler.player.processingState == ProcessingState.idle
          ? state.updatePosition
          : handler.player.position;
      var progressPercent = -1;
      var progressLabel = '';
      if (duration != null && duration.inMilliseconds > 0) {
        final clampedMs = rawPosition.inMilliseconds.clamp(
          0,
          duration.inMilliseconds,
        );
        progressPercent = ((clampedMs * 100) / duration.inMilliseconds)
            .round()
            .clamp(0, 100);
        progressLabel =
            '${formatWidgetDuration(Duration(milliseconds: clampedMs))} / ${formatWidgetDuration(duration)}';
      }

      return HomeWidgetSnapshot(
        bookId: parsed.bookId,
        bookTitle: bookTitle,
        chapterTitle: chapterTitle == bookTitle ? author : chapterTitle,
        author: author,
        chapterIndex: parsed.chapterIndex,
        coverPath: coverPath,
        isPlaying: state.playing,
        hasAudio: true,
        hasActiveSession: true,
        progressPercent: progressPercent,
        progressLabel: progressLabel,
      );
    }

    final recent = _mostRecentBook;
    if (recent != null) {
      final coverPath = await _ensureCoverFile(recent.id, recent.coverBytes);
      final chapterTitle = recent.chapterTitleAt(
        recent.defaultChapterIndex,
        fallback: recent.author,
      );
      return HomeWidgetSnapshot(
        bookId: recent.id,
        bookTitle: recent.title,
        chapterTitle: chapterTitle == recent.title ? recent.author : chapterTitle,
        author: recent.author,
        chapterIndex: recent.defaultChapterIndex,
        coverPath: coverPath,
        isPlaying: false,
        hasAudio: recent.hasAudio,
        hasActiveSession: false,
        progressPercent: recent.progressPercent,
        progressLabel: recent.progressLabel,
      );
    }

    return const HomeWidgetSnapshot();
  }

  Future<String> _ensureCoverFile(String bookId, Uint8List? bytes) async {
    if (bytes == null || bytes.isEmpty) {
      return '';
    }
    var checksum = bytes.length;
    final step = bytes.length > 64 ? bytes.length ~/ 64 : 1;
    for (var i = 0; i < bytes.length; i += step) {
      checksum = ((checksum * 31) ^ bytes[i]) & 0x7fffffff;
    }
    final key = '${bookId}_$checksum';
    if (_cachedCoverKey == key &&
        _cachedCoverPath.isNotEmpty &&
        await File(_cachedCoverPath).exists()) {
      return _cachedCoverPath;
    }
    try {
      final root = await _supportDirectory();
      final dir = Directory('${root.path}/home_widget');
      await dir.create(recursive: true);
      final safeName = key.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
      final target = File('${dir.path}/cover_$safeName.img');
      final temp = File('${target.path}.tmp');
      await temp.writeAsBytes(bytes, flush: true);
      await temp.rename(target.path);

      await for (final entity in dir.list()) {
        if (entity is File &&
            entity.path != target.path &&
            entity.uri.pathSegments.last.startsWith('cover_')) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
      _cachedCoverKey = key;
      _cachedCoverPath = target.path;
      return target.path;
    } catch (_) {
      return '';
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _onLaunch = null;
    if (_started) {
      _channel.setMethodCallHandler(null);
    }
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();
    await _pushQueue;
  }
}
