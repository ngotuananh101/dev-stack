import 'dart:async';

import 'package:dev_stack/app/providers/cron_bindings.dart';
import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/core/database/app_database_provider.dart';
import 'package:dev_stack/core/theme/app_theme.dart';
import 'package:dev_stack/features/cron/data/sqlite_cron_store.dart';
import 'package:dev_stack/features/cron/domain/cron_job.dart';
import 'package:dev_stack/features/cron/domain/cron_run.dart';
import 'package:dev_stack/features/cron/presentation/cron_page.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:toastification/toastification.dart';

/// Pumps the real page inside the production composition, with an in-memory
/// database and a controllable fake runner. No real timer or scheduler starts:
/// the page never calls `start()`, and the runner is a completer.
Future<ProviderContainer> _pumpPage(
  WidgetTester tester, {
  required AppDatabase db,
  required CronRunner runner,
}) async {
  await tester.binding.setSurfaceSize(const Size(1400, 900));
  addTearDown(() => tester.binding.setSurfaceSize(null));

  final scope = ProviderContainer.test(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      ...cronOverrides(runner: runner),
    ],
  );
  addTearDown(scope.dispose);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: scope,
      child: ToastificationWrapper(
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: const Scaffold(body: CronPage()),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return scope;
}

/// Lets an app alert finish its entry animation, which `pumpAndSettle` cannot
/// do while a run's spinner keeps animating.
Future<void> _settleDialog(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
  await tester.pump(const Duration(milliseconds: 700));
}

void main() {
  late AppDatabase db;
  late SqliteCronStore store;

  setUp(() {
    db = AppDatabase.openInMemory(defaultBaseDir: '/fixture');
    store = SqliteCronStore(db);
  });
  tearDown(() => db.close());

  CronJob seed({String name = 'nightly'}) => store.save(
    CronJob(name: name, schedule: '@daily', command: 'echo hi'),
  );

  testWidgets('Run Now on a row invokes the runner once', (tester) async {
    final job = seed();
    final gate = Completer<CronRunResult>();
    var invocations = 0;

    await _pumpPage(
      tester,
      db: db,
      runner: (_) {
        invocations++;
        return gate.future;
      },
    );

    await tester.tap(find.text('Run'));
    await tester.pump();

    expect(invocations, 1);

    gate.complete(const CronRunResult(exitCode: 0, output: 'ok'));
    await tester.pump();
    await tester.pump();
    // The row's spinner is gone once the run completes.
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(job.id, isNot(0));
  });

  testWidgets('history opened during a run shows completion in place', (
    tester,
  ) async {
    seed(name: 'watched');
    final gate = Completer<CronRunResult>();

    await _pumpPage(
      tester,
      db: db,
      runner: (_) => gate.future,
    );

    await tester.tap(find.text('Run'));
    await tester.pump();

    await tester.tap(find.byIcon(LucideIcons.history));
    await tester.pump();
    await tester.pump();
    expect(find.text('Running'), findsOneWidget);

    gate.complete(const CronRunResult(exitCode: 0, output: 'done'));
    await tester.pump();
    await tester.pump();
    await tester.pump();

    // The same dialog updates without being reopened.
    expect(find.text('Running'), findsNothing);
    expect(find.text('Success'), findsOneWidget);
  });

  testWidgets('the form closes with the saved job', (tester) async {
    await _pumpPage(
      tester,
      db: db,
      runner: (_) async => const CronRunResult(exitCode: 0, output: ''),
    );

    await tester.tap(find.text('New Job'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.widgetWithText(TextFormField, 'e.g. nightly-backup'),
      'created-from-form',
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'e.g. php artisan schedule:run'),
      'echo hi',
    );
    await tester.tap(find.text('Create Job'));
    await tester.pumpAndSettle();

    expect(find.text('New Cron Job'), findsNothing);
    expect(find.text('created-from-form'), findsOneWidget);
    final saved = store.list().single;
    expect(saved.id, isNot(0));
  });

  testWidgets('a save failure keeps the Cannot Save Job dialog', (
    tester,
  ) async {
    final existing = seed(name: 'taken');
    await _pumpPage(
      tester,
      db: db,
      runner: (_) async => const CronRunResult(exitCode: 0, output: ''),
    );

    await tester.tap(find.text('New Job'));
    await tester.pumpAndSettle();

    // The schema makes the name unique, so this second row fails at the store.
    await tester.enterText(
      find.widgetWithText(TextFormField, 'e.g. nightly-backup'),
      existing.name,
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'e.g. php artisan schedule:run'),
      'echo hi',
    );
    await tester.tap(find.text('Create Job'));
    await tester.pump();
    await _settleDialog(tester);

    expect(find.text('Cannot Save Job'), findsOneWidget);
  });

  testWidgets('editing a deleted row shows the failure dialog and stays absent', (
    tester,
  ) async {
    final job = seed(name: 'doomed');
    await _pumpPage(
      tester,
      db: db,
      runner: (_) async => const CronRunResult(exitCode: 0, output: ''),
    );

    await tester.tap(find.byIcon(LucideIcons.edit));
    await tester.pumpAndSettle();
    expect(find.text('Edit Job: doomed'), findsOneWidget);

    // The row disappears while the form sits open, as another window would do.
    store.delete(job.id);

    await tester.enterText(
      find.widgetWithText(TextFormField, 'doomed'),
      'renamed',
    );
    await tester.tap(find.text('Save Changes'));
    await tester.pump();
    await _settleDialog(tester);

    expect(find.text('Cannot Save Job'), findsOneWidget);
    expect(store.list(), isEmpty);
  });
}
