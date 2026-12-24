import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:epubx/epubx.dart' hide Image;
import 'package:flutter/foundation.dart';

import 'reader_content.dart';

/// Callback invoked for non-fatal warnings encountered during EPUB import.
typedef EpubImportWarningLogger = void Function(String message);

/// Parsed result of importing an EPUB file into Dogreader.
class ParsedEpubBook {
  final String title;
  final String author;
  final List<ReaderChapter> chapters;
  final Uint8List? cover;

  const ParsedEpubBook({
    required this.title,
    required this.author,
    required this.chapters,
    required this.cover,
  });
}

void _defaultWarningLogger(String message) {
  debugPrint('[EPUB import] $message');
}

/// Normalizes an EPUB archive/manifest path for case-insensitive comparison.
String normalizeEpubPath(String raw) {
  var value = raw.trim();
  if (value.isEmpty) return '';
  final hashIndex = value.indexOf('#');
  if (hashIndex != -1) value = value.substring(0, hashIndex);
  final queryIndex = value.indexOf('?');
  if (queryIndex != -1) value = value.substring(0, queryIndex);
  try {
    value = Uri.decodeFull(value);
  } catch (_) {
    // Keep raw value if percent-encoding is malformed.
  }
  value = value.replaceAll('\\', '/').trim();
  while (value.startsWith('./')) {
    value = value.substring(2);
  }
  while (value.startsWith('/')) {
    value = value.substring(1);
  }
  final parts = <String>[];
  for (final segment in value.split('/')) {
    if (segment.isEmpty || segment == '.') continue;
    if (segment == '..') {
      if (parts.isNotEmpty) parts.removeLast();
    } else {
      parts.add(segment);
    }
  }
  return parts.join('/').toLowerCase();
}

bool _pathsMatchExactOrSuffix(String a, String b) {
  if (a.isEmpty || b.isEmpty) return false;
  return a == b || a.endsWith('/$b') || b.endsWith('/$a');
}

/// Looks up a manifest item by [reference]:
/// 1. Matches by `id` (exact, then case-insensitive).
/// 2. Falls back to matching by `href` (normalized exact match).
/// 3. Falls back to matching by `href` (path-boundary suffix match).
EpubManifestItem? findManifestItem(
  Iterable<EpubManifestItem> items,
  String reference,
) {
  final trimmed = reference.trim();
  if (trimmed.isEmpty) return null;
  final trimmedLower = trimmed.toLowerCase();

  EpubManifestItem? caseInsensitiveIdMatch;
  for (final item in items) {
    final id = item.Id?.trim();
    if (id == null || id.isEmpty) continue;
    if (id == trimmed) return item;
    if (caseInsensitiveIdMatch == null && id.toLowerCase() == trimmedLower) {
      caseInsensitiveIdMatch = item;
    }
  }
  if (caseInsensitiveIdMatch != null) return caseInsensitiveIdMatch;

  final normalizedRef = normalizeEpubPath(trimmed);
  if (normalizedRef.isEmpty) return null;

  for (final item in items) {
    final href = item.Href;
    if (href == null || href.trim().isEmpty) continue;
    if (normalizeEpubPath(href) == normalizedRef) return item;
  }

  for (final item in items) {
    final href = item.Href;
    if (href == null || href.trim().isEmpty) continue;
    final normalizedHref = normalizeEpubPath(href);
    if (normalizedHref.isEmpty) continue;
    if (normalizedHref.endsWith('/$normalizedRef') ||
        normalizedRef.endsWith('/$normalizedHref')) {
      return item;
    }
  }

  return null;
}

bool _hasImageExtension(String path) {
  final normalized = normalizeEpubPath(path);
  return normalized.endsWith('.jpg') ||
      normalized.endsWith('.jpeg') ||
      normalized.endsWith('.png') ||
      normalized.endsWith('.gif') ||
      normalized.endsWith('.webp') ||
      normalized.endsWith('.bmp') ||
      normalized.endsWith('.svg');
}

bool _isImageManifestItem(EpubManifestItem item) {
  final mediaType = (item.MediaType ?? '').trim().toLowerCase();
  if (mediaType.startsWith('image/')) return true;
  if (mediaType.contains('html') ||
      mediaType.contains('xml') ||
      mediaType.contains('css') ||
      mediaType.startsWith('text/')) {
    return false;
  }
  return _hasImageExtension(item.Href ?? '');
}

bool _isHtmlManifestItem(EpubManifestItem item) {
  final mediaType = (item.MediaType ?? '').trim().toLowerCase();
  if (mediaType == 'application/xhtml+xml' || mediaType == 'text/html') {
    return true;
  }
  final normalized = normalizeEpubPath(item.Href ?? '');
  return normalized.endsWith('.xhtml') ||
      normalized.endsWith('.html') ||
      normalized.endsWith('.htm');
}

String? _inferMediaType(String href) {
  final imageType = _inferImageMediaType(href);
  if (imageType != null) return imageType;
  final normalized = normalizeEpubPath(href);
  if (normalized.endsWith('.xhtml')) return 'application/xhtml+xml';
  if (normalized.endsWith('.html') || normalized.endsWith('.htm')) {
    return 'text/html';
  }
  if (normalized.endsWith('.css')) return 'text/css';
  if (normalized.endsWith('.ncx')) return 'application/x-dtbncx+xml';
  if (normalized.endsWith('.ttf')) return 'font/truetype';
  if (normalized.endsWith('.otf')) return 'font/opentype';
  if (normalized.endsWith('.woff')) return 'font/woff';
  if (normalized.endsWith('.woff2')) return 'font/woff2';
  if (normalized.endsWith('.xml')) return 'application/xml';
  return 'application/octet-stream';
}

String? _inferImageMediaType(String href) {
  final normalized = normalizeEpubPath(href);
  if (normalized.endsWith('.jpg') || normalized.endsWith('.jpeg')) {
    return 'image/jpeg';
  }
  if (normalized.endsWith('.png')) return 'image/png';
  if (normalized.endsWith('.gif')) return 'image/gif';
  if (normalized.endsWith('.webp')) return 'image/webp';
  if (normalized.endsWith('.bmp')) return 'image/bmp';
  if (normalized.endsWith('.svg')) return 'image/svg+xml';
  return null;
}

