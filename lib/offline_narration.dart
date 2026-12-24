import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'kokoro/worker.dart';
import 'narration_dictionary.dart';
import 'narration_storage.dart';
import 'reader_content.dart';
import 'offline_reader_text.dart';
import 'text_sanitizer.dart';

const offlineChannel = MethodChannel('dogreader3.kokoro');
const offlineVoices = {3: 'af_heart', 16: 'am_michael', 21: 'bf_emma'};

class _OfflineQueuedChapter {
  const _OfflineQueuedChapter({
    required this.bookId,
    required this.bookTitle,
    required this.index,
    required this.chapter,
    required this.sid,
    required this.threads,
  });
  final String bookId;
  final String bookTitle;
  final int index;
  final ReaderChapter chapter;
  final int sid;
  final int threads;
}

/// Separate from the cloud queue: no local request can become a cloud job.
class OfflineNarration extends ChangeNotifier with WidgetsBindingObserver {
  OfflineNarration({
    required this.beforeSelect,
    this.documentsDirectory = getApplicationDocumentsDirectory,
    this.isChapterPlaying,
    this.onChapterStateChanged,
  });
  final Future<Directory> Function() documentsDirectory;
  final Future<void> Function(String, int) beforeSelect;
  final bool Function(String bookId, int index)? isChapterPlaying;
  final Future<void> Function(
    String bookId,
    int chapterIndex,
    Map<String, dynamic> jobState,
  )? onChapterStateChanged;
  String root = '', output = '', modelManifest = '', frontendManifest = '';
  bool ready = false, installing = false, _polling = false;
  int threads = 2;
  String status = 'Checking offline files…';
  Map<String, dynamic>? job;
  Map<String, dynamic> recordings = {};
  final List<_OfflineQueuedChapter> _pendingQueue = [];
  Timer? _timer;
  Future<void>? _initializing;
  String? _selectedJob;
  String? _reportedOutcomeJob;
  bool get active => job?['active'] == true;
  bool get busy => installing || active;
  int get pendingQueueCount => _pendingQueue.length;

  Future<void> initialize() => _initializing ??= _initialize();
  Future<void> _initialize() async {
    WidgetsBinding.instance.addObserver(this);
    modelManifest = await rootBundle.loadString('fp32-model-manifest.json');
    frontendManifest = await rootBundle.loadString('english-frontend-manifest.json');
    final paths = Map<String, dynamic>.from(await offlineChannel.invokeMethod('paths') as Map);
    root = paths['files'] as String;
    output = paths['output'] as String;
    final settings = File('$root/offline-settings.json');
    if (await settings.exists()) {
      try {
        final saved = jsonDecode(await settings.readAsString()) as Map;
        if ([1, 2, 4].contains(saved['threads'])) {
          threads = saved['threads'] as int;
        }
      } catch (_) {}
    }
    await checkFiles();
    final promoted = File('$root/offline-promoted-job.txt');
    if (await promoted.exists()) _selectedJob = await promoted.readAsString();
    await poll();
  }

