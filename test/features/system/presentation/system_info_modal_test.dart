import 'dart:async';

import 'package:dev_stack/features/system/domain/build_info.dart';
import 'package:dev_stack/features/system/domain/system_info.dart';
import 'package:dev_stack/features/system/presentation/providers/system_info_dependencies.dart';
import 'package:dev_stack/features/system/presentation/widgets/system_info_modal.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:toastification/toastification.dart';

import '../../../core/theme/test_font_harness.dart';

SystemInfo _report(String marker) => SystemInfo(
  rawOutput: marker,
  operatingSystem: 'Linux',
  buildInfo: BuildInfo.fromValues(const {}),
  appVersion: '1.0+1',
  dartVersion: '3.14.2',
  sqliteVersion: '3.50.0',
  appPath: '/fixture',
  userDataPath: '/fixture/profile',
  generatedAt: DateTime(2026, 12, 16),
);

String _displayed(WidgetTester tester) =>
    tester.widget<SelectableText>(find.byType(SelectableText)).data!;

Future<void> _open(
  WidgetTester tester,
  Future<SystemInfo> Function() read,
) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [systemInfoReaderProvider.overrideWithValue(read)],
      child: ToastificationWrapper(
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => const SystemInfoModal(),
                ),
                child: const Text('Open diagnostics'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open diagnostics'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _refresh(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Refresh'));
  await tester.pump();
  await tester.pump();
}

void main() {
  setUpAll(() => loadThemeWithTestFonts(includeMono: true));

  testWidgets('Copy matches the current report and never copies a stale one', (
    tester,
  ) async {
    final reports = <Completer<SystemInfo>>[];
    final captured = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          captured.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    Future<SystemInfo> reader() {
      final pending = Completer<SystemInfo>();
      reports.add(pending);
      return pending.future;
    }

    await _open(tester, reader);
    reports.single.complete(_report('First report'));
    await tester.pump();
    final first = _displayed(tester);
    expect(first, contains('First report'));
    final copy = find.text('Copy to Clipboard');
    await tester.tap(copy);
    await tester.pump();
    expect(captured, [first]);
    // Let the success toast clear the header before tapping Refresh.
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();

    await _refresh(tester);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.tap(copy);
    reports[1].completeError(Exception('probe failed'));
    await tester.pump();
    expect(find.text('Error: Exception: probe failed'), findsOneWidget);
    await tester.tap(copy);
    await tester.pump(const Duration(seconds: 1));
    expect(captured, [first]);
    expect(reports, hasLength(2), reason: 'Refresh failure must not retry');

    await _refresh(tester);
    reports[2].complete(_report('Recovered report'));
    await tester.pump();
    final recovered = _displayed(tester);
    expect(recovered, contains('Recovered report'));
    await tester.tap(copy);
    await tester.pump();
    expect(captured, [first, recovered]);
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
  });

  testWidgets('initial read still retries transient failures', (tester) async {
    var reads = 0;
    await _open(tester, () async {
      if (++reads == 1) throw Exception('transient failure');
      return _report('Retried report');
    });
    await tester.pumpAndSettle();
    expect(reads, 2);
    expect(_displayed(tester), contains('Retried report'));
  });

  testWidgets('only the latest read can publish, including after reopening', (
    tester,
  ) async {
    final reads = <Completer<SystemInfo>>[];
    await _open(tester, () {
      final pending = Completer<SystemInfo>();
      reads.add(pending);
      return pending.future;
    });
    await _refresh(tester);
    await _refresh(tester);
    reads[2].complete(_report('Latest report'));
    await tester.pump();
    reads[1].completeError(Exception('old refresh failed'));
    reads[0].complete(_report('Old initial report'));
    await tester.pump(const Duration(seconds: 1));
    expect(_displayed(tester), contains('Latest report'));
    expect(reads, hasLength(3));

    await _refresh(tester);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open diagnostics'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(reads, hasLength(5));
    reads[4].complete(_report('Reopened report'));
    await tester.pump();
    reads[3].complete(_report('Closed report'));
    await tester.pump();
    expect(_displayed(tester), contains('Reopened report'));
    expect(tester.takeException(), isNull);
  });
}
