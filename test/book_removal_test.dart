import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:audiobook_app/article_library.dart';
import 'package:audiobook_app/book_progress.dart';
import 'package:audiobook_app/main.dart';
import 'package:audiobook_app/narration_delivery.dart';
import 'package:audiobook_app/narration_files.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TestPaths extends PathProviderPlatform {
  _TestPaths(this.path);
  final String path;
  @override
  Future<String?> getApplicationDocumentsPath() async => path;
}

Uint8List _buildMinimalEpub({
  required String title,
  required String author,
  required String bodyText,
}) {
  final containerXml = '''<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>''';
  final opfXml = '''<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="BookId">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>$title</dc:title>
    <dc:creator>$author</dc:creator>
    <dc:identifier id="BookId">urn:uuid:$title</dc:identifier>
  </metadata>
  <manifest>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    <item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine toc="ncx">
    <itemref idref="ch1"/>
  </spine>
</package>''';
  final ncxXml = '''<?xml version="1.0" encoding="UTF-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
  <head><meta name="dtb:uid" content="urn:uuid:$title"/></head>
  <docTitle><text>$title</text></docTitle>
  <navMap>
    <navPoint id="np-1" playOrder="1">
      <navLabel><text>Chapter 1</text></navLabel>
      <content src="ch1.xhtml"/>
    </navPoint>
  </navMap>
</ncx>''';
  final chapterHtml = '''<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
  <body><h1>Chapter 1</h1><p>$bodyText</p></body>
</html>''';

  final files = <String, List<int>>{
    'mimetype': utf8.encode('application/epub+zip'),
    'META-INF/container.xml': utf8.encode(containerXml),
    'OEBPS/content.opf': utf8.encode(opfXml),
    'OEBPS/toc.ncx': utf8.encode(ncxXml),
    'OEBPS/ch1.xhtml': utf8.encode(chapterHtml),
  };

  final out = BytesBuilder(copy: false);
  final central = BytesBuilder(copy: false);
  var offset = 0;

  void add16(BytesBuilder b, int v) {
    b.addByte(v & 0xff);
    b.addByte((v >> 8) & 0xff);
  }

  void add32(BytesBuilder b, int v) {
    b.addByte(v & 0xff);
    b.addByte((v >> 8) & 0xff);
    b.addByte((v >> 16) & 0xff);
    b.addByte((v >> 24) & 0xff);
  }

  int crc32(List<int> data) {
    var crc = 0xffffffff;
    for (final byte in data) {
      crc ^= byte;
      for (var i = 0; i < 8; i++) {
        crc = (crc & 1) != 0 ? (crc >>> 1) ^ 0xedb88320 : (crc >>> 1);
      }
    }
    return (crc ^ 0xffffffff) & 0xffffffff;
  }

  for (final entry in files.entries) {
    final nameBytes = utf8.encode(entry.key);
    final raw = entry.value;
    final crc = crc32(raw);
    final localOffset = offset;

    add32(out, 0x04034b50);
    add16(out, 20);
    add16(out, 0x0800);
    add16(out, 0);
    add16(out, 0);
    add16(out, 0);
    add32(out, crc);
    add32(out, raw.length);
    add32(out, raw.length);
    add16(out, nameBytes.length);
    add16(out, 0);
    out.add(nameBytes);
    out.add(raw);
    offset += 30 + nameBytes.length + raw.length;

    add32(central, 0x02014b50);
    add16(central, 20);
    add16(central, 20);
    add16(central, 0x0800);
    add16(central, 0);
    add16(central, 0);
    add16(central, 0);
    add32(central, crc);
    add32(central, raw.length);
    add32(central, raw.length);
    add16(central, nameBytes.length);
    add16(central, 0);
    add16(central, 0);
    add16(central, 0);
    add16(central, 0);
    add32(central, 0);
    add32(central, localOffset);
    central.add(nameBytes);
  }

  final cdBytes = central.toBytes();
  final cdOffset = offset;
  out.add(cdBytes);

  add32(out, 0x06054b50);
  add16(out, 0);
  add16(out, 0);
  add16(out, files.length);
  add16(out, files.length);
  add32(out, cdBytes.length);
  add32(out, cdOffset);
  add16(out, 0);

  return out.toBytes();
}