  void _syncTimer() {
    if (active || _pendingQueue.isNotEmpty) {
      _timer ??= Timer.periodic(const Duration(seconds: 1), (_) {
        if (WidgetsBinding.instance.lifecycleState == null ||
            WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
          unawaited(poll());
        }
      });
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  Future<void> setThreads(int value) async {
    if (![1, 2, 4].contains(value)) return;
    threads = value;
    notifyListeners();
    if (root.isNotEmpty) {
      try {
        await File('$root/offline-settings.json').writeAsString(
          jsonEncode({'threads': threads}),
          flush: true,
        );
      } catch (_) {}
    }
  }

  Future<void> checkFiles() async {
    final model = jsonDecode(modelManifest) as Map;
    final frontend = jsonDecode(frontendManifest) as Map;
    bool marker(Map spec, String value) {
      final file = File('$root/${spec['directory']}/READY');
      return file.existsSync() && file.readAsStringSync() == value;
    }
    ready = marker(model, model['archiveSha256'] as String) && marker(frontend, frontend['id'] as String);
    status = ready ? 'FP32 and Misaki ready. Narration works offline.' : 'Download offline files once to begin.';
    notifyListeners();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(poll());
  }

  Future<void> poll() async {
    if (_polling || root.isEmpty || installing) return;
    _polling = true;
    _OfflineQueuedChapter? nextQueued;
    try {
      final text = await offlineChannel.invokeMethod<String>('generationStatus');
      job = text == null ? null : Map<String, dynamic>.from(jsonDecode(text) as Map);
      final index = File('$root/offline-recordings.json');
      if (await index.exists()) recordings = jsonDecode(await index.readAsString()) as Map<String, dynamic>;
      if (job != null) {
        status = job!['message'] as String? ?? job!['phase'] as String? ?? status;
        // Completion promotion runs only on the UI owner, using the existing
        // serialized metadata writer. The service never races this shared file.
        final chapter = job!['chapter'];
        if (active && chapter is Map) {
          final bookId = chapter['bookId'] as String?;
          final chapterIndex = chapter['chapterIndex'] as int?;
          if (bookId != null && chapterIndex != null && onChapterStateChanged != null) {
            await onChapterStateChanged!(bookId, chapterIndex, {
              'status': 'generating',
              'engine': 'kokoro_offline',
              'voice': chapter['voice'],
              'offlineJobId': job!['jobId'],
              if (job!['completedChunks'] is int) 'progress': job!['completedChunks'],
              if (job!['totalChunks'] is int) 'chunks': job!['totalChunks'],
            });
          }
        } else if (!active && job!['outcome'] == 'completed' && chapter is Map) {
          final item = recordings[chapter['key']];
          final bookId = chapter['bookId'] as String?;
          final chapterIndex = chapter['chapterIndex'] as int?;
          final isPlayingCurrent = bookId != null &&
              chapterIndex != null &&
              (isChapterPlaying?.call(bookId, chapterIndex) ?? false);
          if (item is Map &&
              item['jobId'] == job!['jobId'] &&
              _selectedJob != item['jobId'] &&
              !isPlayingCurrent) {
            await select(Map<String, dynamic>.from(item));
            _selectedJob = item['jobId'] as String;
            await File('$root/offline-promoted-job.txt').writeAsString(_selectedJob!, flush: true);
            if (bookId != null && chapterIndex != null && onChapterStateChanged != null) {
              await onChapterStateChanged!(bookId, chapterIndex, {
                'status': 'ready',
                'delivery': 'downloaded',
                'localAvailable': true,
                'offlineJobId': item['jobId'],
                for (final key in [
                  'engine',
                  'voice',
                  'model_version',
                  'settings',
                  'narration_dictionary',
                  'narration_offsets',
                ])
                  if (item.containsKey(key)) key: item[key],
              });
            }
          }
          if (_pendingQueue.isNotEmpty) {
            nextQueued = _pendingQueue.removeAt(0);
          }
        } else if (!active &&
            job!['outcome'] is String &&
            job!['outcome'] != 'completed' &&
            chapter is Map) {
          final jobId = job!['jobId'] as String?;
          if (jobId != null && _reportedOutcomeJob != '$jobId:${job!['outcome']}') {
            _reportedOutcomeJob = '$jobId:${job!['outcome']}';
            final bookId = chapter['bookId'] as String?;
            final chapterIndex = chapter['chapterIndex'] as int?;
            if (bookId != null && chapterIndex != null && onChapterStateChanged != null) {
              await onChapterStateChanged!(bookId, chapterIndex, {
                'status': 'error',
                'engine': 'kokoro_offline',
                'voice': chapter['voice'],
                'offlineJobId': jobId,
                'error': job!['message'] ?? 'Offline generation ${job!['outcome']}.',
              });
            }
          }
        }
      }
    } catch (e) {
      status = 'Offline status: $e';
    } finally {
      _polling = false;
      _syncTimer();
      notifyListeners();
    }
    if (nextQueued != null && !busy) {
      try {
        await generate(
          bookId: nextQueued.bookId,
          bookTitle: nextQueued.bookTitle,
          index: nextQueued.index,
          chapter: nextQueued.chapter,
          sid: nextQueued.sid,
          threads: nextQueued.threads,
        );
      } catch (e) {
        status = 'Offline status: $e';
        notifyListeners();
      }
    }
  }

  Future<void> install() async {
    if (busy) return;
    installing = true; notifyListeners();
    await offlineChannel.invokeMethod('keepAwake', true);
    try {
      await _installOperation({'operation': 'install', 'manifest': modelManifest, 'root': root});
      await _installOperation({'operation': 'installFrontend', 'frontendManifest': frontendManifest, 'root': root});
      await checkFiles();
    } catch (e) {
      status = 'Offline installation: $e';
    } finally {
      await offlineChannel.invokeMethod('keepAwake', false);
      installing = false; notifyListeners();
    }
  }

  Future<void> _installOperation(Map<String, dynamic> args) async {
    final receive = ReceivePort();
    await Isolate.spawn(worker, {...args, 'port': receive.sendPort}, onError: receive.sendPort, onExit: receive.sendPort);
    try {
      await for (final event in receive) {
        if (event is! Map) throw StateError('Installer stopped unexpectedly: $event');
        if (event['error'] != null) throw StateError(event['error'].toString());
        if (event['done'] == true) return;
        if (event['status'] is String) { status = event['status'] as String; notifyListeners(); }
      }
    } finally { receive.close(); }
  }

  Future<void> generate({required String bookId, required String bookTitle,
      required int index, required ReaderChapter chapter, required int sid, required int threads}) async {
    if (busy) throw StateError('One offline chapter can run at a time.');
    if (!ready) throw StateError('Download the FP32 model and English frontend first.');
    if (await offlineChannel.invokeMethod<bool>('notificationPermission') != true) {
      throw StateError('Allow notifications to generate in the background.');
    }
    final sanitizer = textSanitizer.effective(bookId);
    final sanitized = sanitizer.sanitizeChapter(chapter);
    final dictionary = narrationDictionary.effective(bookId);
    final spoken = dictionary.transform(sanitized);
    final engineText = offlineReaderText(spoken.text);
    if (spoken.text.trim().isEmpty) throw StateError('Chapter is silent under the current dictionary.');
    final model = jsonDecode(modelManifest) as Map;
    final id = DateTime.now().microsecondsSinceEpoch.toString();
    final metadata = <String, dynamic>{
      'key': '$bookId:$index', 'bookId': bookId, 'chapterIndex': index,
      'bookTitle': bookTitle, 'chapterTitle': sanitized.title,
      'engine': 'kokoro_offline', 'voice': offlineVoices[sid], 'model_version': 'kokoro-82m-fp32',
      'modelSha256': model['files']['model.onnx']['sha256'],
      'frontend': 'misaki-fonnx-1.2.0-api28-v1',
      'settings': {'threads': threads, 'sid': sid, 'speed': 1.0, 'runtime': 'sherpa_onnx 2.0.1 CPU'},
      'sourceSha256': sha256.convert(utf8.encode(sanitized.text)).toString(),
      'readerWhitespaceNormalization': 'reader-paragraph-indent-v1',
      'spokenSha256': sha256.convert(utf8.encode(engineText)).toString(),
      'text_sanitizer': sanitizer.toJson(),
      'narration_dictionary': dictionary.toJson(), 'narration_offsets': spoken.offsets,
    };
    await offlineChannel.invokeMethod('startGeneration', {
      'id': id, 'model': '$root/${model['directory']}', 'root': root, 'output': output,
      'variant': 'fp32', 'modelFile': 'model.onnx', 'modelSha': model['archiveSha256'],
      'modelFileSha': model['files']['model.onnx']['sha256'],
      'frontend': 'misaki', 'frontendManifest': frontendManifest,
      'text': engineText, 'sid': sid, 'british': sid == 21, 'threads': threads,
      'repeats': 1, 'chapter': metadata,
    });
    await poll();
  }

  Future<void> enqueueChapters({
    required String bookId,
    required String bookTitle,
    required List<MapEntry<int, ReaderChapter>> chapters,
    required int sid,
    int? threads,
  }) async {
    if (chapters.isEmpty) return;
    if (!ready) {
      throw StateError('Download the FP32 model and English frontend first.');
    }
    final useThreads = threads ?? this.threads;
    _pendingQueue.removeWhere((item) => item.bookId == bookId);
    for (final entry in chapters) {
      _pendingQueue.add(
        _OfflineQueuedChapter(
          bookId: bookId,
          bookTitle: bookTitle,
          index: entry.key,
          chapter: entry.value,
          sid: sid,
          threads: useThreads,
        ),
      );
    }
    if (!busy && _pendingQueue.isNotEmpty) {
      final first = _pendingQueue.removeAt(0);
      await generate(
        bookId: first.bookId,
        bookTitle: first.bookTitle,
        index: first.index,
        chapter: first.chapter,
        sid: first.sid,
        threads: first.threads,
      );
    } else {
      notifyListeners();
    }
  }

  Future<void> resume() async {
    if (busy || job == null || job!['outcome'] == 'completed') return;
    final id = job!['jobId'] as String;
    final request = jsonDecode(await File('$root/generation-jobs/$id/request.json').readAsString()) as Map<String, dynamic>;
    if (await offlineChannel.invokeMethod<bool>('notificationPermission') != true) throw StateError('Allow notifications first.');
    await offlineChannel.invokeMethod('startGeneration', request);
    await poll();
  }

  Future<void> cancel() async {
    _pendingQueue.clear();
    await offlineChannel.invokeMethod('cancelGeneration');
    await poll();
  }

  Future<void> select(Map<String, dynamic> item) async {
    final result = item['result'] as Map;
    final wav = File(result['path'] as String);
    if (!await wav.exists() || await wav.length() != result['wavBytes']) throw StateError('Completed WAV is missing or incomplete.');
    final book = item['bookId'] as String, index = item['chapterIndex'] as int;
    await beforeSelect(book, index);
    final docs = await documentsDirectory();
    await updateNarrationJson(File('${docs.path}/narration_state.json'), (data) {
      final previous = data[item['key']];
      final same = previous is Map && previous['offlineJobId'] == item['jobId'];
      data[item['key'] as String] = {
        'path': wav.path, 'positionMs': same ? previous['positionMs'] ?? 0 : 0,
        'offlineJobId': item['jobId'],
        for (final key in ['engine', 'voice', 'model_version', 'modelSha256', 'frontend', 'settings',
          'sourceSha256', 'spokenSha256', 'readerWhitespaceNormalization', 'narration_dictionary', 'narration_offsets']) key: item[key],
      };
    });
  }

  Future<void> export(String path) async { await offlineChannel.invokeMethod('export', path); }

  @override
  void dispose() {
    _timer?.cancel(); WidgetsBinding.instance.removeObserver(this); super.dispose();
  }
}
