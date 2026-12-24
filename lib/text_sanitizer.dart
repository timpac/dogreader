import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'reader_content.dart';

/// Built-in OCR text cleanup switches, configurable globally and optionally
/// overridden per book.
class OcrSanitizerToggles {
  final bool fixSplitHyphens;
  final bool fixOcrOneToI;
  final bool normalizeWhitespace;
  final bool fixOcrPunctuation;

  const OcrSanitizerToggles({
    this.fixSplitHyphens = false,
    this.fixOcrOneToI = false,
    this.normalizeWhitespace = false,
    this.fixOcrPunctuation = false,
  });

  bool get anyEnabled =>
      fixSplitHyphens ||
      fixOcrOneToI ||
      normalizeWhitespace ||
      fixOcrPunctuation;

  OcrSanitizerToggles copyWith({
    bool? fixSplitHyphens,
    bool? fixOcrOneToI,
    bool? normalizeWhitespace,
    bool? fixOcrPunctuation,
  }) => OcrSanitizerToggles(
    fixSplitHyphens: fixSplitHyphens ?? this.fixSplitHyphens,
    fixOcrOneToI: fixOcrOneToI ?? this.fixOcrOneToI,
    normalizeWhitespace: normalizeWhitespace ?? this.normalizeWhitespace,
    fixOcrPunctuation: fixOcrPunctuation ?? this.fixOcrPunctuation,
  );

  factory OcrSanitizerToggles.fromJson(Map<String, dynamic> data) =>
      OcrSanitizerToggles(
        fixSplitHyphens: data['fixSplitHyphens'] == true,
        fixOcrOneToI: data['fixOcrOneToI'] == true,
        normalizeWhitespace: data['normalizeWhitespace'] == true,
        fixOcrPunctuation: data['fixOcrPunctuation'] == true,
      );

  Map<String, dynamic> toJson() => {
    'fixSplitHyphens': fixSplitHyphens,
    'fixOcrOneToI': fixOcrOneToI,
    'normalizeWhitespace': normalizeWhitespace,
    'fixOcrPunctuation': fixOcrPunctuation,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is OcrSanitizerToggles &&
          fixSplitHyphens == other.fixSplitHyphens &&
          fixOcrOneToI == other.fixOcrOneToI &&
          normalizeWhitespace == other.normalizeWhitespace &&
          fixOcrPunctuation == other.fixOcrPunctuation;

  @override
  int get hashCode => Object.hash(
    fixSplitHyphens,
    fixOcrOneToI,
    normalizeWhitespace,
    fixOcrPunctuation,
  );
}

/// User-defined regex replacement rule applied to extracted chapter text after
/// HTML parsing and before the pronunciation dictionary and TTS engine.
class RegexCleanupRule {
  final String id;
  final String name;
  final String pattern;
  final String replacement;
  final bool isEnabled;
  final bool ignoreCase;
  final String? bookId;

  const RegexCleanupRule({
    required this.id,
    required this.name,
    required this.pattern,
    required this.replacement,
    this.isEnabled = true,
    this.ignoreCase = false,
    this.bookId,
  });

  /// Returns an error message if [pattern] is empty or invalid regex, or `null`
  /// when valid.
  static String? validatePattern(String pattern, {bool ignoreCase = false}) {
    if (pattern.isEmpty) return 'Pattern cannot be empty.';
    try {
      RegExp(pattern, caseSensitive: !ignoreCase, multiLine: true);
      return null;
    } on FormatException catch (error) {
      return 'Invalid regex: ${error.message}';
    } catch (error) {
      return 'Invalid regex: $error';
    }
  }

  RegexCleanupRule copyWith({
    String? id,
    String? name,
    String? pattern,
    String? replacement,
    bool? isEnabled,
    bool? ignoreCase,
    String? bookId,
    bool clearBookId = false,
  }) => RegexCleanupRule(
    id: id ?? this.id,
    name: name ?? this.name,
    pattern: pattern ?? this.pattern,
    replacement: replacement ?? this.replacement,
    isEnabled: isEnabled ?? this.isEnabled,
    ignoreCase: ignoreCase ?? this.ignoreCase,
    bookId: clearBookId ? null : (bookId ?? this.bookId),
  );

