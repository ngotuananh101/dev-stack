import 'package:dev_stack/features/logs/domain/log_sources.dart';
import 'package:dev_stack/features/logs/presentation/logs_page.dart';
import 'package:dev_stack/features/logs/presentation/providers/logs_controller.dart';
import 'package:dev_stack/features/logs/presentation/providers/logs_dependencies.dart';
import 'package:dev_stack/shared/widgets/terminal_log_view.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/logs_fakes.dart';

const _a = LogFileSource(path: '/a.log', name: 'a.log');
const _b = LogFileSource(path: '/b.log', name: 'b.log');

final _services = NotifierProvider<_Services, List<ServiceLogSource>>(
  _Services.new,
);

class _Services extends Notifier<List<ServiceLogSource>> {
  @override
  List<ServiceLogSource> build() => [];

  void publish(List<String> lines, {List<String>? otherLines}) {
    state = [
      ServiceLogSource(id: 'db', name: 'DB', isRunning: true, lines: lines),
      if (otherLines != null)
        ServiceLogSource(
          id: 'other',
          name: 'Other',
          isRunning: true,
          lines: otherLines,
        ),
    ];
  }
}

ProviderContainer _scope(FakeLogFiles files) => ProviderContainer.test(
  overrides: [
    logFilesPortProvider.overrideWithValue(files),
    serviceLogSourcesProvider.overrideWith((ref) => ref.watch(_services)),
    clearServiceLogProvider.overrideWith((ref) => (_) {}),
  ],
);

Future<void> _mount(WidgetTester tester, ProviderContainer scope) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: scope,
      child: const MaterialApp(home: LogsPage()),
    ),
  );
  await tester.pumpAndSettle();
}

ScrollPosition _terminalPosition(WidgetTester tester) {
  final scrollable = find.descendant(
    of: find.byType(TerminalLogView),
    matching: find.byType(Scrollable),
  );
  return tester.state<ScrollableState>(scrollable.first).position;
}

void main() {
  testWidgets('refresh rereads the selected tail and shows the newest line', (
    tester,
  ) async {
    final lines = List.generate(100, (index) => 'line $index');
    final files = FakeLogFiles()
      ..sources = [_a]
      ..onRead = (_) async => LogFileTail(lines: lines, truncated: true);
    await _mount(tester, _scope(files));
    expect(find.text('line 99'), findsOneWidget);
    final position = _terminalPosition(tester);
    position.jumpTo(300);
    await tester.pumpAndSettle();
    expect(position.pixels, 300);
    lines.add('newest line');
    await tester.tap(find.text('REFRESH'));
    await tester.pumpAndSettle();
    expect(position.pixels, 0);
    expect(find.text('newest line'), findsOneWidget);
    final terminal = tester.widget<TerminalLogView>(
      find.byType(TerminalLogView),
    );
    // Logs has always hidden the terminal header that renders this subtitle.
    expect(
      (terminal.statusWidget as Text).data,
      'showing the tail of the file',
    );
  });

  testWidgets('auto-scroll follows updates only to the selected service', (
    tester,
  ) async {
    final scope = _scope(FakeLogFiles());
    final services = scope.read(_services.notifier);
    final lines = List.generate(100, (index) => 'line $index');
    services.publish(lines, otherLines: ['other first line']);
    await _mount(tester, scope);
    expect(find.text('line 99'), findsOneWidget);
    final position = _terminalPosition(tester);
    position.jumpTo(300);
    await tester.pumpAndSettle();
    expect(position.pixels, 300);

    services.publish(lines, otherLines: ['other new line']);
    await tester.pumpAndSettle();
    expect(position.pixels, 300);

    services.publish(
      [...lines.skip(1), 'new selected line'],
      otherLines: ['other new line'],
    );
    await tester.pumpAndSettle();
    expect(position.pixels, 0);
    expect(find.text('new selected line'), findsOneWidget);
  });

  testWidgets(
    'same-length live update keeps scroll position when auto-scroll is off',
    (tester) async {
      final scope = _scope(FakeLogFiles());
      final lines = List.generate(100, (index) => 'line $index');
      scope.read(_services.notifier).publish(lines);
      await _mount(tester, scope);
      final terminal = find.byType(TerminalLogView);
      final scrollable = find
          .descendant(of: terminal, matching: find.byType(Scrollable))
          .first;
      final position = tester.state<ScrollableState>(scrollable).position;
      expect(find.text('line 99'), findsOneWidget);
      await tester.tap(find.byTooltip('Auto-scroll ON'));
      await tester.pumpAndSettle();
      position.jumpTo(300);
      await tester.pumpAndSettle();
      expect(position.pixels, 300);
      scope.read(_services.notifier).publish([
        ...lines.skip(1),
        'new live line',
      ]);
      await tester.pumpAndSettle();
      expect(position.pixels, 300);
      await tester.tap(find.byTooltip('Auto-scroll OFF'));
      await tester.pumpAndSettle();
      expect(position.pixels, 0);
      expect(find.text('new live line'), findsOneWidget);
    },
  );

  testWidgets(
    'confirmed delete targets the original file even if selection changes',
    (tester) async {
      final files = FakeLogFiles()..sources = [_a, _b];
      files.onDelete = (path) async {
        files.sources = files.sources
            .where((file) => file.path != path)
            .toList();
        return true;
      };
      final scope = _scope(files);
      await _mount(tester, scope);
      await tester.tap(find.text('DELETE'));
      await tester.pumpAndSettle();
      expect(find.text('Delete Log File'), findsOneWidget);
      expect(
        find.text('Are you sure you want to delete a.log?'),
        findsOneWidget,
      );
      expect(files.deletes, isEmpty);
      scope.read(logsControllerProvider.notifier).select((
        kind: LogSourceKind.file,
        id: _b.path,
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('DELETE').last);
      await tester.pumpAndSettle();
      expect(files.deletes, [_a.path]);
      expect(find.text('File deleted successfully'), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
    },
  );

  for (final throwsError in [false, true]) {
    testWidgets(
      'delete ${throwsError ? 'failure shows the existing error' : 'absence shows no success'}',
      (tester) async {
        final files = FakeLogFiles()
          ..sources = [_a]
          ..onDelete = (_) async {
            if (throwsError) throw StateError('write denied');
            return false;
          };
        await _mount(tester, _scope(files));
        await tester.tap(find.text('DELETE'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('DELETE').last);
        await tester.pumpAndSettle();
        expect(files.deletes, [_a.path]);
        expect(find.text('File deleted successfully'), findsNothing);
        expect(
          find.text('Delete failed'),
          throwsError ? findsOneWidget : findsNothing,
        );
        if (throwsError) {
          expect(
            find.text('Could not delete the log file: Bad state: write denied'),
            findsOneWidget,
          );
        }
      },
    );
  }
}