/// Imports an EPUB from raw bytes without allowing missing/mismatched manifest
/// IDs for images or covers (or broken cover/image files) to abort the import.
Future<ParsedEpubBook> importEpubBytes(
  List<int> bytes, {
  EpubImportWarningLogger? onWarning,
}) async {
  final warn = onWarning ?? _defaultWarningLogger;
  final bookRef = await _openEpubTolerantly(bytes, warn);

  final styleSheets = await _readStyleSheets(bookRef, warn);
  final chapters = await _loadBookChapters(bookRef, styleSheets, warn);
  final cover = await _resolveCoverBytes(bookRef, warn);

  return ParsedEpubBook(
    title: (bookRef.Title ?? '').trim(),
    author: (bookRef.Author ?? '').trim(),
    chapters: chapters,
    cover: cover,
  );
}

Future<EpubBookRef> _openEpubTolerantly(
  List<int> bytes,
  EpubImportWarningLogger warn,
) async {
  try {
    return await EpubReader.openBook(bytes);
  } catch (error) {
    final message = error.toString();
    if (!message.contains('Incorrect EPUB manifest:')) {
      rethrow;
    }
    final repaired = _repairMissingImageManifestAttributes(bytes, warn);
    if (repaired == null) {
      rethrow;
    }
    return await EpubReader.openBook(repaired);
  }
}

Future<Map<String, String>> _readStyleSheets(
  EpubBookRef bookRef,
  EpubImportWarningLogger warn,
) async {
  final styleSheets = <String, String>{};
  final cssRefs = bookRef.Content?.Css;
  if (cssRefs == null || cssRefs.isEmpty) return styleSheets;

  for (final entry in cssRefs.entries) {
    try {
      styleSheets[entry.key] = await entry.value.readContentAsText();
    } catch (error) {
      warn('Skipping unreadable EPUB stylesheet "${entry.key}": $error');
    }
  }
  return styleSheets;
}

class _RawSpineRef {
  final String idRef;
  final bool isLinear;

  const _RawSpineRef({required this.idRef, required this.isLinear});
}

class _ResolvedSpineChapter {
  final int spineIndex;
  final String idRef;
  final String href;
  final String decodedHref;
  final String normalizedPath;
  final ReaderChapter parsed;

  const _ResolvedSpineChapter({
    required this.spineIndex,
    required this.idRef,
    required this.href,
    required this.decodedHref,
    required this.normalizedPath,
    required this.parsed,
  });

  ReaderChapter withTitle(String title) => ReaderChapter(
        title,
        parsed.text,
        parsed.ranges,
        narrationSeparators: parsed.narrationSeparators,
      );
}

class _ResolvedTocEntry {
  final String title;
  final _ResolvedSpineChapter? spineChapter;
  final ReaderChapter? standaloneChapter;
  final String normalizedPath;

  const _ResolvedTocEntry({
    required this.title,
    required this.normalizedPath,
    this.spineChapter,
    this.standaloneChapter,
  });
}

String _stripFragmentAndDecode(String raw) {
  final base = raw.split('#').first.split('?').first.trim();
  try {
    return Uri.decodeFull(base);
  } catch (_) {
    return base;
  }
}

String? _readOpfXmlFromBookRef(EpubBookRef bookRef) {
  final archive = bookRef.EpubArchive();
  if (archive == null) return null;

  String? opfPath;
  for (final file in archive.files) {
    if (normalizeEpubPath(file.name) == 'meta-inf/container.xml') {
      final dynamic content = file.content;
      if (content is List<int> && content.isNotEmpty) {
        final xml = utf8.decode(content, allowMalformed: true);
        final match = RegExp(
          r'''<rootfile\b[^>]*\bfull-path\s*=\s*["']([^"']+)["']''',
          caseSensitive: false,
        ).firstMatch(xml);
        opfPath = match?.group(1);
      }
      break;
    }
  }

  if (opfPath != null && opfPath.trim().isNotEmpty) {
    final normalizedOpf = normalizeEpubPath(opfPath);
    for (final file in archive.files) {
      if (normalizeEpubPath(file.name) == normalizedOpf) {
        final dynamic content = file.content;
        if (content is List<int> && content.isNotEmpty) {
          return utf8.decode(content, allowMalformed: true);
        }
      }
    }
  }

  for (final file in archive.files) {
    if (normalizeEpubPath(file.name).endsWith('.opf')) {
      final dynamic content = file.content;
      if (content is List<int> && content.isNotEmpty) {
        return utf8.decode(content, allowMalformed: true);
      }
    }
  }
  return null;
}

/// Reads spine `<itemref>` entries directly from the OPF XML when available.
///
/// Note: epubx 4.0.0's `PackageReader.readSpine` has an inverted boolean check
/// (`linearAttribute == null || linearAttribute.toLowerCase() == 'no'`), which
/// sets `IsLinear = false` for explicit `linear="yes"` spine items. Parsing the
/// OPF `<spine>` directly avoids dropping `linear="yes"` chapters.
List<_RawSpineRef> _readSpineRefs(EpubBookRef bookRef) {
  final opfXml = _readOpfXmlFromBookRef(bookRef);
  if (opfXml != null) {
    final withoutComments = opfXml.replaceAll(RegExp(r'<!--[\s\S]*?-->'), '');
    final spineMatch = RegExp(
      r'<(?:[A-Za-z0-9_.-]+:)?spine\b[^>]*>([\s\S]*?)</(?:[A-Za-z0-9_.-]+:)?spine>',
      caseSensitive: false,
    ).firstMatch(withoutComments);
    if (spineMatch != null) {
      final spineBody = spineMatch.group(1)!;
      final itemRefPattern = RegExp(
        r'<(?:[A-Za-z0-9_.-]+:)?itemref\b([^>]*)/?>',
        caseSensitive: false,
      );
      final idRefPattern = RegExp(
        r'''\bidref\s*=\s*(?:"([^"]*)"|'([^']*)')''',
        caseSensitive: false,
      );
      final linearPattern = RegExp(
        r'''\blinear\s*=\s*(?:"([^"]*)"|'([^']*)')''',
        caseSensitive: false,
      );
      final parsed = <_RawSpineRef>[];
      for (final match in itemRefPattern.allMatches(spineBody)) {
        final attrs = match.group(1) ?? '';
        final idMatch = idRefPattern.firstMatch(attrs);
        final idRef = (idMatch?.group(1) ?? idMatch?.group(2) ?? '').trim();
        final linearMatch = linearPattern.firstMatch(attrs);
        final linearValue =
            (linearMatch?.group(1) ?? linearMatch?.group(2) ?? '')
                .trim()
                .toLowerCase();
        parsed.add(
          _RawSpineRef(
            idRef: idRef,
            isLinear: linearValue != 'no',
          ),
        );
      }
      if (parsed.isNotEmpty) return parsed;
    }
  }

  // Fallback to epubx's spine list without trusting its inverted IsLinear flag.
  final schemaSpine = bookRef.Schema?.Package?.Spine?.Items ?? const [];
  return [
    for (final item in schemaSpine)
      _RawSpineRef(idRef: (item.IdRef ?? '').trim(), isLinear: true),
  ];
}