  factory RegexCleanupRule.fromJson(Map<String, dynamic> data) =>
      RegexCleanupRule(
        id: (data['id'] as String? ?? '').trim(),
        name: (data['name'] as String? ?? '').trim(),
        pattern: data['pattern'] as String? ?? '',
        replacement: data['replacement'] as String? ?? '',
        isEnabled: data['isEnabled'] != false,
        ignoreCase: data['ignoreCase'] == true,
        bookId: data['bookId'] is String && (data['bookId'] as String).isNotEmpty
            ? data['bookId'] as String
            : null,
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'pattern': pattern,
    'replacement': replacement,
    'isEnabled': isEnabled,
    'ignoreCase': ignoreCase,
    if (bookId != null) 'bookId': bookId,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is RegexCleanupRule &&
          id == other.id &&
          name == other.name &&
          pattern == other.pattern &&
          replacement == other.replacement &&
          isEnabled == other.isEnabled &&
          ignoreCase == other.ignoreCase &&
          bookId == other.bookId;

  @override
  int get hashCode =>
      Object.hash(id, name, pattern, replacement, isEnabled, ignoreCase, bookId);
}

class _TextEdit {
  final int oldStart;
  final int oldEnd;
  final int newStart;
  final int newEnd;
  const _TextEdit(this.oldStart, this.oldEnd, this.newStart, this.newEnd);
}

class _TrackedChapterText {
  String text;
  List<StyledRange> ranges;
  List<StyledRange> separators;

  _TrackedChapterText(this.text, this.ranges, this.separators);

  void apply(RegExp pattern, String Function(Match match) replacer) {
    final matches = pattern.allMatches(text);
    final iterator = matches.iterator;
    if (!iterator.moveNext()) return;

    final out = StringBuffer();
    final edits = <_TextEdit>[];
    var cursor = 0;

    do {
      final match = iterator.current;
      if (match.start < cursor) continue;
      final replacement = replacer(match);
      out.write(text.substring(cursor, match.start));
      final newStart = out.length;
      out.write(replacement);
      final newEnd = out.length;
      if (replacement != match.group(0)) {
        edits.add(_TextEdit(match.start, match.end, newStart, newEnd));
      }
      cursor = match.end;
    } while (iterator.moveNext());

    if (edits.isEmpty) return;
    out.write(text.substring(cursor));
    final nextText = out.toString();

    if (ranges.isNotEmpty) {
      ranges = _remapRanges(ranges, edits, nextText.length);
    }
    if (separators.isNotEmpty) {
      separators = _remapRanges(separators, edits, nextText.length);
    }
    text = nextText;
  }

  static List<StyledRange> _remapRanges(
    List<StyledRange> input,
    List<_TextEdit> edits,
    int newLength,
  ) {
    final remapped = <StyledRange>[];
    for (final range in input) {
      final start = _mapOffset(range.start, edits, isEnd: false)
          .clamp(0, newLength);
      final end = _mapOffset(range.end, edits, isEnd: true)
          .clamp(start, newLength);
      if (end > start) {
        remapped.add(
          StyledRange(
            start,
            end,
            italic: range.italic,
            bold: range.bold,
            heading: range.heading,
          ),
        );
      }
    }
    return remapped;
  }

  static int _mapOffset(int pos, List<_TextEdit> edits, {required bool isEnd}) {
    var delta = 0;
    for (final edit in edits) {
      if (pos < edit.oldStart) return pos + delta;
      if (pos == edit.oldStart) return edit.newStart;
      if (pos < edit.oldEnd) {
        return isEnd ? edit.newEnd : edit.newStart;
      }
      if (pos == edit.oldEnd) return edit.newEnd;
      delta = edit.newEnd - edit.oldEnd;
    }
    return pos + delta;
  }
}

/// Resolved, immutable sanitizer configuration for a chapter or preview.
class TextSanitizerConfig {
  final OcrSanitizerToggles toggles;
  final List<RegexCleanupRule> rules;
  final int version;

