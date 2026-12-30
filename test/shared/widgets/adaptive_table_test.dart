import 'package:dev_stack/shared/widgets/adaptive_table.dart';
import 'package:dev_stack/shared/widgets/compact_pagination.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  // 2 border + 30 header + 6 x 50 rows + 44 footer = 376.
  Widget host({
    double height = 376,
    double header = 30,
    int count = 15,
    String filter = '',
  }) => MaterialApp(
    home: Scaffold(
      body: SizedBox(
        height: height,
        child: AdaptiveTable<int>(
          key: ValueKey(filter),
          header: SizedBox(height: header),
          items: List.generate(count, (index) => index + 1),
          rowHeight: 50,
          emptyState: const Text('Empty'),
          rowBuilder: (item, last) => Text('Row $item${last ? ' last' : ''}'),
        ),
      ),
    ),
  );

  testWidgets(
    '15 items occupy three non-scrolling pages with a pinned footer',
    (tester) async {
      await tester.pumpWidget(host());
      expect(find.text('Showing 1-6 of 15 items'), findsOneWidget);
      expect(find.text('Row 6 last'), findsOneWidget);
      expect(find.text('Row 7'), findsNothing);
      expect(find.byType(Scrollable), findsNothing);
      final pager = find.byType(CompactPagination);
      final position = tester.getTopLeft(pager);
      await tester.tap(find.byIcon(Icons.chevron_right));
      await tester.pump();
      expect(find.text('Showing 7-12 of 15 items'), findsOneWidget);
      await tester.tap(find.text('3'));
      await tester.pump();
      expect(find.text('Showing 13-15 of 15 items'), findsOneWidget);
      expect(find.text('Row 15 last'), findsOneWidget);
      expect(tester.getTopLeft(pager), position);
      await tester.tap(find.byIcon(Icons.chevron_left));
      await tester.pump();
      expect(find.text('Row 7'), findsOneWidget);
    },
  );

  testWidgets('exact fit uses the space a pager would have consumed', (
    tester,
  ) async {
    await tester.pumpWidget(host(count: 6, height: 332));
    expect(find.byType(CompactPagination), findsNothing);
    expect(find.text('Row 6 last'), findsOneWidget);
    await tester.pumpWidget(host(count: 6, height: 332, header: 31));
    expect(find.text('Showing 1-5 of 6 items'), findsOneWidget);
    expect(find.text('Row 6 last'), findsNothing);
  });

  testWidgets('resize keeps valid page, clamps once and forgets stale pages', (
    tester,
  ) async {
    await tester.pumpWidget(host());
    await tester.tap(find.text('3'));
    await tester.pumpWidget(host(height: 326));
    expect(find.text('Showing 11-15 of 15 items'), findsOneWidget);
    await tester.pumpWidget(host(height: 476));
    expect(find.text('Showing 9-15 of 15 items'), findsOneWidget);
    await tester.pumpWidget(host());
    expect(find.text('Showing 7-12 of 15 items'), findsOneWidget);
    await tester.pumpWidget(host(count: 6));
    expect(find.byType(CompactPagination), findsNothing);
    await tester.pumpWidget(host());
    expect(find.text('Row 1'), findsOneWidget);
  });

  testWidgets(
    'deleting last page, clearing results and changing filters reset the range',
    (tester) async {
      await tester.pumpWidget(host());
      await tester.tap(find.text('3'));
      await tester.pumpWidget(host(count: 12));
      expect(find.text('Showing 7-12 of 12 items'), findsOneWidget);
      await tester.pumpWidget(host());
      expect(find.text('Row 7'), findsOneWidget);
      await tester.pumpWidget(host(filter: 'new'));
      expect(find.text('Row 1'), findsOneWidget);
      await tester.tap(find.text('2'));
      await tester.pumpWidget(host(count: 0, filter: 'new'));
      expect(find.text('Empty'), findsOneWidget);
      expect(find.byType(CompactPagination), findsNothing);
      await tester.pumpWidget(host(filter: 'new'));
      expect(find.text('Row 1'), findsOneWidget);
    },
  );
}