Future<String?> _readHtmlTextByHref(
  EpubBookRef bookRef,
  String href, {
  EpubImportWarningLogger? warn,
}) async {
  final decodedHref = _stripFragmentAndDecode(href);
  final normalizedTarget = normalizeEpubPath(decodedHref);
  if (normalizedTarget.isEmpty) return null;

  dynamic findMatchingRef(Map<String, dynamic>? map) {
    if (map == null || map.isEmpty) return null;
    if (map.containsKey(href)) return map[href];
    if (map.containsKey(decodedHref)) return map[decodedHref];
    for (final entry in map.entries) {
      if (normalizeEpubPath(entry.key) == normalizedTarget) {
        return entry.value;
      }
    }
    for (final entry in map.entries) {
      if (_pathsMatchExactOrSuffix(
        normalizeEpubPath(entry.key),
        normalizedTarget,
      )) {
        return entry.value;
      }
    }
    return null;
  }

  final ref = findMatchingRef(bookRef.Content?.Html) ??
      findMatchingRef(bookRef.Content?.AllFiles);
  if (ref != null) {
    try {
      final dynamic text = await ref.readContentAsText();
      if (text is String && text.isNotEmpty) return text;
    } catch (error) {
      // Fall through to normalized archive lookup with tolerant UTF-8 decode.
      warn?.call(
        'Direct EPUB HTML read failed for "$href" ($error); retrying via archive lookup.',
      );
    }
  }

  final archiveBytes = _readArchiveBytesByPath(bookRef, decodedHref) ??
      _readArchiveBytesByPath(bookRef, href);
  if (archiveBytes != null && archiveBytes.isNotEmpty) {
    return utf8.decode(archiveBytes, allowMalformed: true);
  }
  return null;
}

String? _findTocHref(EpubBookRef bookRef) {
  final package = bookRef.Schema?.Package;
  final manifest = package?.Manifest?.Items ?? const <EpubManifestItem>[];
  final tocId = package?.Spine?.TableOfContents?.trim();
  if (tocId != null && tocId.isNotEmpty) {
    final item = findManifestItem(manifest, tocId);
    if (item?.Href != null && item!.Href!.trim().isNotEmpty) {
      return item.Href!.trim();
    }
  }
  for (final item in manifest) {
    final props = (item.Properties ?? '')
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((token) => token.isNotEmpty);
    if (props.contains('nav') &&
        item.Href != null &&
        item.Href!.trim().isNotEmpty) {
      return item.Href!.trim();
    }
  }
  return null;
}

Future<List<_ResolvedSpineChapter>> _resolveSpineChapters(
  EpubBookRef bookRef,
  List<_RawSpineRef> spineRefs,
  List<EpubManifestItem> manifest,
  Map<String, String> styleSheets,
  EpubImportWarningLogger warn, {
  required bool includeNonLinear,
}) async {
  final resolved = <_ResolvedSpineChapter>[];

  for (var spineIndex = 0; spineIndex < spineRefs.length; spineIndex++) {
    final itemRef = spineRefs[spineIndex];
    final idRef = itemRef.idRef;
    if (!includeNonLinear && !itemRef.isLinear) {
      warn(
        'Skipping spine item #$spineIndex (idref="$idRef"): marked linear="no".',
      );
      continue;
    }
    if (idRef.isEmpty) {
      warn('Skipping spine item #$spineIndex: missing idref.');
      continue;
    }

    final manifestItem = findManifestItem(manifest, idRef);
    if (manifestItem == null) {
      warn(
        'Skipping spine item #$spineIndex (idref="$idRef"): no matching manifest item.',
      );
      continue;
    }

    final href = (manifestItem.Href ?? '').trim();
    if (href.isEmpty) {
      warn(
        'Skipping spine item #$spineIndex (idref="$idRef"): manifest item has empty href.',
      );
      continue;
    }

    final decodedHref = _stripFragmentAndDecode(href);
    final rawHtml = await _readHtmlTextByHref(bookRef, href, warn: warn);
    if (rawHtml == null) {
      warn(
        'Skipping spine item #$spineIndex (idref="$idRef", href="$href"): '
        'content file not found or unreadable in archive.',
      );
      continue;
    }
    if (rawHtml.trim().isEmpty) {
      warn(
        'Skipping spine item #$spineIndex (idref="$idRef", href="$href"): '
        'HTML content is empty.',
      );
      continue;
    }

    final parsed = parseReaderChapter(
      '',
      rawHtml,
      documentPath: decodedHref,
      styleSheets: styleSheets,
    );
    if (parsed.text.trim().isEmpty) {
      warn(
        'Skipping spine item #$spineIndex (idref="$idRef", href="$href"): '
        'contains no readable text.',
      );
      continue;
    }

    resolved.add(
      _ResolvedSpineChapter(
        spineIndex: spineIndex,
        idRef: idRef,
        href: href,
        decodedHref: decodedHref,
        normalizedPath: normalizeEpubPath(decodedHref),
        parsed: parsed,
      ),
    );
  }

  return resolved;
}

_ResolvedSpineChapter? _matchSpineChapter(
  List<_ResolvedSpineChapter> spineChapters,
  List<String> candidatePaths,
) {
  for (final candidate in candidatePaths) {
    final normalized = normalizeEpubPath(candidate);
    if (normalized.isEmpty) continue;
    for (final entry in spineChapters) {
      if (entry.normalizedPath == normalized) return entry;
    }
  }
  for (final candidate in candidatePaths) {
    final normalized = normalizeEpubPath(candidate);
    if (normalized.isEmpty) continue;
    for (final entry in spineChapters) {
      if (_pathsMatchExactOrSuffix(entry.normalizedPath, normalized)) {
        return entry;
      }
    }
  }
  return null;
}