  const TextSanitizerConfig({
    this.toggles = const OcrSanitizerToggles(),
    this.rules = const [],
    this.version = 1,
  });

  bool get isNoOp =>
      !toggles.anyEnabled &&
      !rules.any((rule) => rule.isEnabled && rule.pattern.isNotEmpty);

  factory TextSanitizerConfig.fromJson(Map<String, dynamic> data) =>
      TextSanitizerConfig(
        version: data['version'] as int? ?? 1,
        toggles: data['toggles'] is Map
            ? OcrSanitizerToggles.fromJson(
                Map<String, dynamic>.from(data['toggles'] as Map),
              )
            : const OcrSanitizerToggles(),
        rules: (data['rules'] as List? ?? const [])
            .whereType<Map>()
            .map((r) => RegexCleanupRule.fromJson(Map<String, dynamic>.from(r)))
            .toList(),
      );

  Map<String, dynamic> toJson() => {
    'version': version,
    'toggles': toggles.toJson(),
    'rules': [for (final rule in rules) rule.toJson()],
  };

  /// Sanitizes plain extracted text (never raw HTML tags/attributes).
  String sanitizeText(String input) {
    if (input.isEmpty || isNoOp) return input;
    final tracked = _TrackedChapterText(input, const [], const []);
    _applyAll(tracked);
    return tracked.text;
  }

  /// Sanitizes an extracted [ReaderChapter] while keeping style and separator
  /// ranges aligned and clamped within bounds.
  ReaderChapter sanitizeChapter(ReaderChapter chapter) {
    if (chapter.text.isEmpty || isNoOp) return chapter;
    final tracked = _TrackedChapterText(
      chapter.text,
      chapter.ranges,
      chapter.narrationSeparators,
    );
    _applyAll(tracked);
    if (tracked.text == chapter.text) return chapter;
    return ReaderChapter(
      chapter.title,
      tracked.text,
      tracked.ranges,
      narrationSeparators: tracked.separators,
    );
  }

  void _applyAll(_TrackedChapterText tracked) {
    if (toggles.fixSplitHyphens) {
      _applyFixSplitHyphensAndLineBreaks(tracked);
    }
    if (toggles.fixOcrOneToI) {
      _applyFixOcrOneToI(tracked);
    }
    if (toggles.normalizeWhitespace) {
      _applyNormalizeWhitespace(tracked);
    }
    if (toggles.fixOcrPunctuation) {
      _applyFixOcrPunctuation(tracked);
    }
    for (final rule in rules) {
      if (!rule.isEnabled || rule.pattern.isEmpty) continue;
      try {
        final regex = RegExp(
          rule.pattern,
          caseSensitive: !rule.ignoreCase,
          multiLine: true,
        );
        tracked.apply(regex, (match) => _expandReplacement(rule.replacement, match));
      } catch (_) {
        // Invalid user regex must never crash reading or TTS playback.
      }
    }
  }

  // 1. Rejoin hyphenated line-wraps (including soft hyphens and HTML-collapsed
  // "word- next" wraps from <p> tags) and unwrap mid-sentence line breaks
  // before lowercase words, preserving intentional paragraph and scene breaks.
  static final _hyphenBreakPattern = RegExp(
    r'([A-Za-z\u00C0-\u024F])'
    r'(?:-[ \t]*\r?\n[ \t\u3000]*|-[ \t]+(?!(?:and|or|to)\b)|\u00AD[ \t]*(?:\r?\n[ \t\u3000]*)?)'
    r'([a-z\u00E0-\u00FF])',
  );
  static final _midSentenceBreakPattern = RegExp(
    r'([^\n\r.!?…])[ \t]*\r?\n[ \t\u3000]*(?=[a-z\u00E0-\u00FF])',
  );

  static void _applyFixSplitHyphensAndLineBreaks(_TrackedChapterText tracked) {
    tracked.apply(_hyphenBreakPattern, (m) => '${m.group(1)}${m.group(2)}');
    tracked.apply(_midSentenceBreakPattern, (m) => '${m.group(1)} ');
  }

