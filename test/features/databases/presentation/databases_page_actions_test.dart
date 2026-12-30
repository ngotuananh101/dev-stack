import 'dart:async';

import 'dart:io';

import 'package:dev_stack/app/providers/apps_bindings.dart';
import 'package:dev_stack/app/providers/databases_bindings.dart';
import 'package:dev_stack/features/databases/domain/database_runtime.dart';
import 'package:dev_stack/features/databases/presentation/providers/database_runtime.dart';
import 'package:dev_stack/core/services/log_service.dart';
import 'package:dev_stack/core/services/path_service.dart';
import 'package:dev_stack/core/theme/app_colors.dart';
import 'package:dev_stack/features/apps/data/app_launcher.dart';
import 'package:dev_stack/features/apps/data/app_service_manager.dart';
import 'package:dev_stack/features/apps/data/apps_provider.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:dev_stack/features/databases/presentation/providers/databases_controller.dart';
import 'package:dev_stack/features/databases/domain/database_record.dart';
import 'package:dev_stack/features/databases/domain/database_records.dart';
import 'package:dev_stack/shared/widgets/compact_pagination.dart';
import 'package:dev_stack/features/databases/presentation/databases_page.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../helpers/offline_app_ports.dart';

class _Runtime implements DatabaseRuntime {
  final calls = <String>[];
  @override
  Future<void> openPhpMyAdmin() async => calls.add('open:phpMyAdmin');
  @override
  Future<void> startService(AppModel app) async =>
      calls.add('start:${app.appId}');
  @override
  Future<void> stopService(AppModel app) async =>
      calls.add('stop:${app.appId}');
  @override
  Future<void> restartService(AppModel app) async =>
      calls.add('restart:${app.appId}');
  @override
  Future<void> openApp(AppModel app) async => calls.add('open:${app.appId}');
  @override
  void clearError() => calls.add('clear');
}

class _StaticAppsNotifier extends Apps {
  final List<AppModel> _apps;
  _StaticAppsNotifier(this._apps);

  @override
  Future<List<AppModel>> build() => Future.value(_apps);
}

/// Binds the runtime slots an Apps action resolves.
///
/// `DatabasesPage`'s Compass button calls the real `Apps.openApp`, which reads
/// the composition-bound runtime workflow plus the repository, service,
/// installer and path adapters. The offline stand-ins keep that call away from
/// a database, process or host path while leaving the action itself real.
List<Override> _appsRuntimeOverrides(
  List<AppModel> apps, {
  AppLauncher? launcher,
}) => [
  ...databasesOverrides(),
  ...appsOverrides(logInfo: (_) {}),
  appsRepositoryProvider.overrideWith(
    (ref) async => StaticAppsRepository(apps),
  ),
  appServiceManagerProvider.overrideWithValue(StaticAppServiceManager()),
  appInstallerServiceProvider.overrideWithValue(const StaticAppInstaller()),
  pathServiceProvider.overrideWithValue(PathService(LogService())),
  if (launcher != null) appLauncherProvider.overrideWithValue(launcher),
];

class _DelayedRecords extends Fake implements DatabaseRecords {
  final refresh = Completer<List<DatabaseRecord>>();
  final rows = List.generate(
    30,
    (i) => DatabaseRecord()
      ..name = 'row_$i'
      ..engineAppId = 'mysql'
      ..username = 'user'
      ..password = ''
      ..createdAt = DateTime.utc(2026),
  );
  var initial = true;

  @override
  Future<List<DatabaseRecord>> list(String engineId) async {
    if (!initial) return refresh.future;
    initial = false;
    return rows;
  }
}

class _SelectedRecords extends Databases {
  @override
  Future<void> fetchByEngine(String engineAppId) async {
    state = AsyncData([
      DatabaseRecord()
        ..name = 'row_$engineAppId'
        ..engineAppId = engineAppId
        ..username = 'user'
        ..password = ''
        ..createdAt = DateTime.utc(2026),
    ]);
  }
}

class _StaticDatabasesNotifier extends Databases {
  @override
  FutureOr<List<DatabaseRecord>> build() => [];

  @override
  Future<void> fetchByEngine(String engineAppId) async {
    state = const AsyncValue.data([]);
  }
}

AppModel _engine(String id, String name) => AppModel(
  appId: id,
  name: name,
  categories: ['database'],
  isInstalled: true,
  status: 'installed',
  installedVersion: '1.0.0',
);

AppModel _phpMyAdmin() => AppModel(
  appId: 'phpMyAdmin',
  name: 'phpMyAdmin',
  categories: ['tool'],
  isInstalled: true,
  status: 'installed',
);

