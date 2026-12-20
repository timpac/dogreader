import 'dart:io';

import 'package:audiobook_app/dogreader_audio_handler.dart';
import 'package:audiobook_app/home_widget.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_player.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late FakePlayer player;
  late DogreaderAudioHandler handler;
  late MethodChannel channel;
  late List<Map<String, Object?>> updates;
  Object? pendingLaunchResponse;
  late HomeWidgetController controller;

  Future<void> flush() async {
    await Future<void>.delayed(const Duration(milliseconds: 30));
  }

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('dogreader_widget_test');
    player = FakePlayer();
    handler = DogreaderAudioHandler(
      player: player,
      documentsDirectory: () async => tempDir,
    );
    updates = [];
    pendingLaunchResponse = null;
    channel = const MethodChannel('dogreader/home_widget_test');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'updateState') {
            updates.add(Map<String, Object?>.from(call.arguments as Map));
            return null;
          }
          if (call.method == 'takePendingLaunch') {
            final value = pendingLaunchResponse;
            pendingLaunchResponse = null;
            return value;
          }
          return null;
        });
    controller = HomeWidgetController(
      handler: handler,
      channel: channel,
      supportDirectory: () async => tempDir,
      positionThrottle: const Duration(milliseconds: 20),
    );
  });

  tearDown(() async {
    await controller.dispose();
    await handler.dispose();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('parses media IDs and formats durations cleanly', () {
    expect(parseWidgetMediaId('book_1:3'), (bookId: 'book_1', chapterIndex: 3));
    expect(parseWidgetMediaId('book:with:colons:12'), (
      bookId: 'book:with:colons',
      chapterIndex: 12,
    ));
    expect(parseWidgetMediaId('invalid'), isNull);
    expect(parseWidgetMediaId(':1'), isNull);
    expect(parseWidgetMediaId('book:-1'), isNull);

    expect(formatWidgetDuration(Duration.zero), '0:00');
    expect(formatWidgetDuration(const Duration(seconds: 65)), '1:05');
    expect(
      formatWidgetDuration(const Duration(hours: 1, minutes: 4, seconds: 9)),
      '1:04:09',
    );
    expect(formatWidgetDuration(const Duration(seconds: -5)), '0:00');
  });

  test('syncs library fallback, active playback, cover cache, and stop', () async {
    final coverA = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 1, 2, 3, 4]);
    final coverB = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 5, 6, 7, 8]);
    controller.start();
    controller.updateLibrary([
      HomeWidgetBookInfo(
        id: 'book-a',
        title: 'Dune',
        author: 'Frank Herbert',
        chapterTitles: const ['Chapter 1: Arrakis', 'Chapter 2: Caladan'],
        coverBytes: coverA,
        defaultChapterIndex: 1,
        progressPercent: 42,
        progressLabel: '42%',
      ),
      HomeWidgetBookInfo(
        id: 'book-b',
        title: 'Foundation',
        author: 'Isaac Asimov',
        chapterTitles: const ['The Psychohistorians'],
        coverBytes: coverB,
      ),
    ]);
    await flush();

    expect(updates, isNotEmpty);
    final idle = updates.last;
    expect(idle['bookId'], 'book-a');
    expect(idle['bookTitle'], 'Dune');
    expect(idle['chapterTitle'], 'Chapter 2: Caladan');
    expect(idle['hasActiveSession'], isFalse);
    expect(idle['isPlaying'], isFalse);
    expect(idle['progressPercent'], 42);
    expect(idle['progressLabel'], '42%');
    final coverAPath = idle['coverPath'] as String;
    expect(coverAPath, isNotEmpty);
    expect(await File(coverAPath).exists(), isTrue);

    player.duration = const Duration(seconds: 200);
    await handler.loadChapter(
      path: '${tempDir.path}/book-b_0.mp3',
      title: 'Chapter 1',
      author: 'Isaac Asimov',
      bookId: 'book-b',
      chapterIndex: 0,
      chapterCount: 1,
      startPosition: const Duration(seconds: 50),
    );
    await handler.play();
    await flush();

    final playing = updates.last;
    expect(playing['bookId'], 'book-b');
    expect(playing['bookTitle'], 'Foundation');
    expect(playing['chapterTitle'], 'The Psychohistorians');
    expect(playing['hasActiveSession'], isTrue);
    expect(playing['isPlaying'], isTrue);
    expect(playing['progressPercent'], 25);
    expect(playing['progressLabel'], '0:50 / 3:20');

    // Old cached cover should be cleaned up when switching active books.
    final coverBPath = playing['coverPath'] as String;
    expect(coverBPath, isNot(coverAPath));
    expect(await File(coverBPath).exists(), isTrue);
    expect(await File(coverAPath).exists(), isFalse);

    await handler.pause();
    await flush();
    expect(updates.last['hasActiveSession'], isTrue);
    expect(updates.last['isPlaying'], isFalse);

    await handler.stop();
    await flush();
    expect(updates.last['hasActiveSession'], isFalse);
    expect(updates.last['isPlaying'], isFalse);
    expect(updates.last['bookId'], 'book-a');
  });

  test('ignores voice previews on the home screen widget', () async {
    controller.start();
    controller.updateLibrary([
      const HomeWidgetBookInfo(
        id: 'book-1',
        title: 'Hyperion',
        author: 'Dan Simmons',
        chapterTitles: ['Prologue'],
      ),
    ]);
    await flush();

    await handler.loadChapter(
      path: '${tempDir.path}/preview.mp3',
      title: 'Pronunciation preview',
      author: 'Voice preview',
      bookId: '__preview__',
      chapterIndex: 0,
      chapterCount: 1,
    );
    await flush();

    expect(updates.last['bookId'], 'book-1');
    expect(updates.last['bookTitle'], 'Hyperion');
    expect(updates.last['hasActiveSession'], isFalse);
  });

  test('handles widget play_pause, rewind, and fast_forward safely', () async {
    controller.start();
    player.duration = const Duration(seconds: 120);
    await handler.loadChapter(
      path: '${tempDir.path}/book_0.mp3',
      title: 'Chapter 1',
      author: 'Author',
      bookId: 'book-1',
      chapterIndex: 0,
      chapterCount: 1,
      startPosition: const Duration(seconds: 40),
    );
    await flush();

    // Play from paused loaded session.
    await controller.handleControl('play_pause');
    await flush();
    expect(player.playing, isTrue);

    // Rewind 15s and Fast Forward 30s while playing.
    await controller.handleControl('rewind');
    expect(player.position, const Duration(seconds: 25));
    await controller.handleControl('fast_forward');
    expect(player.position, const Duration(seconds: 55));

    // Pause releases ExoPlayer (processingState == idle); skipping while idle
    // must not overwrite the retained resume position with zero.
    await controller.handleControl('play_pause');
    await flush();
    expect(player.playing, isFalse);

    await controller.handleControl('rewind');
    await controller.handleControl('fast_forward');
    await controller.handleControl('play_pause');
    await flush();
    expect(player.playing, isTrue);
    expect(player.position, const Duration(seconds: 55));
  });

  test('delivers pending and live widget launch requests', () async {
    final received = <HomeWidgetLaunchRequest>[];
    pendingLaunchResponse = {
      'action': 'play',
      'bookId': 'book-9',
      'chapterIndex': 4,
    };

    controller.start();
    controller.setLaunchListener(received.add);
    await flush();

    expect(received, hasLength(1));
    expect(received.first.action, 'play');
    expect(received.first.bookId, 'book-9');
    expect(received.first.chapterIndex, 4);
  });
}