  // 2. Fix standalone OCR "1" -> "I" while preserving headings/labels,
  // numeric sequences, dates, measurements, and numbered list prefixes.
  static final _standaloneOnePattern = RegExp(
    r'''(?<![A-Za-z0-9_.\-/$£€#№@:])1(?![A-Za-z0-9_\-/%:)]|\.[0-9])''',
  );
  static final _headingOrLabelBefore = RegExp(
    r'\b(?:chapter|part|book|section|act|scene|volume|vol\.?|no\.?|number|'
    r'page|fig\.?|figure|table|appendix|item|step|day|year|line|verse|psalm|'
    r'article|rule|phase|stage|episode|track|lesson|unit|grade|level|tier|'
    r'class|type|model|version|v\.?|january|february|march|april|may|june|'
    r'july|august|september|october|november|december|jan\.?|feb\.?|mar\.?|'
    r'apr\.?|jun\.?|jul\.?|aug\.?|sep\.?|sept\.?|oct\.?|nov\.?|dec\.?)[ \t]+$',
    caseSensitive: false,
  );
  static final _numericContextAfter = RegExp(
    r'''^(?:[ \t]*(?:,|or|to|and|&|–|—|-|/)[ \t]*\d|[ \t]*(?:st|nd|rd|th|pm|a\.m\.|p\.m\.|'''
    r'''km|cm|mm|kg|lb|lbs|oz|ft|hr|hrs|min|mins|sec|secs|percent|%|'''
    r'''hundred|thousand|million|billion|'''
    r'''january|february|march|april|may|june|july|august|september|october|november|december|'''
    r'''jan\.?|feb\.?|mar\.?|apr\.?|jun\.?|jul\.?|aug\.?|sep\.?|sept\.?|oct\.?|nov\.?|dec\.?)\b)''',
    caseSensitive: false,
  );
  static final _numericConnectorBefore = RegExp(
    r'(?:\d[ \t]*(?:or|to|and|&|–|—|-|/)[ \t]*)$',
    caseSensitive: false,
  );
  static final _commaNumberBefore = RegExp(r'\d[ \t]*,[ \t]*$');
  static final _yearCommaBefore = RegExp(r'\b\d{4}[ \t]*,[ \t]*$');
  static final _timePrepBefore = RegExp(
    r'\b(?:at|by|until|till|around|before|after|since|from|to|past|about)[ \t]+$',
    caseSensitive: false,
  );
  static final _amAfter = RegExp(r'^[ \t]+am\b', caseSensitive: false);
  static final _contractionAfterOne = RegExp(r'''^['’](?:m|ll|ve|d)\b''', caseSensitive: false);

  static void _applyFixOcrOneToI(_TrackedChapterText tracked) {
    final full = tracked.text;
    tracked.apply(_standaloneOnePattern, (match) {
      final start = match.start;
      final end = match.end;
      final beforeStart = math.max(0, start - 32);
      final before = full.substring(beforeStart, start);
      final afterEnd = math.min(full.length, end + 32);
      final after = full.substring(end, afterEnd);

      // Contractions like "1'm", "1'll", "1've", "1'd" are unambiguously "I".
      if (_contractionAfterOne.hasMatch(after)) return 'I';

      // Ignore numbered list items at line start like "1. First" or "  1. ".
      if (after.startsWith('.')) {
        final lineStart = full.lastIndexOf('\n', start > 0 ? start - 1 : 0);
        final prefixOnLine = full.substring(lineStart + 1, start);
        if (prefixOnLine.replaceAll('\u3000', '').trim().isEmpty) {
          return '1';
        }
      }

      if (_headingOrLabelBefore.hasMatch(before)) return '1';
      if (_numericConnectorBefore.hasMatch(before)) return '1';
      if (_commaNumberBefore.hasMatch(before) &&
          !_yearCommaBefore.hasMatch(before)) {
        return '1';
      }
      if (_numericContextAfter.hasMatch(after)) return '1';
      if (_amAfter.hasMatch(after) && _timePrepBefore.hasMatch(before)) {
        return '1';
      }

      // Also ignore standalone "1" on a line all by itself (page numbers /
      // chapter numbers like "\n1\n").
      final lineStart = full.lastIndexOf('\n', start > 0 ? start - 1 : 0);
      final nextNewline = full.indexOf('\n', end);
      final lineEnd = nextNewline == -1 ? full.length : nextNewline;
      final lineContent = full
          .substring(lineStart + 1, lineEnd)
          .replaceAll('\u3000', '')
          .trim();
      if (lineContent == '1') return '1';

      return 'I';
    });
  }

