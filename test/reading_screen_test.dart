import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:audiobook_app/main.dart';
import 'package:audiobook_app/reader_content.dart' show parseReaderChapter;

void main() {
  testWidgets('font and viewport reflow save the selected page start; chapter change cancels old pagination', (tester) async {
    final saves = <int>[];
    final chapter = parseReaderChapter('One', List.filled(150,
      '<p>A paragraph with <em>styled words</em> for pagination.</p><hr/><p>* * *</p>').join());
    final book = ImportedBook('Book', 'Author', [chapter, const ReaderChapter('Two', 'Second chapter', [])], 'book', null);
    await tester.pumpWidget(MaterialApp(home: ReadingScreen(book: book,
      chapterIndex: 0, initialOffset: 2537,
      onSave: (_, offset) async { saves.add(offset); })));
    await tester.pumpAndSettle();
    final dynamic state = tester.state(find.byType(ReadingScreen));
    expect(state.currentOffset, state.starts[state.currentPage]);
    expect(saves.last, state.currentOffset);
    expect((state.pages as List).join(), chapter.text);
    final int pageStart = state.starts[state.currentPage] as int;
    final int pageLength = (state.pages[state.currentPage] as String).length;
    final TextSpan span = state.styledPage(pageStart, pageStart + pageLength) as TextSpan;
    expect(span.toPlainText(), chapter.text.substring(pageStart, pageStart + pageLength));
    state.jumpToPage(3);
    await tester.pumpAndSettle();
    final anchor = state.currentOffset as int;
    await tester.tap(find.byTooltip('Increase text size'));
    await tester.pumpAndSettle();
    final starts = List<int>.from(state.starts as List);
    expect(state.currentPage, starts.lastIndexWhere((v) => v <= anchor));
    expect(state.currentOffset, starts[state.currentPage as int]);
    expect(saves.last, state.currentOffset);
    await tester.binding.setSurfaceSize(const Size(650, 500));
    await tester.pumpAndSettle();
    expect(state.currentOffset, state.starts[state.currentPage]);
    expect(saves.last, state.currentOffset);
    // A listen action cannot seek while the current page is reflowing.
    state.calculatePages(200.0, 200.0);
    state.listenFromCurrentPage();
    await tester.pumpAndSettle();
    expect(find.byType(ChapterNarrationScreen), findsNothing);
    // A pending pagination request is invalidated by the next chapter.
    state.changeChapter(1);
    await tester.pumpAndSettle();
    expect(state.chapterIndex, 1);
    expect(state.starts, [0]);
    expect(state.currentOffset, 0);
    expect(find.text('Two'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('footer shows whole-book page count and Tap to jump navigates across chapters', (tester) async {
    final savedPositions = <(int, int)>[];
    final chapters = [
      for (var i = 1; i <= 4; i++)
        parseReaderChapter(
          'Part $i',
          List.filled(
            60,
            '<p>Chapter $i unique prose paragraph with enough words to span multiple reader pages cleanly.</p>',
          ).join(),
        ),
    ];
    final book = ImportedBook('Four Part Novel', 'Author', chapters, 'four-part', null);

    await tester.pumpWidget(
      MaterialApp(
        home: ReadingScreen(
          book: book,
          chapterIndex: 0,
          initialOffset: 0,
          onSave: (ch, offset) async {
            savedPositions.add((ch, offset));
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    final dynamic state = tester.state(find.byType(ReadingScreen));
    final int ch0Pages = (state.pages as List).length;
    final int totalPages = state.totalBookPages as int;
    expect(ch0Pages, greaterThan(1));
    expect(totalPages, greaterThan(ch0Pages * 3));
    expect(find.text('1 / $totalPages  •  Tap to jump'), findsOneWidget);

    // Open Tap to jump and verify it shows whole-book total and current chapter title.
    await tester.tap(find.textContaining('Tap to jump'));
    await tester.pumpAndSettle();
    expect(find.text('Jump to page'), findsOneWidget);
    expect(find.text('Page 1 of $totalPages'), findsOneWidget);
    expect(find.text('Part 1'), findsWidgets);

    // Scrub slider to the end of the book (last page in Part 4) and confirm.
    final sliderFinder = find.byType(Slider);
    expect(sliderFinder, findsOneWidget);
    final sliderWidget = tester.widget<Slider>(sliderFinder);
    expect(sliderWidget.max, (totalPages - 1).toDouble());
    sliderWidget.onChanged!((totalPages - 1).toDouble());
    await tester.pumpAndSettle();
    expect(find.text('Page $totalPages of $totalPages'), findsOneWidget);
    expect(find.text('Part 4'), findsOneWidget);

    await tester.tap(find.text('Go to page'));
    await tester.pumpAndSettle();

    expect(state.chapterIndex, 3);
    expect(state.currentBookPage, totalPages - 1);
    expect(find.text('$totalPages / $totalPages  •  Tap to jump'), findsOneWidget);
    expect(savedPositions.last.$1, 3);

    // Jump directly into Part 2's first page, then turn back 1 page -> lands on Part 1's last page.
    state.jumpToBookPage(ch0Pages);
    await tester.pumpAndSettle();
    expect(state.chapterIndex, 1);
    expect(state.currentPage, 0);
    expect(state.currentBookPage, ch0Pages);
    expect(find.text('${ch0Pages + 1} / $totalPages  •  Tap to jump'), findsOneWidget);

    state.turnPage(-1);
    await tester.pumpAndSettle();
    expect(state.chapterIndex, 0);
    expect(state.currentBookPage, ch0Pages - 1);
    expect(find.text('$ch0Pages / $totalPages  •  Tap to jump'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });
}