void main() {
  test('deleteBookFiles, BookProgress.removeBook, and NarrationDelivery.removeBook isolate deleted book', () async {
    final root = await Directory.systemTemp.createTemp('dogreader_remove_unit_');
    addTearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });

    final epubs = Directory('${root.path}/epubs')..createSync(recursive: true);
    final narration = Directory('${root.path}/narration')
      ..createSync(recursive: true);

    final targetEpub = File('${epubs.path}/bookA.epub')..writeAsBytesSync([1, 2, 3]);
    final keepEpub = File('${epubs.path}/bookB.epub')..writeAsBytesSync([4, 5, 6]);
    final targetAudio = File('${narration.path}/bookA_0.mp3')..writeAsBytesSync([7, 8, 9]);
    final targetPart = File('${narration.path}/bookA_1.mp3.part')..writeAsBytesSync([7, 8]);
    final keepAudio = File('${narration.path}/bookB_0.mp3')..writeAsBytesSync([10, 11]);
    final customAudio = File('${root.path}/custom_bookA_0.wav')..writeAsBytesSync([12, 13]);

    final progress = BookProgress(documentsDirectory: () async => root);
    await progress.saveReading('bookA', 0, 120);
    await progress.saveReading('bookB', 0, 45);
    await progress.saveAudio('bookA', 0, const Duration(seconds: 30));
    await progress.saveAudio('bookB', 0, const Duration(seconds: 15));

    // Add a custom recording path to narration_state.json for bookA.
    final stateFile = File('${root.path}/narration_state.json');
    final state = Map<String, dynamic>.from(
      jsonDecode(await stateFile.readAsString()) as Map,
    );
    (state['bookA:0'] as Map)['path'] = customAudio.path;
    await stateFile.writeAsString(jsonEncode(state));

    final delivery = NarrationDelivery(
      documentsDirectory: () async => root,
      beforeReplace: (_, _) async {},
    );
    delivery.books['bookA'] = {0: {'status': 'ready', 'delivery': 'downloaded'}};
    delivery.books['bookB'] = {0: {'status': 'ready', 'delivery': 'downloaded'}};
    await delivery.save();

    var unloaded = false;
    await deleteBookFiles(
      root: root,
      bookId: 'bookA',
      unloadAudio: () async => unloaded = true,
    );
    await delivery.removeBook('bookA');
    await progress.removeBook('bookA');

    expect(unloaded, isTrue);
    expect(await targetEpub.exists(), isFalse);
    expect(await targetAudio.exists(), isFalse);
    expect(await targetPart.exists(), isFalse);
    expect(await customAudio.exists(), isFalse);
    expect(await keepEpub.exists(), isTrue);
    expect(await keepAudio.exists(), isTrue);

    expect(progress.readingPosition('bookA'), isNull);
    expect(progress.readingPosition('bookB')?['offset'], 45);
    expect(progress.listeningChapter('bookA'), isNull);
    expect(progress.listeningChapter('bookB'), 0);

    expect(delivery.books.containsKey('bookA'), isFalse);
    expect(delivery.books.containsKey('bookB'), isTrue);
    final queueJson = jsonDecode(
      await File('${root.path}/dogreader_queue.json').readAsString(),
    ) as Map;
    expect((queueJson['books'] as Map).containsKey('bookA'), isFalse);
    expect((queueJson['books'] as Map).containsKey('bookB'), isTrue);
  });

  testWidgets('LibraryScreen lets user cancel or confirm removing a book from library', (tester) async {
    final root = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('dogreader_remove_ui_'),
    ))!;
    final oldPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPaths(root.path);

    final progress = BookProgress(documentsDirectory: () async => root);
    final articleLibrary = ArticleLibrary(Future.value(root));

    try {
      final epubFile = File('${root.path}/epubs/1700000000000.epub');
      final narrationFile = File('${root.path}/narration/1700000000000_0.mp3');
      final readingStateFile = File('${root.path}/reading_state.json');
      await tester.runAsync(() async {
        await epubFile.parent.create(recursive: true);
        await epubFile.writeAsBytes(
          _buildMinimalEpub(
            title: 'Removable Novel',
            author: 'Test Author',
            bodyText: 'Hello from a removable book.',
          ),
        );
        await narrationFile.parent.create(recursive: true);
        await narrationFile.writeAsBytes(List<int>.filled(1200, 1));
        await readingStateFile.writeAsString(
          jsonEncode({
            'positions': {
              '1700000000000': {'chapter': 0, 'offset': 25},
            },
          }),
        );
      });

      Future<void> flushIo(bool Function() done) async {
        for (var i = 0; i < 30 && !done(); i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump();
        }
      }

      await tester.pumpWidget(
        MaterialApp(
          home: LibraryScreen(
            progressStore: progress,
            articleLibrary: articleLibrary,
            documentsDirectory: () async => root,
          ),
        ),
      );
      final dynamic state = tester.state(find.byType(LibraryScreen));
      await flushIo(() => (state.books as List).isNotEmpty);
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('Removable Novel'), findsOneWidget);
      expect(progress.readingPosition('1700000000000')?['offset'], 25);

      await tester.ensureVisible(find.byTooltip('Book options'));
      await tester.pump();

      // Open Book options menu and cancel removal first.
      await tester.tap(find.byTooltip('Book options'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Remove from library'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Remove book?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Removable Novel'), findsOneWidget);
      expect(await tester.runAsync(epubFile.exists), isTrue);

      // Open Book options menu and confirm removal.
      await tester.tap(find.byTooltip('Book options'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Remove from library'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Remove'));
      await tester.pump();
      await flushIo(() => (state.books as List).isEmpty);
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Removable Novel'), findsNothing);
      expect(await tester.runAsync(epubFile.exists), isFalse);
      expect(await tester.runAsync(narrationFile.exists), isFalse);
      expect(progress.readingPosition('1700000000000'), isNull);

      await tester.pumpWidget(const SizedBox());
    } finally {
      articleLibrary.dispose();
      progress.dispose();
      PathProviderPlatform.instance = oldPaths;
      await tester.runAsync(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });
    }
  });
}