  // 3. Collapse extra spaces, tabs, and stray non-breaking spaces without
  // destroying intentional paragraph breaks or scene breaks.
  static final _zeroWidthPattern = RegExp(r'[\u200B\uFEFF]');
  static final _horizontalSpacesPattern = RegExp(
    r'[ \t\u00A0\u2000-\u200A\u202F\u205F]+',
  );
  static final _trailingLineSpacesPattern = RegExp(r'[ \t]+(?=\r?\n)');
  static final _leadingLineSpacesPattern = RegExp(r'(?<=\n)[ \t]+');
  static final _excessNewlinesPattern = RegExp(r'\n{4,}');

  static void _applyNormalizeWhitespace(_TrackedChapterText tracked) {
    tracked.apply(_zeroWidthPattern, (_) => '');
    tracked.apply(_horizontalSpacesPattern, (_) => ' ');
    tracked.apply(_trailingLineSpacesPattern, (_) => '');
    tracked.apply(_leadingLineSpacesPattern, (_) => '');
    tracked.apply(_excessNewlinesPattern, (_) => '\n\n\n');
    // Trim stray leading/trailing regular spaces on the chapter boundaries.
    tracked.apply(RegExp(r'^ +'), (_) => '');
    tracked.apply(RegExp(r' +$'), (_) => '');
  }

  // 4. Clean up stray spaces before punctuation and normalize broken
  // ellipses and quotes.
  static final _spacedEllipsisPattern = RegExp(r'[ \t]*\.[ \t]*\.[ \t]*\.(?:[ \t]*\.)*');
  static final _excessDotsPattern = RegExp(r'\.{4,}');
  static final _spaceBeforePunctPattern = RegExp(r'[ \t]+([,.;:!?])');
  static final _spaceAfterOpenQuotePattern = RegExp(r'([“(\[])[ \t]+');
  static final _spaceBeforeCloseQuotePattern = RegExp(r'[ \t]+([”)\]])');
  static final _doubleSingleQuotePattern = RegExp(r"(?:''|``)");
  static final _repeatedCommaPattern = RegExp(r',{2,}');

  static void _applyFixOcrPunctuation(_TrackedChapterText tracked) {
    tracked.apply(_spacedEllipsisPattern, (_) => '...');
    tracked.apply(_excessDotsPattern, (_) => '...');
    tracked.apply(_spaceBeforePunctPattern, (m) => m.group(1)!);
    tracked.apply(_spaceAfterOpenQuotePattern, (m) => m.group(1)!);
    tracked.apply(_spaceBeforeCloseQuotePattern, (m) => m.group(1)!);
    tracked.apply(_doubleSingleQuotePattern, (_) => '"');
    tracked.apply(_repeatedCommaPattern, (_) => ',');
  }

