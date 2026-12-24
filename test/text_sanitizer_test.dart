import 'dart:io';

import 'package:audiobook_app/main.dart';
import 'package:audiobook_app/narration_delivery.dart';
import 'package:audiobook_app/narration_dictionary.dart';
import 'package:audiobook_app/reader_content.dart';
import 'package:audiobook_app/text_cleanup_screen.dart';
import 'package:audiobook_app/text_sanitizer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('TextSanitizerConfig built-in OCR rules', () {
    test('fixes split hyphens and mid-sentence hard line breaks while keeping paragraph/scene breaks', () {
      final parsed = parseReaderChapter(
        'Chapter 1',
        '<p>He walked down the street-<br/>corner and saw a bright<br/>lantern.</p>'
        '<hr/>'
        '<p>Next scene starts here.</p>',
      );
      final config = const TextSanitizerConfig(
        toggles: OcrSanitizerToggles(fixSplitHyphens: true),
      );
      final sanitized = config.sanitizeChapter(parsed);

      expect(sanitized.text, contains('streetcorner'));
      expect(sanitized.text, contains('bright lantern.'));
      expect(sanitized.text, contains('\n\n\nNext scene starts here.'));
    });

    test('fixes standalone OCR 1 to I while preserving headings, dates, numbers, and lists', () {
      const input =
          'Chapter 1\n\n'
          'Part 1 of Book 1, Section 1.\n'
          'On January 1, 1994, 1 saw 1, 2, 3 ships at 1:30 pm for \$1.\n'
          '1 think 1\'ll go, and "1 am ready," said 1.\n'
          '1. First list item.\n'
          '1\n'
          '—1 wasn\'t sure if 1.5 miles or 1-2 hours was right.';
      final config = const TextSanitizerConfig(
        toggles: OcrSanitizerToggles(fixOcrOneToI: true),
      );
      final out = config.sanitizeText(input);

      expect(out, contains('Chapter 1'));
      expect(out, contains('Part 1 of Book 1, Section 1.'));
      expect(out, contains('January 1, 1994, I saw 1, 2, 3 ships at 1:30 pm for \$1.'));
      expect(out, contains('I think I\'ll go, and "I am ready," said I.'));
      expect(out, contains('1. First list item.'));
      expect(out, contains('\n1\n'));
      expect(out, contains('—I wasn\'t sure if 1.5 miles or 1-2 hours was right.'));
    });

    test('normalizes whitespace without removing intentional paragraph or scene breaks', () {
      const input = 'Hello\t\t\u00A0  world   \n\nSecond   paragraph.\n\n\n\n\nScene after.';
      final config = const TextSanitizerConfig(
        toggles: OcrSanitizerToggles(normalizeWhitespace: true),
      );
      final out = config.sanitizeText(input);

      expect(out, 'Hello world\n\nSecond paragraph.\n\n\nScene after.');
    });

    test('fixes OCR punctuation spacing, ellipses, and doubled single quotes', () {
      const input = "Wait , what ?  Really !  Yes . . .  ''Hello'' ( test ) .";
      final config = const TextSanitizerConfig(
        toggles: OcrSanitizerToggles(
          normalizeWhitespace: true,
          fixOcrPunctuation: true,
        ),
      );
      final out = config.sanitizeText(input);

      expect(out, 'Wait, what? Really! Yes... "Hello" (test).');
    });

    test('keeps StyledRange and narrationSeparators aligned and valid after text edits', () {
      final parsed = parseReaderChapter(
        'One',
        '<p>He saw <em>extra-\nordinary</em>   things !</p><p>***</p><p>End.</p>',
      );
      final config = const TextSanitizerConfig(
        toggles: OcrSanitizerToggles(
          fixSplitHyphens: true,
          normalizeWhitespace: true,
          fixOcrPunctuation: true,
        ),
      );
      final sanitized = config.sanitizeChapter(parsed);

      expect(sanitized.text, contains('extraordinary things!'));
      expect(sanitized.ranges, isNotEmpty);
      for (final range in sanitized.ranges) {
        expect(range.start, greaterThanOrEqualTo(0));
        expect(range.end, lessThanOrEqualTo(sanitized.text.length));
        expect(range.end, greaterThan(range.start));
      }
      final italic = sanitized.ranges.firstWhere((r) => r.italic);
      expect(
        sanitized.text.substring(italic.start, italic.end),
        'extraordinary',
      );
      expect(sanitized.narrationSeparators, hasLength(1));
      final sep = sanitized.narrationSeparators.single;
      expect(sanitized.text.substring(sep.start, sep.end), '***');
    });
  });

  group('RegexCleanupRule safety and pipeline ordering', () {
    test('validates patterns, supports capture groups, ignoreCase, and never crashes on bad regex', () {
      expect(RegexCleanupRule.validatePattern(''), isNotNull);
      expect(RegexCleanupRule.validatePattern('[unclosed'), isNotNull);
      expect(RegexCleanupRule.validatePattern(r'Page\s+\d+'), isNull);

      final config = const TextSanitizerConfig(
        rules: [
          RegexCleanupRule(
            id: 'bad',
            name: 'Corrupt',
            pattern: '[unclosed',
            replacement: '',
          ),
          RegexCleanupRule(
            id: 'r1',
            name: 'Strip page footer',
            pattern: r'page\s+\d+\s+of\s+\d+',
            replacement: '',
            ignoreCase: true,
          ),
          RegexCleanupRule(
            id: 'r2',
            name: 'Swap initials',
            pattern: r'\[(\w+):(\w+)\]',
            replacement: r'$2 $1',
          ),
        ],
      );

      final out = config.sanitizeText('Intro Page 12 of 400 [Coat:King]');
      expect(out, 'Intro  King Coat');
    });

    test('NarrationDelivery runs TextSanitizer before NarrationDictionary', () {
      final raw = parseReaderChapter(
        'Chapter 1',
        '<p>1 met   Cice-\nro  at dawn .</p>',
      );
      final sanitizerConfig = const TextSanitizerConfig(
        toggles: OcrSanitizerToggles(
          fixSplitHyphens: true,
          fixOcrOneToI: true,
          normalizeWhitespace: true,
          fixOcrPunctuation: true,
        ),
      );
      final dictionaryConfig = const NarrationDictionaryConfig(
        rules: [NarrationRule('Cicero', 'Kikero')],
      );
      final job = <String, dynamic>{
        'text_sanitizer': sanitizerConfig.toJson(),
        'narration_dictionary': dictionaryConfig.toJson(),
      };

      final payload = NarrationDelivery.prepareSubmissionPayload(
        job,
        chapter: raw,
      );

      expect(payload['text'], 'I met Kikero at dawn.');
    });
  });

  group('TextSanitizer persistence and per-book overrides', () {
    test('persists global toggles, per-book overrides, and scoped regex rules cleanly', () async {
      final dir = await Directory.systemTemp.createTemp('dogreader_sanitizer_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final file = File('${dir.path}/text_sanitizer.json');

      final store = TextSanitizer(preferencesFile: () async => file);
      await store.load();
      await store.setGlobalToggles(
        const OcrSanitizerToggles(normalizeWhitespace: true),
      );
      await store.setBookToggles(
        'book-1',
        const OcrSanitizerToggles(fixOcrOneToI: true),
      );
      await store.addRule(
        const RegexCleanupRule(
          id: 'g1',
          name: 'Global',
          pattern: 'FOO',
          replacement: 'BAR',
        ),
      );
      await store.addRule(
        const RegexCleanupRule(
          id: 'b1',
          name: 'Book Only',
          pattern: 'BAR',
          replacement: 'BAZ',
          bookId: 'book-1',
        ),
      );

      // Reload into a fresh instance to verify persistence.
      final reloaded = TextSanitizer(preferencesFile: () async => file);
      await reloaded.load();

      expect(reloaded.globalToggles.normalizeWhitespace, isTrue);
      expect(reloaded.hasBookToggleOverride('book-1'), isTrue);
      expect(reloaded.effectiveToggles('book-1').fixOcrOneToI, isTrue);
      expect(reloaded.effectiveToggles('book-1').normalizeWhitespace, isFalse);
      expect(reloaded.effectiveToggles('book-2').normalizeWhitespace, isTrue);

      // Global rule runs before per-book rule for book-1, but book-2 only gets global.
      expect(reloaded.sanitizeText('1 saw FOO', bookId: 'book-1'), 'I saw BAZ');
      expect(reloaded.sanitizeText('1   saw   FOO', bookId: 'book-2'), '1 saw BAR');

      await reloaded.removeBook('book-1');
      expect(reloaded.hasBookToggleOverride('book-1'), isFalse);
      expect(reloaded.rulesForScope('book-1'), isEmpty);
    });
  });

  group('TextCleanupScreen & ReadingScreen UI integration', () {
    testWidgets('TextCleanupScreen toggles rules, validates/previews regex in dialog, and triggers Re-apply', (tester) async {
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('dogreader_cleanup_ui_'),
      ))!;
      final file = File('${dir.path}/text_sanitizer.json');
      final sanitizer = TextSanitizer(preferencesFile: () async => file);
      var reappliedBookId = '';

      try {
        await tester.runAsync(sanitizer.load);
        await tester.pumpWidget(
          MaterialApp(
            home: TextCleanupScreen(
              sanitizer: sanitizer,
              bookTitles: const {'b1': "The King's Coat"},
              initialBookId: 'b1',
              onReapplyBook: (id) async {
                reappliedBookId = id;
                sanitizer.reapply();
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Toggle OCR 1 -> I for this book and confirm override is automatically stored.
        await tester.tap(find.byKey(const Key('toggle-fix-ocr-one')));
        await tester.pumpAndSettle();
        expect(sanitizer.hasBookToggleOverride('b1'), isTrue);
        expect(sanitizer.effectiveToggles('b1').fixOcrOneToI, isTrue);

        // Open Add Regex Rule dialog and verify live preview + invalid regex guard.
        final listScrollable = find.byType(Scrollable).first;
        final addButton = find.byKey(const Key('add-regex-rule-button'));
        await tester.scrollUntilVisible(
          addButton,
          200,
          scrollable: listScrollable,
        );
        await tester.ensureVisible(addButton);
        await tester.pumpAndSettle();
        await tester.tap(addButton);
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('regex-rule-pattern')),
          '[broken',
        );
        await tester.pumpAndSettle();
        expect(find.text('Invalid pattern'), findsOneWidget);
        final saveDisabled = tester
            .widget<FilledButton>(find.byKey(const Key('regex-rule-save-button')))
            .onPressed;
        expect(saveDisabled, isNull);

        await tester.enterText(
          find.byKey(const Key('regex-rule-name')),
          'Strip watermarks',
        );
        await tester.enterText(
          find.byKey(const Key('regex-rule-pattern')),
          r'OceanofPDF\.com',
        );
        await tester.enterText(
          find.byKey(const Key('regex-rule-replacement')),
          '',
        );
        await tester.ensureVisible(
          find.byKey(const Key('regex-rule-preview-input')),
        );
        await tester.enterText(
          find.byKey(const Key('regex-rule-preview-input')),
          'Hello OceanofPDF.com world',
        );
        await tester.pumpAndSettle();
        expect(find.text('Matched'), findsOneWidget);
        expect(
          tester
              .widget<SelectableText>(
                find.byKey(const Key('regex-rule-preview-output')),
              )
              .data,
          'Hello  world',
        );

        await tester.tap(find.byKey(const Key('regex-rule-save-button')));
        await tester.pumpAndSettle();
        expect(sanitizer.rulesForScope('b1'), hasLength(1));
        expect(find.text('Strip watermarks'), findsOneWidget);

        // Tap Re-apply Cleanup button.
        final reapplyButton = find.byKey(const Key('reapply-cleanup-button'));
        await tester.scrollUntilVisible(
          reapplyButton,
          200,
          scrollable: listScrollable,
        );
        await tester.ensureVisible(reapplyButton);
        await tester.pumpAndSettle();
        await tester.tap(reapplyButton);
        await tester.pumpAndSettle();
        expect(reappliedBookId, 'b1');
      } finally {
        sanitizer.dispose();
        await tester.runAsync(() async {
          if (await dir.exists()) await dir.delete(recursive: true);
        });
      }
    });

    testWidgets('ReadingScreen updates rendered text dynamically when textSanitizer rules change', (tester) async {
      final previousGlobal = textSanitizer.globalToggles;
      final previousBook = Map<String, OcrSanitizerToggles>.of(textSanitizer.bookToggles);
      final previousRules = List<RegexCleanupRule>.of(textSanitizer.rules);

      try {
        textSanitizer.globalToggles = const OcrSanitizerToggles();
        textSanitizer.bookToggles = {};
        textSanitizer.rules = [];
        textSanitizer.reapply();

        final chapter = parseReaderChapter(
          'Part 1',
          '<p>1 saw a broken-<br/>word here .</p>',
        );
        final book = ImportedBook('OCR Book', 'Author', [chapter], 'ocr-book', null);

        await tester.pumpWidget(
          MaterialApp(
            home: ReadingScreen(
              book: book,
              chapterIndex: 0,
              initialOffset: 0,
              onSave: (_, _) async {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        final dynamic state = tester.state(find.byType(ReadingScreen));
        expect((state.pages as List).join(), contains('1 saw'));

        // Enable OCR cleanup dynamically and trigger reapply -> ReadingScreen re-renders cleanly.
        textSanitizer.bookToggles['ocr-book'] = const OcrSanitizerToggles(
          fixSplitHyphens: true,
          fixOcrOneToI: true,
          normalizeWhitespace: true,
          fixOcrPunctuation: true,
        );
        textSanitizer.reapply();
        await tester.pumpAndSettle();

        expect((state.pages as List).join(), 'I saw a brokenword here.');
        await tester.pumpWidget(const SizedBox());
      } finally {
        textSanitizer.globalToggles = previousGlobal;
        textSanitizer.bookToggles = previousBook;
        textSanitizer.rules = previousRules;
        textSanitizer.reapply();
      }
    });
  });
}
