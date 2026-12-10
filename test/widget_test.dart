import 'dart:async';
import 'dart:io';

import 'package:dev_stack/core/config/app_config.dart';
import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/core/database/app_database_provider.dart';
import 'package:dev_stack/core/database/database_bootstrap.dart';
import 'package:dev_stack/core/security/app_http_overrides.dart';
import 'package:dev_stack/core/services/window_api.dart';
import 'package:dev_stack/features/settings/data/settings_provider.dart';
import 'package:dev_stack/features/settings/domain/app_settings.dart';
import 'package:dev_stack/main.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:window_manager/window_manager.dart';

class _StartupWindow extends Fake implements Window {
  bool minimized = true;
  final actions = <String>[];

  @override
  bool get isMinimized => minimized;

  @override
  bool get isMaximized => false;

  @override
  ListenerId addListener(FutureOr<void> Function(WindowEvent) callback) => 1;

  @override
  bool removeListener(ListenerId listenerId) => true;

  @override
  void restore() {
    minimized = false;
    actions.add('restore');
  }

  @override
  void show() => actions.add('show');

  @override
  void focus() => actions.add('focus');
}

void main() {
  late Directory support;
  late String previousDir;
  late bool previousSsl;
  late HttpOverrides? previousOverrides;

  setUp(() {
    support = Directory.systemTemp.createTempSync('devstack-startup-ui-');
    previousDir = AppConfig.baseDir;
    previousSsl = AppHttpOverrides.allowInsecureSsl;
    previousOverrides = HttpOverrides.current;
  });
  tearDown(() {
    AppConfig.initialize(baseDir: previousDir);
    AppHttpOverrides.setAllowInsecureSsl(previousSsl);
    HttpOverrides.global = previousOverrides;
    support.deleteSync(recursive: true);
  });

  testWidgets('Root providers read the bootstrapped connection', (
    WidgetTester tester,
  ) async {
    // The scope DatabaseStartup mounts must be the root of the providers: a
    // second scope above it would own settingsProvider, which then reads the
    // un-bootstrapped default and throws.
    final bootstrap = DatabaseBootstrap(
      supportDirectory: () async => support,
      defaultBaseDir: p.join(support.path, 'base'),
    );
    addTearDown(bootstrap.close);
    AppSettings? settings;
    await tester.pumpWidget(
      DatabaseStartup(
        bootstrap: bootstrap,
        ready: (_) => Consumer(
          builder: (context, ref, _) {
            settings = ref.watch(settingsProvider).value;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(settings?.baseDir, p.join(support.path, 'base'));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Startup failure reveals a hidden window once per attempt', (
    tester,
  ) async {
    Directory(p.join(support.path, AppDatabase.filename)).createSync();
    final window = _StartupWindow();
    final previousResolver = debugSetCurrentWindowResolver(() => window);
    addTearDown(() => debugSetCurrentWindowResolver(previousResolver));
    final bootstrap = DatabaseBootstrap(
      supportDirectory: () async => support,
      defaultBaseDir: p.join(support.path, 'base'),
    );
    addTearDown(bootstrap.close);
    await tester.pumpWidget(
      DatabaseStartup(
        bootstrap: bootstrap,
        ready: (_) => const SizedBox.shrink(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Retry'), findsOneWidget);
    expect(window.actions, ['restore', 'show', 'focus']);

    await tester.pump();
    expect(window.actions, ['restore', 'show', 'focus']);
    window.actions.clear();
    window.minimized = true;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(window.actions, ['restore', 'show', 'focus']);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Startup blocks consumers on failure and allows safe retry', (
    WidgetTester tester,
  ) async {
    final blocker = Directory(p.join(support.path, AppDatabase.filename))
      ..createSync();
    var readyBuilds = 0;
    final bootstrap = DatabaseBootstrap(
      supportDirectory: () async => support,
      defaultBaseDir: p.join(support.path, 'base'),
    );
    addTearDown(bootstrap.close);
    await tester.pumpWidget(
      DatabaseStartup(
        bootstrap: bootstrap,
        ready: (context) {
          readyBuilds++;
          final db = ProviderScope.containerOf(context)
              .read(appDatabaseProvider);
          expect(
            db.select('SELECT count(*) AS n FROM installed_apps').single['n'],
            0,
          );
          expect(AppConfig.baseDir, p.join(support.path, 'base'));
          return const MaterialApp(home: Text('Storage ready'));
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Could not open the local database'), findsOneWidget);
    expect(readyBuilds, 0);
    expect(AppConfig.baseDir, previousDir);
    blocker.deleteSync();
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Storage ready'), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
    expect(readyBuilds, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