  /// Expands `$0`, `$1`, `${1}`, and `\$` references in a user replacement string.
  static String _expandReplacement(String template, Match match) {
    if (!template.contains(r'$')) return template;
    final out = StringBuffer();
    for (var i = 0; i < template.length; i++) {
      final ch = template[i];
      if (ch == r'\' && i + 1 < template.length && template[i + 1] == r'$') {
        out.write(r'$');
        i++;
        continue;
      }
      if (ch == r'$' && i + 1 < template.length) {
        if (template[i + 1] == '{') {
          final close = template.indexOf('}', i + 2);
          if (close != -1) {
            final idx = int.tryParse(template.substring(i + 2, close));
            if (idx != null && idx >= 0 && idx <= match.groupCount) {
              out.write(match.group(idx) ?? '');
              i = close;
              continue;
            }
          }
        } else {
          final digitMatch = RegExp(r'^\d+').firstMatch(template.substring(i + 1));
          if (digitMatch != null) {
            final idx = int.tryParse(digitMatch.group(0)!);
            if (idx != null && idx >= 0 && idx <= match.groupCount) {
              out.write(match.group(idx) ?? '');
              i += digitMatch.group(0)!.length;
              continue;
            }
          }
        }
      }
      out.write(ch);
    }
    return out.toString();
  }
}

final textSanitizer = TextSanitizer();

/// Persistent store and runtime service for EPUB/article OCR text cleanup and
/// custom regex rules. Uses atomic temp+rename JSON persistence matching
/// [NarrationDictionary] and never modifies source `.epub` files.
class TextSanitizer extends ChangeNotifier {
  TextSanitizer({Future<File> Function()? preferencesFile})
    : _preferencesFile = preferencesFile ?? _defaultFile;

  final Future<File> Function() _preferencesFile;
  OcrSanitizerToggles globalToggles = const OcrSanitizerToggles();
  Map<String, OcrSanitizerToggles> bookToggles = {};
  List<RegexCleanupRule> rules = [];
  int _revision = 0;
  bool _isLoaded = false;
  bool _dirty = false;
  Future<void> _pendingWrite = Future<void>.value();

  int get revision => _revision;
  bool get isLoaded => _isLoaded;

  static Future<File> _defaultFile() async {
    final root = await getApplicationDocumentsDirectory();
    return File('${root.path}/text_sanitizer.json');
  }

  Future<void> load() {
    if (_isLoaded) return Future<void>.value();
    return _load();
  }

  Future<void> _load() async {
    try {
      final file = await _preferencesFile();
      if (_isLoaded || _dirty) return;
      if (file.existsSync()) {
        final data = jsonDecode(file.readAsStringSync()) as Map;
        if (_isLoaded || _dirty) return;
        if (data['globalToggles'] is Map) {
          globalToggles = OcrSanitizerToggles.fromJson(
            Map<String, dynamic>.from(data['globalToggles'] as Map),
          );
        }
        if (data['bookToggles'] is Map) {
          bookToggles = (data['bookToggles'] as Map).map(
            (key, value) => MapEntry(
              key.toString(),
              OcrSanitizerToggles.fromJson(
                Map<String, dynamic>.from(value as Map),
              ),
            ),
          );
        }
        if (data['rules'] is List) {
          rules = (data['rules'] as List)
              .whereType<Map>()
              .map((r) => RegexCleanupRule.fromJson(Map<String, dynamic>.from(r)))
              .where((r) => r.id.isNotEmpty && r.pattern.isNotEmpty)
              .toList();
        }
      }
    } catch (_) {
      // Missing or corrupt cleanup config must never block reading or playback.
    }
    if (_isLoaded) return;
    _isLoaded = true;
    _revision++;
    notifyListeners();
  }

  bool hasBookToggleOverride(String bookId) => bookToggles.containsKey(bookId);

  OcrSanitizerToggles effectiveToggles(String? bookId) {
    if (bookId != null && bookToggles.containsKey(bookId)) {
      return bookToggles[bookId]!;
    }
    return globalToggles;
  }

  /// Returns rules belonging strictly to the selected scope (`null` = global,
  /// non-null = that specific book).
  List<RegexCleanupRule> rulesForScope(String? bookId) => List.unmodifiable(
    rules.where((r) => r.bookId == bookId),
  );