Future<void> _pumpPage(
  WidgetTester tester, {
  required AppModel engine,
  required bool phpMyAdminInstalled,
  List<AppModel> extraApps = const [],
  AppLauncher? launcher,
  ProviderContainer? container,
}) async {
  await tester.binding.setSurfaceSize(const Size(1400, 900));
  addTearDown(() => tester.binding.setSurfaceSize(null));

  final apps = <AppModel>[
    engine,
    ...extraApps,
    if (phpMyAdminInstalled) _phpMyAdmin(),
  ];
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container:
          container ??
          ProviderContainer.test(
            overrides: [
              appsProvider.overrideWith(() => _StaticAppsNotifier(apps)),
              databasesProvider.overrideWith(_StaticDatabasesNotifier.new),
              ..._appsRuntimeOverrides(apps, launcher: launcher),
            ],
          ),
      child: const MaterialApp(home: Scaffold(body: DatabasesPage())),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => TestWidgetsFlutterBinding.ensureInitialized());

  testWidgets('SQL retains page through a delayed refresh of the same engine', (
    tester,
  ) async {
    final mysql = _engine('mysql', 'MySQL');
    final records = _DelayedRecords();
    final container = ProviderContainer.test(
      overrides: [
        databaseAppsProvider.overrideWithValue(AsyncData([mysql])),
        databaseErrorProvider.overrideWithValue(null),
        databaseRecordsProvider.overrideWithValue(records),
      ],
    );
    await _pumpPage(
      tester,
      engine: mysql,
      phpMyAdminInstalled: false,
      container: container,
    );
    await tester.tap(find.byIcon(Icons.chevron_right));
    await tester.pumpAndSettle();
    final pending = container
        .read(databasesProvider.notifier)
        .fetchByEngine('mysql');
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.textContaining('row_'), findsNothing);
    records.refresh.complete(records.rows);
    await tester.pumpAndSettle();
    await pending;
    expect(
      tester
          .widget<CompactPagination>(find.byType(CompactPagination))
          .currentPage,
      2,
    );
  });

  testWidgets(
    'removing the selected engine loads records for its replacement',
    (tester) async {
      final mysql = _engine('mysql', 'MySQL');
      final postgres = _engine('postgresql', 'Postgres');
      var engines = [mysql, postgres];
      final container = ProviderContainer.test(
        overrides: [
          databaseAppsProvider.overrideWith((_) => AsyncData(engines)),
          databaseErrorProvider.overrideWithValue(null),
          databasesProvider.overrideWith(_SelectedRecords.new),
        ],
      );
      await _pumpPage(
        tester,
        engine: mysql,
        phpMyAdminInstalled: false,
        container: container,
      );
      expect(find.text('row_mysql'), findsOneWidget);
      engines = [postgres];
      container.invalidate(databaseAppsProvider);
      await tester.pumpAndSettle();
      expect(find.text('row_mysql'), findsNothing);
      expect(find.text('row_postgresql'), findsOneWidget);
    },
  );

  for (final running in [false, true]) {
    testWidgets(
      'routes service and helper intents without Apps wiring (running: $running)',
      (tester) async {
        final runtime = _Runtime();
        final mysql = _engine('mysql', 'MySQL')
          ..categories = ['Database']
          ..serviceStatus = running ? 'running' : 'stopped';
        final apps = [
          _engine('postgresql', 'Postgres')..isInstalled = false,
          mysql,
          _phpMyAdmin(),
          _engine('heidisql', 'HeidiSQL')..categories = ['tool'],
        ];
        final container = ProviderContainer.test(
          overrides: [
            databaseAppsProvider.overrideWithValue(AsyncData(apps)),
            databaseRuntimeProvider.overrideWithValue(runtime),
            databaseErrorProvider.overrideWithValue(null),
            databasesProvider.overrideWith(_StaticDatabasesNotifier.new),
          ],
        );
        await _pumpPage(
          tester,
          engine: mysql,
          phpMyAdminInstalled: false,
          container: container,
        );
        expect(container.read(installedDatabaseEnginesProvider).requireValue, [
          mysql,
        ]);
        await tester.tap(find.text('phpMyAdmin'));
        expect(runtime.calls, ['open:phpMyAdmin']);
        await tester.tap(find.text('HeidiSQL'));
        await tester.tap(find.byTooltip('Service Control'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(running ? 'Stop Service' : 'Start Service'));
        await tester.pumpAndSettle();
        expect(runtime.calls, [
          'open:phpMyAdmin',
          'open:heidisql',
          running ? 'stop:mysql' : 'start:mysql',
        ]);
        if (running) {
          await tester.tap(find.byTooltip('Service Control'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Restart Service'));
          await tester.pumpAndSettle();
          expect(runtime.calls.last, 'restart:mysql');
        }
      },
    );
  }

  group('DatabasesPage Compass launch error', () {
    testWidgets('shows launch failure when opening installed Compass', (
      tester,
    ) async {
      final root = Directory.systemTemp.createTempSync('compass_db_error_');
      addTearDown(() => root.deleteSync(recursive: true));
      final executable = File('${root.path}/MongoDB Compass')
        ..createSync(recursive: true);
      final compass = AppModel(
        appId: 'mongodb-compass',
        name: 'MongoDB Compass',
        categories: const ['tool'],
        isInstalled: true,
        status: 'installed',
        execFilePath: executable.path,
      );
      final launcher = AppLauncher(
        isLinux: true,
        startDetached: (path, _, _) async =>
            throw ProcessException(path, const [], 'permission denied'),
      );
      final container = ProviderContainer.test(
        overrides: [
          appsProvider.overrideWith(
            () => _StaticAppsNotifier([_engine('mongodb', 'MongoDB'), compass]),
          ),
          databasesProvider.overrideWith(_StaticDatabasesNotifier.new),
          ..._appsRuntimeOverrides([
            _engine('mongodb', 'MongoDB'),
            compass,
          ], launcher: launcher),
        ],
      );
      await _pumpPage(
        tester,
        engine: _engine('mongodb', 'MongoDB'),
        phpMyAdminInstalled: false,
        extraApps: [compass],
        launcher: launcher,
        container: container,
      );

      // The button callback intentionally does not await the notifier Future;
      // give the real file check and launcher failure time to complete outside
      // the widget test's fake-async zone.
      await tester.runAsync(() async {
        await tester.tap(find.text('Open MongoDB Compass'));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();

      expect(container.read(databaseErrorProvider), isNull);
      expect(
        find.textContaining('Failed to open MongoDB Compass:'),
        findsOneWidget,
      );
      expect(find.textContaining('permission denied'), findsOneWidget);
    });
  });

  group('DatabasesPage phpMyAdmin action button', () {
    testWidgets('hidden for PostgreSQL even when phpMyAdmin is installed', (
      tester,
    ) async {
      await _pumpPage(
        tester,
        engine: _engine('postgresql', 'PostgreSQL'),
        phpMyAdminInstalled: true,
      );

      expect(find.text('PostgreSQL'), findsWidgets);
      expect(find.text('phpMyAdmin'), findsNothing);
    });

    testWidgets('hidden for Meilisearch even when phpMyAdmin is installed', (
      tester,
    ) async {
      await _pumpPage(
        tester,
        engine: _engine('meilisearch', 'Meilisearch'),
        phpMyAdminInstalled: true,
      );

      expect(find.text('phpMyAdmin'), findsNothing);
    });

    testWidgets('shown for MySQL when phpMyAdmin is installed', (tester) async {
      await _pumpPage(
        tester,
        engine: _engine('mysql', 'MySQL'),
        phpMyAdminInstalled: true,
      );

      expect(find.text('phpMyAdmin'), findsOneWidget);
    });

    testWidgets('shown for MariaDB when phpMyAdmin is installed', (
      tester,
    ) async {
      await _pumpPage(
        tester,
        engine: _engine('mariadb', 'MariaDB'),
        phpMyAdminInstalled: true,
      );

      expect(find.text('phpMyAdmin'), findsOneWidget);
    });

    testWidgets('hidden for MySQL when phpMyAdmin is not installed', (
      tester,
    ) async {
      await _pumpPage(
        tester,
        engine: _engine('mysql', 'MySQL'),
        phpMyAdminInstalled: false,
      );

      expect(find.text('phpMyAdmin'), findsNothing);
    });
  });

  for (final engine in [_engine('mysql', 'MySQL'), _engine('redis', 'Redis')]) {
    testWidgets('${engine.name} search has a dim placeholder', (tester) async {
      await _pumpPage(tester, engine: engine, phpMyAdminInstalled: false);

      final hint = engine.appId == 'redis' ? 'Search key' : 'Database search';
      final searchFinder = find.byWidgetPredicate(
        (widget) => widget is TextField && widget.decoration?.hintText == hint,
      );
      final field = tester.widget<TextField>(searchFinder);
      expect(field.decoration?.hintStyle?.color, const Color(0x59FFFFFF));
      expect(field.style?.color, AppColors.textPrimary);
      expect((field.decoration?.prefixIcon as Icon).color, AppColors.textMuted);
    });
  }

  group('DatabasesPage narrow toolbar', () {
    testWidgets('fits a narrow window without an overflow', (tester) async {
      await tester.binding.setSurfaceSize(const Size(560, 720));
      addTearDown(() => tester.binding.setSurfaceSize(const Size(800, 600)));

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ...databasesOverrides(),
            appsProvider.overrideWith(
              () => _StaticAppsNotifier([
                _engine('mysql', 'MySQL'),
                _phpMyAdmin(),
              ]),
            ),
            databasesProvider.overrideWith(_StaticDatabasesNotifier.new),
          ],
          child: const MaterialApp(home: Scaffold(body: DatabasesPage())),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);

      final searchWidth = tester.getSize(find.byType(TextField).first).width;
      expect(searchWidth, lessThan(280));
      expect(find.text('Add DB'), findsOneWidget);
      expect(find.text('phpMyAdmin'), findsOneWidget);
    });
  });
}
