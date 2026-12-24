import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:audiobook_app/epub_import.dart';
import 'package:epubx/epubx.dart' hide Image;
import 'package:flutter_test/flutter_test.dart';

final _sampleCoverBytes = Uint8List.fromList(<int>[
  0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10, 0x4a, 0x46, 0x49, 0x46, 0x00, 0x01,
  0x01, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0xff, 0xd9,
]);

final _fallbackCoverBytes = Uint8List.fromList(<int>[
  0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d,
]);

Uint8List _buildStoredZip(Map<String, List<int>> files, {bool deflateOpf = false}) {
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
    final useDeflate = deflateOpf && entry.key.endsWith('.opf');
    final payload = useDeflate ? ZLibEncoder(raw: true).convert(raw) : raw;
    final method = useDeflate ? 8 : 0;
    final crc = crc32(raw);
    final localOffset = offset;

    add32(out, 0x04034b50);
    add16(out, 20);
    add16(out, 0x0800);
    add16(out, method);
    add16(out, 0);
    add16(out, 0);
    add32(out, crc);
    add32(out, payload.length);
    add32(out, raw.length);
    add16(out, nameBytes.length);
    add16(out, 0);
    out.add(nameBytes);
    out.add(payload);
    offset += 30 + nameBytes.length + payload.length;

    add32(central, 0x02014b50);
    add16(central, 20);
    add16(central, 20);
    add16(central, 0x0800);
    add16(central, method);
    add16(central, 0);
    add16(central, 0);
    add32(central, crc);
    add32(central, payload.length);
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

Uint8List _buildTestEpub({
  String title = 'Test Novel',
  String author = 'Jane Doe',
  String metadataExtra = '',
  String manifestExtra = '',
  String spineItems = '<itemref idref="ch1"/>',
  String navSrc = 'text/ch1.xhtml',
  Map<String, List<int>> extraFiles = const {},
  bool deflateOpf = false,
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
    <dc:identifier id="BookId">urn:uuid:test-book</dc:identifier>
    $metadataExtra
  </metadata>
  <manifest>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    <item id="ch1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>
    $manifestExtra
  </manifest>
  <spine toc="ncx">
    $spineItems
  </spine>
</package>''';

  final ncxXml = '''<?xml version="1.0" encoding="UTF-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
  <head>
    <meta name="dtb:uid" content="urn:uuid:test-book"/>
  </head>
  <docTitle><text>$title</text></docTitle>
  <navMap>
    <navPoint id="np-1" playOrder="1">
      <navLabel><text>Chapter One</text></navLabel>
      <content src="$navSrc"/>
    </navPoint>
  </navMap>
</ncx>''';

  final chapterHtml = '''<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
  <head><title>Chapter One</title></head>
  <body><h1>Chapter One</h1><p>It was a bright cold day in April.</p></body>
</html>''';

  final files = <String, List<int>>{
    'mimetype': utf8.encode('application/epub+zip'),
    'META-INF/container.xml': utf8.encode(containerXml),
    'OEBPS/content.opf': utf8.encode(opfXml),
    'OEBPS/toc.ncx': utf8.encode(ncxXml),
    'OEBPS/text/ch1.xhtml': utf8.encode(chapterHtml),
    ...extraFiles,
  };
  return _buildStoredZip(files, deflateOpf: deflateOpf);
}

EpubManifestItem _manifestItem({
  String? id,
  String? href,
  String? mediaType = 'image/jpeg',
}) {
  return EpubManifestItem()
    ..Id = id
    ..Href = href
    ..MediaType = mediaType;
}

void main() {
  group('findManifestItem', () {
    test('prefers ID match (exact then case-insensitive) before href fallback', () {
      final byId = _manifestItem(id: 'pic_1', href: 'images/real_cover.jpg');
      final byHref = _manifestItem(id: 'other', href: 'pic_1');
      final items = [byHref, byId];

      expect(findManifestItem(items, 'pic_1'), same(byId));
      expect(findManifestItem(items, 'PIC_1'), same(byId));
    });

    test('falls back to exact and path-boundary suffix href match', () {
      final pic = _manifestItem(id: 'img_1', href: 'images/pic_1.jpg');
      final nested = _manifestItem(id: 'img_2', href: 'OEBPS/images/sub/pic_2.jpg');
      final decoy = _manifestItem(id: 'img_3', href: 'images/other_pic_1.jpg');
      final items = [decoy, pic, nested];

      expect(findManifestItem(items, 'images/pic_1.jpg'), same(pic));
      expect(findManifestItem(items, './images/pic_1.jpg'), same(pic));
      expect(findManifestItem(items, 'OEBPS/images/pic_1.jpg'), same(pic));
      expect(findManifestItem(items, 'pic_1.jpg'), same(pic));
      expect(findManifestItem(items, 'sub/pic_2.jpg'), same(nested));
      expect(findManifestItem(items, 'pic_2.jpg'), same(nested));
      // Suffix matching respects path boundaries and avoids partial filename collisions.
      expect(findManifestItem([decoy], 'pic_1.jpg'), isNull);
    });

    test('handles percent-encoded hrefs and Windows separators', () {
      final item = _manifestItem(id: 'img_space', href: 'Images/Cover%20Art.jpg');
      expect(findManifestItem([item], r'images\cover art.jpg'), same(item));
      expect(findManifestItem([item], 'cover art.jpg'), same(item));
    });
  });

  group('importEpubBytes', () {
    test('FB2-style cover meta referencing href instead of manifest ID imports cleanly with cover', () async {
      final epubBytes = _buildTestEpub(
        metadataExtra: '<meta name="cover" content="images/pic_1.jpg"/>',
        manifestExtra:
            '<item id="img_001" href="images/pic_1.jpg" media-type="image/jpeg"/>',
        extraFiles: {'OEBPS/images/pic_1.jpg': _sampleCoverBytes},
      );

      // Verify raw epubx.readBook reproduces the exact reported failure.
      await expectLater(
        EpubReader.readBook(epubBytes),
        throwsA(
          predicate<Object>(
            (e) => e.toString().contains(
              'Incorrect EPUB manifest: item with ID = "images/pic_1.jpg" is missing.',
            ),
          ),
        ),
      );

      final warnings = <String>[];
      final parsed = await importEpubBytes(epubBytes, onWarning: warnings.add);

      expect(parsed.title, 'Test Novel');
      expect(parsed.author, 'Jane Doe');
      expect(parsed.chapters, hasLength(1));
      expect(parsed.chapters.first.text, contains('bright cold day in April'));
      expect(parsed.cover, _sampleCoverBytes);
      expect(warnings, isEmpty);
    });

    test('cover meta matching manifest href by suffix resolves cover', () async {
      final epubBytes = _buildTestEpub(
        metadataExtra: '<meta name="cover" content="pic_1.jpg"/>',
        manifestExtra:
            '<item id="img_001" href="images/nested/pic_1.jpg" media-type="image/jpeg"/>',
        extraFiles: {'OEBPS/images/nested/pic_1.jpg': _sampleCoverBytes},
      );

      final warnings = <String>[];
      final parsed = await importEpubBytes(epubBytes, onWarning: warnings.add);

      expect(parsed.chapters, hasLength(1));
      expect(parsed.cover, _sampleCoverBytes);
      expect(warnings, isEmpty);
    });

    test('unresolved cover reference logs a warning and imports book without a cover', () async {
      final epubBytes = _buildTestEpub(
        metadataExtra: '<meta name="cover" content="images/missing_cover.jpg"/>',
      );

      final warnings = <String>[];
      final parsed = await importEpubBytes(epubBytes, onWarning: warnings.add);

      expect(parsed.title, 'Test Novel');
      expect(parsed.chapters, hasLength(1));
      expect(parsed.cover, isNull);
      expect(
        warnings.any((w) => w.contains('images/missing_cover.jpg')),
        isTrue,
      );
    });

    test('unresolved cover reference logs a warning and uses fallback cover image if available', () async {
      final epubBytes = _buildTestEpub(
        metadataExtra: '<meta name="cover" content="nonexistent_cover_id"/>',
        manifestExtra:
            '<item id="img_cov" href="images/book_cover.png" media-type="image/png"/>',
        extraFiles: {'OEBPS/images/book_cover.png': _fallbackCoverBytes},
      );

      final warnings = <String>[];
      final parsed = await importEpubBytes(epubBytes, onWarning: warnings.add);

      expect(parsed.chapters, hasLength(1));
      expect(parsed.cover, _fallbackCoverBytes);
      expect(
        warnings.any((w) => w.contains('nonexistent_cover_id')),
        isTrue,
      );
    });

    test('missing ID attribute on an image manifest item never aborts import', () async {
      final epubBytes = _buildTestEpub(
        metadataExtra: '<meta name="cover" content="images/pic_1.jpg"/>',
        manifestExtra: '<item href="images/pic_1.jpg" media-type="image/jpeg"/>',
        extraFiles: {'OEBPS/images/pic_1.jpg': _sampleCoverBytes},
        deflateOpf: true,
      );

      final warnings = <String>[];
      final parsed = await importEpubBytes(epubBytes, onWarning: warnings.add);

      expect(parsed.title, 'Test Novel');
      expect(parsed.chapters, hasLength(1));
      expect(parsed.cover, _sampleCoverBytes);
      expect(warnings.any((w) => w.contains('missing an id')), isTrue);
    });

    test('missing inline image file declared in manifest does not abort import', () async {
      final epubBytes = _buildTestEpub(
        metadataExtra: '<meta name="cover" content="cover_id"/>',
        manifestExtra: '''
          <item id="cover_id" href="images/cover.jpg" media-type="image/jpeg"/>
          <item id="missing_img" href="images/not_in_zip.jpg" media-type="image/jpeg"/>
        ''',
        extraFiles: {'OEBPS/images/cover.jpg': _sampleCoverBytes},
      );

      final parsed = await importEpubBytes(epubBytes);

      expect(parsed.chapters, hasLength(1));
      expect(parsed.cover, _sampleCoverBytes);
    });

    test('cover item declared with non-standard image/jpg MIME type still resolves', () async {
      final epubBytes = _buildTestEpub(
        metadataExtra: '<meta name="cover" content="images/pic_1.jpg"/>',
        manifestExtra:
            '<item id="img_001" href="images/pic_1.jpg" media-type="image/jpg"/>',
        extraFiles: {'OEBPS/images/pic_1.jpg': _sampleCoverBytes},
      );

      final parsed = await importEpubBytes(epubBytes);

      expect(parsed.chapters, hasLength(1));
      expect(parsed.cover, _sampleCoverBytes);
    });

    test('cover meta pointing to an HTML cover wrapper extracts its embedded image', () async {
      final coverHtml = '''<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
  <body><img src="../images/pic_1.jpg" alt="Cover"/></body>
</html>''';
      final epubBytes = _buildTestEpub(
        metadataExtra: '<meta name="cover" content="cover_page"/>',
        manifestExtra: '''
          <item id="cover_page" href="text/cover.xhtml" media-type="application/xhtml+xml"/>
          <item id="pic1" href="images/pic_1.jpg" media-type="image/jpeg"/>
        ''',
        extraFiles: {
          'OEBPS/text/cover.xhtml': utf8.encode(coverHtml),
          'OEBPS/images/pic_1.jpg': _sampleCoverBytes,
        },
      );

      final parsed = await importEpubBytes(epubBytes);

      expect(parsed.chapters, hasLength(1));
      expect(parsed.cover, _sampleCoverBytes);
    });

    test('broken NCX chapter reference falls back cleanly to spine chapters', () async {
      final epubBytes = _buildTestEpub(
        navSrc: 'text/missing_nav_target.xhtml',
      );

      final warnings = <String>[];
      final parsed = await importEpubBytes(epubBytes, onWarning: warnings.add);

      expect(parsed.chapters, hasLength(1));
      expect(parsed.chapters.first.text, contains('bright cold day in April'));
      expect(warnings.any((w) => w.contains('falling back to spine')), isTrue);
    });

    test('12-part EPUB with missing cover image and TOC referencing only part1 imports all 12 parts', () async {
      final manifestParts = StringBuffer();
      final spineParts = StringBuffer();
      final extraFiles = <String, List<int>>{};
      for (var i = 1; i <= 12; i++) {
        manifestParts.writeln(
          '<item id="part$i" href="part$i.xhtml" media-type="application/xhtml+xml"/>',
        );
        spineParts.writeln('<itemref idref="part$i" linear="yes"/>');
        extraFiles['OEBPS/part$i.xhtml'] = utf8.encode('''<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
  <head><title>Part $i</title></head>
  <body><h1>Part $i</h1><p>Unique narrative content for part number $i of the novel.</p></body>
</html>''');
      }

      final epubBytes = _buildTestEpub(
        title: "The King's Coat",
        author: 'Dewey Lambdin',
        metadataExtra: '<meta name="cover" content="images/pic_1.jpg"/>',
        manifestExtra: '''
          <item id="missing_cover" href="images/pic_1.jpg" media-type="image/jpeg"/>
          $manifestParts
        ''',
        spineItems: spineParts.toString(),
        navSrc: 'part1.xhtml',
        extraFiles: extraFiles,
      );

      final warnings = <String>[];
      final parsed = await importEpubBytes(epubBytes, onWarning: warnings.add);

      expect(parsed.title, "The King's Coat");
      expect(parsed.author, 'Dewey Lambdin');
      expect(parsed.cover, isNull);
      expect(parsed.chapters, hasLength(12));
      for (var i = 1; i <= 12; i++) {
        expect(
          parsed.chapters[i - 1].text,
          contains('Unique narrative content for part number $i'),
        );
      }
      expect(warnings.any((w) => w.contains('images/pic_1.jpg')), isTrue);
      expect(warnings.any((w) => w.contains('part2.xhtml')), isTrue);
    });

    test('spine fallback respects explicit linear="yes" and logs skipped linear="no" and missing items', () async {
      final manifestParts = StringBuffer();
      final spineParts = StringBuffer()
        ..writeln('<itemref idref="cover_page" linear="no"/>')
        ..writeln('<itemref idref="ghost_missing_id" linear="yes"/>');
      final extraFiles = <String, List<int>>{
        'OEBPS/cover.xhtml': utf8.encode(
          '<html><body><p>Cover page</p></body></html>',
        ),
      };
      manifestParts.writeln(
        '<item id="cover_page" href="cover.xhtml" media-type="application/xhtml+xml"/>',
      );
      for (var i = 1; i <= 12; i++) {
        manifestParts.writeln(
          '<item id="part$i" href="part$i.xhtml" media-type="application/xhtml+xml"/>',
        );
        spineParts.writeln('<itemref idref="part$i" linear="yes"/>');
        extraFiles['OEBPS/part$i.xhtml'] = utf8.encode(
          '<html><body><p>Spine chapter $i body text.</p></body></html>',
        );
      }

      final epubBytes = _buildTestEpub(
        manifestExtra: manifestParts.toString(),
        spineItems: spineParts.toString(),
        navSrc: 'missing_toc_target.xhtml',
        extraFiles: extraFiles,
      );

      final warnings = <String>[];
      final parsed = await importEpubBytes(epubBytes, onWarning: warnings.add);

      expect(parsed.chapters, hasLength(12));
      for (var i = 1; i <= 12; i++) {
        expect(parsed.chapters[i - 1].text, contains('Spine chapter $i body text.'));
      }
      expect(
        warnings.any((w) => w.contains('cover_page') && w.contains('linear="no"')),
        isTrue,
      );
      expect(
        warnings.any((w) => w.contains('ghost_missing_id') && w.contains('manifest')),
        isTrue,
      );
    });

    test('partial TOC with gaps preserves reading order across unreferenced spine parts', () async {
      final containerXml = '''<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>''';
      final opfXml = '''<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="BookId">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Split Novel</dc:title>
    <dc:creator>Author</dc:creator>
    <dc:identifier id="BookId">urn:uuid:split-novel</dc:identifier>
  </metadata>
  <manifest>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    <item id="p1" href="part1.xhtml" media-type="application/xhtml+xml"/>
    <item id="p2" href="part2.xhtml" media-type="application/xhtml+xml"/>
    <item id="p3" href="part3.xhtml" media-type="application/xhtml+xml"/>
    <item id="p4" href="part4.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine toc="ncx">
    <itemref idref="p1" linear="yes"/>
    <itemref idref="p2" linear="yes"/>
    <itemref idref="p3" linear="yes"/>
    <itemref idref="p4" linear="yes"/>
  </spine>
</package>''';
      final ncxXml = '''<?xml version="1.0" encoding="UTF-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
  <head><meta name="dtb:uid" content="urn:uuid:split-novel"/></head>
  <docTitle><text>Split Novel</text></docTitle>
  <navMap>
    <navPoint id="np-1" playOrder="1">
      <navLabel><text>Book One</text></navLabel>
      <content src="part1.xhtml"/>
    </navPoint>
    <navPoint id="np-2" playOrder="2">
      <navLabel><text>Book Two</text></navLabel>
      <content src="part3.xhtml"/>
    </navPoint>
  </navMap>
</ncx>''';

      final epubBytes = _buildStoredZip({
        'mimetype': utf8.encode('application/epub+zip'),
        'META-INF/container.xml': utf8.encode(containerXml),
        'OEBPS/content.opf': utf8.encode(opfXml),
        'OEBPS/toc.ncx': utf8.encode(ncxXml),
        'OEBPS/part1.xhtml': utf8.encode('<html><body><p>Alpha one</p></body></html>'),
        'OEBPS/part2.xhtml': utf8.encode('<html><body><p>Beta two</p></body></html>'),
        'OEBPS/part3.xhtml': utf8.encode('<html><body><p>Gamma three</p></body></html>'),
        'OEBPS/part4.xhtml': utf8.encode('<html><body><p>Delta four</p></body></html>'),
      });

      final parsed = await importEpubBytes(epubBytes);
      expect(parsed.chapters, hasLength(4));
      expect(parsed.chapters[0].title, 'Book One');
      expect(parsed.chapters[0].text, contains('Alpha one'));
      expect(parsed.chapters[1].text, contains('Beta two'));
      expect(parsed.chapters[2].title, 'Book Two');
      expect(parsed.chapters[2].text, contains('Gamma three'));
      expect(parsed.chapters[3].text, contains('Delta four'));
    });

    test('malformed UTF-8 and invalid manifest asset entries do not drop subsequent chapters', () async {
      final invalidUtf8Html = <int>[
        ...utf8.encode('<html><body><p>Part 2 smart quote '),
        0x92, // Invalid UTF-8 byte (Windows-1252 apostrophe)
        ...utf8.encode(' survives.</p></body></html>'),
      ];
      final epubBytes = _buildTestEpub(
        manifestExtra: '''
          <item id="broken_no_href" media-type="image/jpeg"/>
          <item href="fonts/custom.ttf"/>
          <item id="part1" href="part1.xhtml" media-type="application/xhtml+xml"/>
          <item id="part2" href="part2.xhtml" media-type="application/xhtml+xml"/>
          <item id="part3" href="part3.xhtml" media-type="application/xhtml+xml"/>
        ''',
        spineItems: '''
          <itemref idref="part1" linear="yes"/>
          <itemref idref="part2" linear="yes"/>
          <itemref idref="part3" linear="yes"/>
        ''',
        navSrc: 'part1.xhtml',
        extraFiles: {
          'OEBPS/part1.xhtml': utf8.encode('<html><body><p>Part 1 text.</p></body></html>'),
          'OEBPS/part2.xhtml': invalidUtf8Html,
          'OEBPS/part3.xhtml': utf8.encode('<html><body><p>Part 3 text.</p></body></html>'),
        },
      );

      final warnings = <String>[];
      final parsed = await importEpubBytes(epubBytes, onWarning: warnings.add);

      expect(parsed.chapters, hasLength(3));
      expect(parsed.chapters[0].text, contains('Part 1 text.'));
      expect(parsed.chapters[1].text, contains('Part 2 smart quote'));
      expect(parsed.chapters[2].text, contains('Part 3 text.'));
      expect(warnings.any((w) => w.contains('broken_no_href')), isTrue);
    });

    test('normal EPUB with short front-matter before Chapter 1 preserves chapter 0 index', () async {
      final epubBytes = _buildTestEpub(
        manifestExtra: '''
          <item id="title_page" href="text/title.xhtml" media-type="application/xhtml+xml"/>
          <item id="ch2" href="text/ch2.xhtml" media-type="application/xhtml+xml"/>
        ''',
        spineItems: '''
          <itemref idref="title_page"/>
          <itemref idref="ch1"/>
          <itemref idref="ch2"/>
        ''',
        navSrc: 'text/ch1.xhtml',
        extraFiles: {
          'OEBPS/text/title.xhtml': utf8.encode('<html><body><p>Test Novel</p></body></html>'),
          'OEBPS/text/ch2.xhtml': utf8.encode('<html><body><p>Chapter Two text.</p></body></html>'),
        },
      );

      final parsed = await importEpubBytes(epubBytes);
      expect(parsed.chapters, hasLength(2));
      expect(parsed.chapters[0].title, 'Chapter One');
      expect(parsed.chapters[0].text, contains('bright cold day in April'));
      expect(parsed.chapters[1].text, contains('Chapter Two text.'));
    });
  });
}