  /// Builds the resolved [TextSanitizerConfig] for [bookId]: effective OCR
  /// toggles plus enabled global regex rules followed by enabled per-book rules.
  TextSanitizerConfig effective(String? bookId) {
    final activeRules = <RegexCleanupRule>[
      for (final rule in rules)
        if (rule.bookId == null && rule.isEnabled && rule.pattern.isNotEmpty)
          rule,
      if (bookId != null)
        for (final rule in rules)
          if (rule.bookId == bookId && rule.isEnabled && rule.pattern.isNotEmpty)
            rule,
    ];
    return TextSanitizerConfig(
      toggles: effectiveToggles(bookId),
      rules: activeRules,
    );
  }

  String sanitizeText(String text, {String? bookId}) =>
      effective(bookId).sanitizeText(text);

  ReaderChapter sanitizeChapter(ReaderChapter chapter, {String? bookId}) =>
      effective(bookId).sanitizeChapter(chapter);

  List<ReaderChapter> sanitizeChapters(
    List<ReaderChapter> chapters, {
    String? bookId,
  }) {
    final config = effective(bookId);
    if (config.isNoOp) return chapters;
    return [for (final chapter in chapters) config.sanitizeChapter(chapter)];
  }

  /// Triggers listeners (such as active readers or book caches) to re-process
  /// cached chapter text immediately without altering persisted rules.
  void reapply() {
    _revision++;
    notifyListeners();
  }

  Future<void> setGlobalToggles(OcrSanitizerToggles value) {
    globalToggles = value;
    return _save();
  }

  Future<void> setBookToggles(String bookId, OcrSanitizerToggles? value) {
    if (value == null) {
      bookToggles.remove(bookId);
    } else {
      bookToggles[bookId] = value;
    }
    return _save();
  }

  Future<void> addRule(RegexCleanupRule rule) {
    final error = RegexCleanupRule.validatePattern(
      rule.pattern,
      ignoreCase: rule.ignoreCase,
    );
    if (error != null) return Future.error(FormatException(error));
    final normalized = rule.id.isEmpty
        ? rule.copyWith(id: DateTime.now().microsecondsSinceEpoch.toString())
        : rule;
    rules = [...rules, normalized];
    return _save();
  }

  Future<void> updateRule(RegexCleanupRule rule) {
    final error = RegexCleanupRule.validatePattern(
      rule.pattern,
      ignoreCase: rule.ignoreCase,
    );
    if (error != null) return Future.error(FormatException(error));
    final index = rules.indexWhere((r) => r.id == rule.id);
    if (index == -1) {
      rules = [...rules, rule];
    } else {
      final copy = List<RegexCleanupRule>.of(rules);
      copy[index] = rule;
      rules = copy;
    }
    return _save();
  }

  Future<void> deleteRule(String ruleId) {
    rules = rules.where((r) => r.id != ruleId).toList();
    return _save();
  }

  Future<void> toggleRule(String ruleId, bool isEnabled) {
    final index = rules.indexWhere((r) => r.id == ruleId);
    if (index == -1) return Future<void>.value();
    final copy = List<RegexCleanupRule>.of(rules);
    copy[index] = copy[index].copyWith(isEnabled: isEnabled);
    rules = copy;
    return _save();
  }

  Future<void> removeBook(String bookId) {
    final hadOverride = bookToggles.remove(bookId) != null;
    final prevLen = rules.length;
    rules = rules.where((r) => r.bookId != bookId).toList();
    if (!hadOverride && rules.length == prevLen) return Future<void>.value();
    return _save();
  }

  Future<void> _save() {
    _dirty = true;
    _isLoaded = true;
    _revision++;
    notifyListeners();
    final payload = jsonEncode({
      'version': 1,
      'globalToggles': globalToggles.toJson(),
      'bookToggles': bookToggles.map((k, v) => MapEntry(k, v.toJson())),
      'rules': [for (final r in rules) r.toJson()],
    });
    final write = _pendingWrite.catchError((Object _) {}).then((_) async {
      final file = await _preferencesFile();
      await file.parent.create(recursive: true);
      final temp = File(
        '${file.path}.tmp.${DateTime.now().microsecondsSinceEpoch}',
      );
      await temp.writeAsString(payload, flush: true);
      await temp.rename(file.path);
    });
    _pendingWrite = write;
    return write;
  }
}