Future<void> _collectNavigationEntries(
  EpubBookRef bookRef,
  List<EpubNavigationPoint> points,
  List<_ResolvedSpineChapter> spineChapters,
  String? tocHref,
  Map<String, String> styleSheets,
  List<_ResolvedTocEntry> output,
  EpubImportWarningLogger warn,
) async {
  for (final point in points) {
    final rawSrc = (point.Content?.Source ?? '').trim();
    final labels = point.NavigationLabels;
    final title =
        (labels != null && labels.isNotEmpty ? (labels.first.Text ?? '') : '')
            .trim();

    if (rawSrc.isEmpty) {
      warn('Skipping TOC entry "$title": missing content src.');
    } else {
      final decodedSrc = _stripFragmentAndDecode(rawSrc);
      final candidates = <String>[decodedSrc];
      if (tocHref != null && tocHref.isNotEmpty) {
        final resolvedRelative = epubResourcePath(tocHref, decodedSrc);
        if (resolvedRelative != null && resolvedRelative.isNotEmpty) {
          candidates.add(resolvedRelative);
        }
      }

      final spineMatch = _matchSpineChapter(spineChapters, candidates);
      if (spineMatch != null) {
        output.add(
          _ResolvedTocEntry(
            title: title,
            normalizedPath: spineMatch.normalizedPath,
            spineChapter: spineMatch,
          ),
        );
      } else {
        String? rawHtml;
        var matchedPath = decodedSrc;
        for (final candidate in candidates) {
          rawHtml = await _readHtmlTextByHref(bookRef, candidate, warn: warn);
          if (rawHtml != null && rawHtml.trim().isNotEmpty) {
            matchedPath = candidate;
            break;
          }
        }
        if (rawHtml != null && rawHtml.trim().isNotEmpty) {
          final parsed = parseReaderChapter(
            title,
            rawHtml,
            documentPath: matchedPath,
            styleSheets: styleSheets,
          );
          if (parsed.text.trim().isNotEmpty) {
            output.add(
              _ResolvedTocEntry(
                title: title,
                normalizedPath: normalizeEpubPath(matchedPath),
                standaloneChapter: parsed,
              ),
            );
          } else {
            warn(
              'Skipping TOC entry "$title" (src="$rawSrc"): target contains no readable text.',
            );
          }
        } else {
          warn(
            'Skipping unresolved TOC entry "$title" (src="$rawSrc"): target file not found or unreadable.',
          );
        }
      }
    }

    final children = point.ChildNavigationPoints;
    if (children != null && children.isNotEmpty) {
      await _collectNavigationEntries(
        bookRef,
        children,
        spineChapters,
        tocHref,
        styleSheets,
        output,
        warn,
      );
    }
  }
}

Future<List<ReaderChapter>> _loadBookChapters(
  EpubBookRef bookRef,
  Map<String, String> styleSheets,
  EpubImportWarningLogger warn,
) async {
  final package = bookRef.Schema?.Package;
  final manifest = package?.Manifest?.Items ?? const <EpubManifestItem>[];
  final spineRefs = _readSpineRefs(bookRef);

  var spineChapters = await _resolveSpineChapters(
    bookRef,
    spineRefs,
    manifest,
    styleSheets,
    warn,
    includeNonLinear: false,
  );
  if (spineChapters.isEmpty && spineRefs.any((ref) => !ref.isLinear)) {
    warn(
      'No linear spine chapters were readable; retrying with linear="no" spine items included.',
    );
    spineChapters = await _resolveSpineChapters(
      bookRef,
      spineRefs,
      manifest,
      styleSheets,
      warn,
      includeNonLinear: true,
    );
  }

  final navPoints = bookRef.Schema?.Navigation?.NavMap?.Points ?? const [];
  final tocEntries = <_ResolvedTocEntry>[];
  if (navPoints.isNotEmpty) {
    final tocHref = _findTocHref(bookRef);
    try {
      await _collectNavigationEntries(
        bookRef,
        navPoints,
        spineChapters,
        tocHref,
        styleSheets,
        tocEntries,
        warn,
      );
    } catch (error) {
      warn(
        'EPUB navigation chapter lookup failed ($error); falling back to spine.',
      );
      tocEntries.clear();
    }
  }

  if (tocEntries.isEmpty) {
    if (navPoints.isNotEmpty) {
      warn(
        'EPUB navigation chapter lookup produced no readable chapters; falling back to spine.',
      );
    }
    return [
      for (var i = 0; i < spineChapters.length; i++)
        spineChapters[i].withTitle('Section ${i + 1}'),
    ];
  }

  final output = <ReaderChapter>[];
  final referencedSpineIndices = <int>{
    for (final entry in tocEntries)
      if (entry.spineChapter != null) entry.spineChapter!.spineIndex,
  };
  final emittedSpineIndices = <int>{};
  final emittedStandalonePaths = <String>{};

  void emitSpineEntry(_ResolvedSpineChapter entry, {String? title}) {
    final resolvedTitle =
        (title != null && title.isNotEmpty) ? title : 'Section ${output.length + 1}';
    output.add(entry.withTitle(resolvedTitle));
    emittedSpineIndices.add(entry.spineIndex);
  }

  if (referencedSpineIndices.isEmpty) {
    for (final entry in tocEntries) {
      final chapter = entry.standaloneChapter;
      if (chapter == null) continue;
      final resolvedTitle =
          entry.title.isNotEmpty ? entry.title : 'Section ${output.length + 1}';
      output.add(
        ReaderChapter(
          resolvedTitle,
          chapter.text,
          chapter.ranges,
          narrationSeparators: chapter.narrationSeparators,
        ),
      );
      emittedStandalonePaths.add(entry.normalizedPath);
    }
    for (final spineEntry in spineChapters) {
      if (emittedStandalonePaths.contains(spineEntry.normalizedPath)) continue;
      warn(
        'Appending unreferenced spine item "${spineEntry.idRef}" '
        '("${spineEntry.href}") not listed in TOC.',
      );
      emitSpineEntry(spineEntry);
    }
    return output;
  }

  var firstReferencedSpineIndex = referencedSpineIndices.first;
  for (final idx in referencedSpineIndices) {
    if (idx < firstReferencedSpineIndex) firstReferencedSpineIndex = idx;
  }

  // Keep short unreferenced front matter (e.g., title/copyright page before
  // Chapter 1) out of index 0 so existing chapter indices stay stable, while
  // still rescuing substantial leading book content if the TOC starts late.
  final unreferencedBefore = [
    for (final entry in spineChapters)
      if (entry.spineIndex < firstReferencedSpineIndex &&
          !referencedSpineIndices.contains(entry.spineIndex))
        entry,
  ];
  if (unreferencedBefore.isNotEmpty) {
    final leadingChars = unreferencedBefore.fold<int>(
      0,
      (sum, entry) => sum + entry.parsed.text.length,
    );
    final referencedChars = spineChapters
        .where((entry) => referencedSpineIndices.contains(entry.spineIndex))
        .fold<int>(0, (sum, entry) => sum + entry.parsed.text.length);
    if (leadingChars >= 10000 || leadingChars > referencedChars) {
      for (final entry in unreferencedBefore) {
        warn(
          'Including unreferenced leading spine item "${entry.idRef}" '
          '("${entry.href}") before first TOC entry.',
        );
        emitSpineEntry(entry);
      }
    }
  }

  var nextSpineCursor = firstReferencedSpineIndex;
  for (final tocEntry in tocEntries) {
    final spineEntry = tocEntry.spineChapter;
    if (spineEntry != null) {
      for (final candidate in spineChapters) {
        if (candidate.spineIndex < nextSpineCursor) continue;
        if (candidate.spineIndex >= spineEntry.spineIndex) break;
        if (referencedSpineIndices.contains(candidate.spineIndex) ||
            emittedSpineIndices.contains(candidate.spineIndex)) {
          continue;
        }
        warn(
          'Including unreferenced spine item "${candidate.idRef}" '
          '("${candidate.href}") between TOC entries.',
        );
        emitSpineEntry(candidate);
      }
      emitSpineEntry(spineEntry, title: tocEntry.title);
      if (spineEntry.spineIndex + 1 > nextSpineCursor) {
        nextSpineCursor = spineEntry.spineIndex + 1;
      }
    } else if (tocEntry.standaloneChapter != null) {
      final chapter = tocEntry.standaloneChapter!;
      final resolvedTitle = tocEntry.title.isNotEmpty
          ? tocEntry.title
          : 'Section ${output.length + 1}';
      output.add(
        ReaderChapter(
          resolvedTitle,
          chapter.text,
          chapter.ranges,
          narrationSeparators: chapter.narrationSeparators,
        ),
      );
      emittedStandalonePaths.add(tocEntry.normalizedPath);
    }
  }

  // Append any remaining readable spine items (e.g., part2.xhtml..part12.xhtml
  // when the TOC only referenced part1.xhtml) in spine order.
  for (final spineEntry in spineChapters) {
    if (spineEntry.spineIndex < firstReferencedSpineIndex) continue;
    if (emittedSpineIndices.contains(spineEntry.spineIndex)) continue;
    warn(
      'Appending unreferenced spine item "${spineEntry.idRef}" '
      '("${spineEntry.href}") not listed in TOC.',
    );
    emitSpineEntry(spineEntry);
  }

  return output;
}

