import 'dart:async';
import 'dart:io';

import 'package:dev_stack/app/providers/logs_bindings.dart';
import 'package:dev_stack/features/apps/data/apps_provider.dart';
import 'package:dev_stack/features/logs/data/local_log_files.dart';
import 'package:dev_stack/features/logs/presentation/providers/logs_controller.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:dev_stack/features/logs/presentation/logs_page.dart';
import 'package:dev_stack/shared/widgets/terminal_log_view.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _FailedApps extends Apps {
  @override
  Future<List<AppModel>> build() async {
    throw const FormatException('Missing catalog name');
  }
}

class _PendingApps extends Apps {
  final Future<List<AppModel>> pending;
  _PendingApps(this.pending);

  @override
  Future<List<AppModel>> build() => pending;
}

void main() {
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('catalog_logs_');
    File('${root.path}/2026-11-06.log')
        .writeAsStringSync('Catalog update failed: missing Redis name\n');
  });
  tearDown(() => root.deleteSync(recursive: true));

  for (final loading in [false, true]) {
    testWidgets(
      'system log files remain readable while apps are ${loading ? 'loading' : 'in error'}',
      (tester) async {
        final pending = Completer<List<AppModel>>();
        final container = ProviderContainer.test(
          retry: (retryCount, error) => null,
          overrides: [
            appsProvider.overrideWith(
              loading ? () => _PendingApps(pending.future) : _FailedApps.new,
            ),
            ...logsOverrides(
              files: LocalLogFiles(logsDirectory: () => root.path),
            ),
          ],
        );
        // Start real file IO outside the widget test's fake async zone.
        late ProviderSubscription<LogsViewState> subscription;
        await tester.runAsync(() async {
          final loaded = Completer<void>();
          subscription = container.listen(logsViewProvider, (_, view) {
            if (view.lines.contains(
                  'Catalog update failed: missing Redis name',
                ) &&
                !loaded.isCompleted) {
              loaded.complete();
            }
          }, fireImmediately: true);
          await loaded.future.timeout(const Duration(seconds: 5));
        });
        addTearDown(subscription.close);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(home: LogsPage()),
          ),
        );
        await tester.pump();

        expect(find.byType(TerminalLogView), findsOneWidget);
        final terminal = tester.widget<TerminalLogView>(
          find.byType(TerminalLogView),
        );
        expect(terminal.title, '2026-11-06.log');
        expect(terminal.lines, ['Catalog update failed: missing Redis name']);
        expect(find.text('REFRESH'), findsOneWidget);
        expect(find.text('DELETE'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
