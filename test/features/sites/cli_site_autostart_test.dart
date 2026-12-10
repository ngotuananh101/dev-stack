import 'dart:io';

import 'package:dev_stack/core/database/app_database_provider.dart';
import 'package:dev_stack/core/services/log_service.dart';
import 'package:dev_stack/features/sites/data/cli_process_manager.dart';
import 'package:dev_stack/features/sites/data/cli_site_autostart.dart';
import 'package:dev_stack/features/sites/data/sites_provider.dart';
import 'package:dev_stack/features/sites/domain/site_model.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/features/sites/data/sqlite_sites_store.dart';

class _FakeCliProcessManager extends CliProcessManager {
  final List<int> startedIds = [];
  final Map<int, Object> failures = {};

  @override
  Future<bool> startSite(SiteModel site) async {
    final failure = failures[site.id];
    if (failure != null) throw failure;
    startedIds.add(site.id);
    return true;
  }
}

void main() {
  late AppDatabase db;
  late Directory tempDir;
  late LogService logger;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('cli_autostart_test_');
    addTearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    db = AppDatabase.openInMemory(defaultBaseDir: '/fixture');
    addTearDown(db.close);

    logger = LogService(logDir: tempDir.path);
  });

  void seed(List<SiteModel> sites) {
    SqliteSitesStore(db).insertAll(sites);
  }

  SiteModel site({
    required String domain,
    String siteType = 'cli',
    bool autoStart = true,
    String? command = 'npm run dev',
    int port = 8001,
  }) => SiteModel(
    domain: domain,
    rootDir: tempDir.path,
    siteType: siteType,
    command: siteType == 'cli' ? command : null,
    port: siteType == 'cli' ? port : null,
    autoStart: autoStart,
  );

  group('startAutoStartCliSites', () {
    test('starts only CLI sites flagged for auto-start', () async {
      seed([
        site(domain: 'vue.test'),
        site(domain: 'manual.test', autoStart: false),
        site(domain: 'php.test', siteType: 'php'),
      ]);
      final manager = _FakeCliProcessManager();

      await startAutoStartCliSites(
        store: SqliteSitesStore(db),
        manager: manager,
        logger: logger,
      );

      expect(manager.startedIds, [1]);
    });

    test('a failing site does not prevent the remaining ones', () async {
      seed([site(domain: 'broken.test'), site(domain: 'vue.test')]);
      final manager = _FakeCliProcessManager()
        ..failures[1] = StateError('Root directory does not exist');

      await startAutoStartCliSites(
        store: SqliteSitesStore(db),
        manager: manager,
        logger: logger,
      );

      expect(manager.startedIds, [2]);
    });

    test(
      'skips a CLI site with an empty command instead of throwing',
      () async {
        seed([
          site(domain: 'empty.test', command: '   '),
          site(domain: 'vue.test'),
        ]);
        final manager = _FakeCliProcessManager();

        await startAutoStartCliSites(
          store: SqliteSitesStore(db),
          manager: manager,
          logger: logger,
        );

        expect(manager.startedIds, [2]);
      },
    );

    test('building the autoDispose Sites provider starts nothing', () async {
      seed([site(domain: 'vue.test')]);
      final manager = _FakeCliProcessManager();
      final container = ProviderContainer.test(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          cliProcessManagerProvider.overrideWithValue(manager),
        ],
      );

      // The Sites tab is what builds this provider; auto-start must not
      // ride on it, or a dev server stays down until the tab is opened.
      final sites = await container.read(sitesProvider.future);
      expect(sites.map((s) => s.domain), ['vue.test']);
      await Future<void>.delayed(Duration.zero);

      expect(manager.startedIds, isEmpty);
    });
  });
}