Future<Uint8List?> _resolveCoverBytes(
  EpubBookRef bookRef,
  EpubImportWarningLogger warn,
) async {
  try {
    final manifestItems =
        bookRef.Schema?.Package?.Manifest?.Items ?? const <EpubManifestItem>[];
    final metaItems = bookRef.Schema?.Package?.Metadata?.MetaItems ?? const [];

    // 1. Resolve EPUB 2 <meta name="cover" content="..."/> safely.
    for (final meta in metaItems) {
      if ((meta.Name ?? '').trim().toLowerCase() != 'cover') continue;
      final coverRef = (meta.Content ?? '').trim();
      if (coverRef.isEmpty) {
        warn('EPUB cover metadata is empty; attempting fallback cover.');
        break;
      }

      final resolved = await _resolveCoverReference(
        bookRef,
        manifestItems,
        coverRef,
        warn,
      );
      if (resolved != null) return resolved;

      warn(
        'EPUB cover reference "$coverRef" could not be resolved; '
        'continuing without metadata cover.',
      );
      break;
    }

    // 2. Resolve EPUB 3 manifest item with properties="cover-image".
    for (final item in manifestItems) {
      final props = (item.Properties ?? '')
          .toLowerCase()
          .split(RegExp(r'\s+'))
          .where((token) => token.isNotEmpty);
      if (!props.contains('cover-image')) continue;
      final href = item.Href;
      if (href == null || href.trim().isEmpty) continue;
      final bytes = await _readImageBytesByHref(bookRef, href);
      if (bytes != null) return bytes;
      warn(
        'EPUB cover-image item "${item.Id ?? href}" could not be read; '
        'attempting fallback cover.',
      );
    }

    // 3. Fallback heuristic: look for an image file whose path contains "cover".
    final images = bookRef.Content?.Images;
    if (images != null && images.isNotEmpty) {
      final entries = images.entries.toList()
        ..sort((a, b) {
          final ac = a.key.toLowerCase().contains('cover') ? 0 : 1;
          final bc = b.key.toLowerCase().contains('cover') ? 0 : 1;
          return ac.compareTo(bc);
        });
      for (final entry in entries) {
        if (!entry.key.toLowerCase().contains('cover')) continue;
        final bytes = await _readByteRefSafely(entry.value) ??
            _readArchiveBytesByPath(bookRef, entry.key);
        if (bytes != null) return bytes;
      }
    }
  } catch (error) {
    warn('Unexpected error while resolving EPUB cover: $error');
  }
  return null;
}

Future<Uint8List?> _resolveCoverReference(
  EpubBookRef bookRef,
  List<EpubManifestItem> manifestItems,
  String coverRef,
  EpubImportWarningLogger warn,
) async {
  final manifestItem = findManifestItem(manifestItems, coverRef);
  if (manifestItem != null) {
    final href = manifestItem.Href;
    if (href != null && href.trim().isNotEmpty) {
      if (_isImageManifestItem(manifestItem)) {
        final bytes = await _readImageBytesByHref(bookRef, href);
        if (bytes != null) return bytes;
      } else if (_isHtmlManifestItem(manifestItem)) {
        final embeddedCover = await _resolveImageFromCoverHtml(
          bookRef,
          manifestItems,
          href,
        );
        if (embeddedCover != null) return embeddedCover;
      }
    }
  }

  // If the reference wasn't in the manifest (or manifest lookup failed), try
  // matching directly against Content.Images or image entries in the archive.
  final directImage = await _readImageBytesByHref(
    bookRef,
    coverRef,
    requireImageExtensionForArchive: true,
  );
  if (directImage != null) return directImage;

  return null;
}

Future<Uint8List?> _resolveImageFromCoverHtml(
  EpubBookRef bookRef,
  List<EpubManifestItem> manifestItems,
  String htmlHref,
) async {
  String? html;
  final htmlFiles = bookRef.Content?.Html;
  final normalizedHtml = normalizeEpubPath(htmlHref);
  if (htmlFiles != null) {
    final ref = htmlFiles[htmlHref] ??
        htmlFiles.entries
            .where((entry) =>
                _pathsMatchExactOrSuffix(normalizeEpubPath(entry.key), normalizedHtml))
            .map((entry) => entry.value)
            .firstOrNull;
    if (ref != null) {
      try {
        html = await ref.readContentAsText();
      } catch (_) {
        html = null;
      }
    }
  }
  if (html == null) {
    final archiveBytes = _readArchiveBytesByPath(bookRef, htmlHref);
    if (archiveBytes != null) {
      html = utf8.decode(archiveBytes, allowMalformed: true);
    }
  }
  if (html == null || html.isEmpty) return null;

  final srcPattern = RegExp(
    r'''<(?:img|image)\b[^>]*(?:\bsrc|\bxlink:href|\bhref)\s*=\s*["']([^"']+)["']''',
    caseSensitive: false,
  );
  final match = srcPattern.firstMatch(html);
  final imageHref = match?.group(1);
  if (imageHref == null || imageHref.trim().isEmpty) return null;

  final resolvedPath = epubResourcePath(htmlHref, imageHref) ?? imageHref;
  final imageItem = findManifestItem(manifestItems, resolvedPath);
  if (imageItem != null &&
      imageItem.Href != null &&
      _isImageManifestItem(imageItem)) {
    final bytes = await _readImageBytesByHref(bookRef, imageItem.Href!);
    if (bytes != null) return bytes;
  }
  return _readImageBytesByHref(
    bookRef,
    resolvedPath,
    requireImageExtensionForArchive: true,
  );
}

Future<Uint8List?> _readImageBytesByHref(
  EpubBookRef bookRef,
  String href, {
  bool requireImageExtensionForArchive = false,
}) async {
  final normalizedTarget = normalizeEpubPath(href);
  if (normalizedTarget.isEmpty) return null;

  final images = bookRef.Content?.Images;
  if (images != null && images.isNotEmpty) {
    final exactRef = images[href];
    if (exactRef != null) {
      final bytes = await _readByteRefSafely(exactRef);
      if (bytes != null) return bytes;
    }

    for (final entry in images.entries) {
      if (normalizeEpubPath(entry.key) == normalizedTarget) {
        final bytes = await _readByteRefSafely(entry.value);
        if (bytes != null) return bytes;
      }
    }

    for (final entry in images.entries) {
      if (_pathsMatchExactOrSuffix(
        normalizeEpubPath(entry.key),
        normalizedTarget,
      )) {
        final bytes = await _readByteRefSafely(entry.value);
        if (bytes != null) return bytes;
      }
    }
  }

  // Some EPUBs declare images with non-standard MIME types (e.g. image/jpg)
  // that epubx places in AllFiles rather than Images.
  final allFiles = bookRef.Content?.AllFiles;
  if (allFiles != null && allFiles.isNotEmpty) {
    final exactRef = allFiles[href];
    if (exactRef != null &&
        (!requireImageExtensionForArchive || _hasImageExtension(href))) {
      final bytes = await _readByteRefSafely(exactRef);
      if (bytes != null) return bytes;
    }

    for (final entry in allFiles.entries) {
      if (requireImageExtensionForArchive && !_hasImageExtension(entry.key)) {
        continue;
      }
      if (_pathsMatchExactOrSuffix(
        normalizeEpubPath(entry.key),
        normalizedTarget,
      )) {
        final bytes = await _readByteRefSafely(entry.value);
        if (bytes != null) return bytes;
      }
    }
  }

  if (requireImageExtensionForArchive && !_hasImageExtension(href)) {
    return null;
  }
  return _readArchiveBytesByPath(bookRef, href);
}

Future<Uint8List?> _readByteRefSafely(dynamic contentFileRef) async {
  try {
    final dynamic data = await contentFileRef.readContentAsBytes();
    if (data is List<int> && data.isNotEmpty) {
      return Uint8List.fromList(data);
    }
  } catch (_) {
    // Missing or unreadable image/file must not abort EPUB import.
  }
  return null;
}

Uint8List? _readArchiveBytesByPath(EpubBookRef bookRef, String href) {
  final archive = bookRef.EpubArchive();
  if (archive == null) return null;

  final contentDir = bookRef.Schema?.ContentDirectoryPath ?? '';
  final combined = contentDir.isEmpty ? href : '$contentDir/$href';
  final normalizedCombined = normalizeEpubPath(combined);
  final normalizedHref = normalizeEpubPath(href);

  dynamic suffixMatch;
  for (final file in archive.files) {
    final name = file.name;
    final normalizedName = normalizeEpubPath(name);
    if (normalizedName == normalizedCombined || normalizedName == normalizedHref) {
      final dynamic content = file.content;
      if (content is List<int> && content.isNotEmpty) {
        return Uint8List.fromList(content);
      }
    } else if (suffixMatch == null &&
        (_pathsMatchExactOrSuffix(normalizedName, normalizedCombined) ||
            _pathsMatchExactOrSuffix(normalizedName, normalizedHref))) {
      suffixMatch = file;
    }
  }
  if (suffixMatch != null) {
    final dynamic content = suffixMatch.content;
    if (content is List<int> && content.isNotEmpty) {
      return Uint8List.fromList(content);
    }
  }
  return null;
}

// ---------------------------------------------------------------------------
// Minimal in-memory OPF manifest repair for EPUBs whose image/cover <item>
// entries omit required `id` (or `media-type`) attributes, which would
// otherwise make epubx's PackageReader.readManifest throw inside openBook().
// ---------------------------------------------------------------------------

List<int>? _repairMissingImageManifestAttributes(
  List<int> zipBytes,
  EpubImportWarningLogger warn,
) {
  final entries = _readZipEntries(zipBytes);
  if (entries == null || entries.isEmpty) return null;

  final containerEntry = entries
      .where((e) => normalizeEpubPath(e.name) == 'meta-inf/container.xml')
      .firstOrNull;
  if (containerEntry == null) return null;

  final containerBytes = _decompressZipEntry(containerEntry);
  if (containerBytes == null) return null;
  final containerXml = utf8.decode(containerBytes, allowMalformed: true);
  final rootFileMatch = RegExp(
    r'''<rootfile\b[^>]*\bfull-path\s*=\s*["']([^"']+)["']''',
    caseSensitive: false,
  ).firstMatch(containerXml);
  final opfPath = rootFileMatch?.group(1);
  if (opfPath == null || opfPath.trim().isEmpty) return null;

  final normalizedOpf = normalizeEpubPath(opfPath);
  final opfIndex = entries.indexWhere(
    (e) => normalizeEpubPath(e.name) == normalizedOpf,
  );
  if (opfIndex == -1) return null;

  final opfBytes = _decompressZipEntry(entries[opfIndex]);
  if (opfBytes == null) return null;
  final opfXml = utf8.decode(opfBytes, allowMalformed: true);

  final manifestPattern = RegExp(
    r'(<(?:[A-Za-z0-9_.-]+:)?manifest\b[^>]*>)([\s\S]*?)(</(?:[A-Za-z0-9_.-]+:)?manifest>)',
    caseSensitive: false,
  );
  final manifestMatch = manifestPattern.firstMatch(opfXml);
  if (manifestMatch == null) return null;

  final manifestBody = manifestMatch.group(2)!;
  final existingIds = <String>{};
  final idAttrPattern = RegExp(
    r'''\bid\s*=\s*(?:"([^"]*)"|'([^']*)')''',
    caseSensitive: false,
  );
  final hrefAttrPattern = RegExp(
    r'''\bhref\s*=\s*(?:"([^"]*)"|'([^']*)')''',
    caseSensitive: false,
  );
  final mediaTypeAttrPattern = RegExp(
    r'''\bmedia-type\s*=\s*(?:"([^"]*)"|'([^']*)')''',
    caseSensitive: false,
  );
  final propertiesAttrPattern = RegExp(
    r'''\bproperties\s*=\s*(?:"([^"]*)"|'([^']*)')''',
    caseSensitive: false,
  );

  for (final match in idAttrPattern.allMatches(manifestBody)) {
    final value = (match.group(1) ?? match.group(2) ?? '').trim();
    if (value.isNotEmpty) existingIds.add(value.toLowerCase());
  }

  var modified = false;
  var syntheticCounter = 0;

  String nextSyntheticId() {
    while (true) {
      final candidate = 'dogreader_manifest_item_${syntheticCounter++}';
      if (existingIds.add(candidate)) return candidate;
    }
  }

  final itemPattern = RegExp(
    r'(<(?:[A-Za-z0-9_.-]+:)?item\b)([^>]*?)(?:/>|>\s*</(?:[A-Za-z0-9_.-]+:)?item>|>)',
    caseSensitive: false,
  );
  final repairedBody = manifestBody.replaceAllMapped(itemPattern, (match) {
    final fullTag = match.group(0)!;
    final tagPrefix = match.group(1)!;
    var attrs = match.group(2)!;
    final tagSuffix = fullTag.substring(tagPrefix.length + attrs.length);

    final idMatch = idAttrPattern.firstMatch(attrs);
    final idValue = (idMatch?.group(1) ?? idMatch?.group(2) ?? '').trim();
    final hrefMatch = hrefAttrPattern.firstMatch(attrs);
    final hrefValue = (hrefMatch?.group(1) ?? hrefMatch?.group(2) ?? '').trim();
    final mediaMatch = mediaTypeAttrPattern.firstMatch(attrs);
    final mediaValue =
        (mediaMatch?.group(1) ?? mediaMatch?.group(2) ?? '').trim();
    final propsMatch = propertiesAttrPattern.firstMatch(attrs);
    final propsValue =
        (propsMatch?.group(1) ?? propsMatch?.group(2) ?? '').trim().toLowerCase();

    if (hrefValue.isEmpty) {
      warn(
        'Skipping invalid EPUB manifest item (id="${idValue.isEmpty ? '(missing)' : idValue}"): '
        'missing href attribute.',
      );
      modified = true;
      return '';
    }

    final isImageOrCover = mediaValue.toLowerCase().startsWith('image/') ||
        _hasImageExtension(hrefValue) ||
        propsValue.split(RegExp(r'\s+')).contains('cover-image');

    var itemChanged = false;
    if (idValue.isEmpty) {
      final syntheticId = nextSyntheticId();
      if (idMatch != null) {
        attrs = attrs.replaceRange(
          idMatch.start,
          idMatch.end,
          'id="$syntheticId"',
        );
      } else {
        attrs = ' id="$syntheticId"$attrs';
      }
      warn(
        'EPUB manifest ${isImageOrCover ? 'image ' : ''}item "$hrefValue" '
        'was missing an id; assigned fallback id "$syntheticId".',
      );
      itemChanged = true;
    }

    if (mediaValue.isEmpty) {
      final inferred = _inferMediaType(hrefValue);
      if (inferred != null) {
        final currentMediaMatch = mediaTypeAttrPattern.firstMatch(attrs);
        if (currentMediaMatch != null) {
          attrs = attrs.replaceRange(
            currentMediaMatch.start,
            currentMediaMatch.end,
            'media-type="$inferred"',
          );
        } else {
          attrs = '$attrs media-type="$inferred"';
        }
        warn(
          'EPUB manifest item "$hrefValue" (id="${idValue.isEmpty ? '(synthetic)' : idValue}") '
          'was missing media-type; assigned "$inferred".',
        );
        itemChanged = true;
      }
    }

    if (!itemChanged) return fullTag;
    modified = true;
    return '$tagPrefix$attrs$tagSuffix';
  });

  if (!modified) return null;

  final repairedOpfXml = opfXml.replaceRange(
    manifestMatch.start,
    manifestMatch.end,
    '${manifestMatch.group(1)}$repairedBody${manifestMatch.group(3)}',
  );
  final repairedOpfBytes = Uint8List.fromList(utf8.encode(repairedOpfXml));

  final updatedEntries = List<_RawZipEntry>.of(entries);
  updatedEntries[opfIndex] = _RawZipEntry(
    name: entries[opfIndex].name,
    compressionMethod: 0,
    crc32: _crc32(repairedOpfBytes),
    compressedData: repairedOpfBytes,
    uncompressedSize: repairedOpfBytes.length,
  );
  return _writeZipEntries(updatedEntries);
}

class _RawZipEntry {
  final String name;
  final int compressionMethod;
  final int crc32;
  final Uint8List compressedData;
  final int uncompressedSize;

  const _RawZipEntry({
    required this.name,
    required this.compressionMethod,
    required this.crc32,
    required this.compressedData,
    required this.uncompressedSize,
  });
}

List<_RawZipEntry>? _readZipEntries(List<int> rawBytes) {
  final data = rawBytes is Uint8List ? rawBytes : Uint8List.fromList(rawBytes);
  if (data.length < 22) return null;
  final view = ByteData.sublistView(data);

  var eocdOffset = -1;
  final minOffset = data.length > 65557 ? data.length - 65557 : 0;
  for (var i = data.length - 22; i >= minOffset; i--) {
    if (view.getUint32(i, Endian.little) == 0x06054b50) {
      eocdOffset = i;
      break;
    }
  }
  if (eocdOffset == -1) return null;

  final entryCount = view.getUint16(eocdOffset + 10, Endian.little);
  final cdOffset = view.getUint32(eocdOffset + 16, Endian.little);
  if (cdOffset >= data.length) return null;

  final entries = <_RawZipEntry>[];
  var cursor = cdOffset;
  for (var i = 0; i < entryCount; i++) {
    if (cursor + 46 > data.length) return null;
    if (view.getUint32(cursor, Endian.little) != 0x02014b50) return null;

    final method = view.getUint16(cursor + 10, Endian.little);
    final crc = view.getUint32(cursor + 16, Endian.little);
    final compressedSize = view.getUint32(cursor + 20, Endian.little);
    final uncompressedSize = view.getUint32(cursor + 24, Endian.little);
    final nameLen = view.getUint16(cursor + 28, Endian.little);
    final extraLen = view.getUint16(cursor + 30, Endian.little);
    final commentLen = view.getUint16(cursor + 32, Endian.little);
    final localOffset = view.getUint32(cursor + 42, Endian.little);

    if (cursor + 46 + nameLen > data.length) return null;
    final name = utf8.decode(
      data.sublist(cursor + 46, cursor + 46 + nameLen),
      allowMalformed: true,
    );

    if (localOffset + 30 > data.length) return null;
    if (view.getUint32(localOffset, Endian.little) != 0x04034b50) return null;
    final localNameLen = view.getUint16(localOffset + 26, Endian.little);
    final localExtraLen = view.getUint16(localOffset + 28, Endian.little);
    final dataStart = localOffset + 30 + localNameLen + localExtraLen;
    if (dataStart + compressedSize > data.length) return null;

    entries.add(
      _RawZipEntry(
        name: name,
        compressionMethod: method,
        crc32: crc,
        compressedData: Uint8List.sublistView(
          data,
          dataStart,
          dataStart + compressedSize,
        ),
        uncompressedSize: uncompressedSize,
      ),
    );
    cursor += 46 + nameLen + extraLen + commentLen;
  }
  return entries;
}

List<int>? _decompressZipEntry(_RawZipEntry entry) {
  if (entry.compressionMethod == 0) return entry.compressedData;
  if (entry.compressionMethod == 8) {
    try {
      return ZLibDecoder(raw: true).convert(entry.compressedData);
    } catch (_) {
      return null;
    }
  }
  return null;
}

Uint8List _writeZipEntries(List<_RawZipEntry> entries) {
  final out = BytesBuilder(copy: false);
  final centralDirectory = BytesBuilder(copy: false);
  var offset = 0;

  void addUint16(BytesBuilder b, int value) {
    b.addByte(value & 0xff);
    b.addByte((value >> 8) & 0xff);
  }

  void addUint32(BytesBuilder b, int value) {
    b.addByte(value & 0xff);
    b.addByte((value >> 8) & 0xff);
    b.addByte((value >> 16) & 0xff);
    b.addByte((value >> 24) & 0xff);
  }

  for (final entry in entries) {
    final nameBytes = utf8.encode(entry.name);
    final localOffset = offset;

    // Local file header.
    addUint32(out, 0x04034b50);
    addUint16(out, 20); // version needed
    addUint16(out, 0x0800); // UTF-8 filename flag
    addUint16(out, entry.compressionMethod);
    addUint16(out, 0); // mod time
    addUint16(out, 0); // mod date
    addUint32(out, entry.crc32);
    addUint32(out, entry.compressedData.length);
    addUint32(out, entry.uncompressedSize);
    addUint16(out, nameBytes.length);
    addUint16(out, 0); // extra len
    out.add(nameBytes);
    out.add(entry.compressedData);
    offset += 30 + nameBytes.length + entry.compressedData.length;

    // Central directory header.
    addUint32(centralDirectory, 0x02014b50);
    addUint16(centralDirectory, 20); // version made by
    addUint16(centralDirectory, 20); // version needed
    addUint16(centralDirectory, 0x0800); // UTF-8 filename flag
    addUint16(centralDirectory, entry.compressionMethod);
    addUint16(centralDirectory, 0); // mod time
    addUint16(centralDirectory, 0); // mod date
    addUint32(centralDirectory, entry.crc32);
    addUint32(centralDirectory, entry.compressedData.length);
    addUint32(centralDirectory, entry.uncompressedSize);
    addUint16(centralDirectory, nameBytes.length);
    addUint16(centralDirectory, 0); // extra len
    addUint16(centralDirectory, 0); // comment len
    addUint16(centralDirectory, 0); // disk number
    addUint16(centralDirectory, 0); // internal attrs
    addUint32(centralDirectory, 0); // external attrs
    addUint32(centralDirectory, localOffset);
    centralDirectory.add(nameBytes);
  }

  final cdBytes = centralDirectory.toBytes();
  final cdOffset = offset;
  out.add(cdBytes);

  // End of central directory record.
  addUint32(out, 0x06054b50);
  addUint16(out, 0); // disk number
  addUint16(out, 0); // cd start disk
  addUint16(out, entries.length);
  addUint16(out, entries.length);
  addUint32(out, cdBytes.length);
  addUint32(out, cdOffset);
  addUint16(out, 0); // comment len

  return out.toBytes();
}

int _crc32(List<int> bytes) {
  var crc = 0xffffffff;
  for (final byte in bytes) {
    crc ^= byte;
    for (var i = 0; i < 8; i++) {
      if ((crc & 1) != 0) {
        crc = (crc >>> 1) ^ 0xedb88320;
      } else {
        crc = crc >>> 1;
      }
    }
  }
  return (crc ^ 0xffffffff) & 0xffffffff;
}
