import 'package:dev_stack/app/providers/sites_bindings.dart';
import 'package:dev_stack/features/sites/application/site_cli_startup.dart';
import 'package:dev_stack/features/sites/presentation/providers/sites_dependencies.dart';
import 'package:dev_stack/features/sites/domain/site_effects.dart';
import 'package:dev_stack/features/sites/domain/site_model.dart';
import 'package:dev_stack/features/sites/domain/site_runtime.dart';
import 'package:dev_stack/features/sites/domain/site_store.dart';
import 'package:dev_stack/features/sites/presentation/providers/sites_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Serves a fixed auto-start list, so the workflow is exercised without SQLite.
final class _FakeStore implements SiteStore {
  _FakeStore([this.autoStart = const []]);

  List<SiteModel> autoStart;

  @override
  List<SiteModel> list() => autoStart;

  @override
  SiteModel? get(int id) => autoStart.where((s) => s.id == id).firstOrNull;

  @override
  List<SiteModel> listAutoStartCli() => autoStart;

  @override
  SiteModel insert(SiteModel site) => site;

  @override
  List<SiteModel> insertAll(List<SiteModel> sites) => sites;

  @override
  void update(SiteModel site) {}

  @override
  void deleteAll(Iterable<int> ids) {}
}

/// Records what the startup workflow actually drove, and lets a site fail.
final class _FakeCli implements SiteCliLifecycle {
  final List<int> startedIds = [];
  final Map<int, Object> failures = {};

  @override
  Future<bool> startSite(SiteModel site) async {
    final failure = failures[site.id];
    if (failure != null) throw failure;
    startedIds.add(site.id);
    return true;
  }

  @override
  Future<bool> restartSite(SiteModel site) async => true;

  @override
  Future<bool> stopSite(int siteId) async => true;
}

/// Collects the exact logger messages the workflow emits.
final class _FakeLog {
  final List<String> warnings = [];
  final List<String> errors = [];

  late final SiteLogSink sink = SiteLogSink(
    warning: warnings.add,
    error: errors.add,
  );
}

/// A runtime that would count any start if the UI watcher ever reached it.
final class _NoopRuntime implements SiteRuntime {
  int starts = 0;

  @override
  Stream<int> get statusStream => const Stream.empty();

  @override
  bool isSiteRunning(int siteId) => false;

  @override
  Future<bool> startSite(SiteModel site) async {
    starts++;
    return true;
  }

  @override
  Future<bool> stopSite(int siteId) async => true;

  @override
  Future<bool> restartSite(SiteModel site) async => true;

  @override
  List<String> getLogBuffer(int siteId) => const [];

  @override
  Stream<String> getLogStream(int siteId) => const Stream.empty();

  @override
  void clearLogs(int siteId) {}

  @override
  Future<void> openLogFile(String domain) async {}

  @override
  Future<void> openTerminal(SiteModel site) async {}
}

SiteModel site({
  int id = 0,
  required String domain,
  String siteType = 'cli',
  bool autoStart = true,
  String? command = 'npm run dev',
}) => SiteModel(
  id: id,
  domain: domain,
  rootDir: '/virtual/$domain',
  siteType: siteType,
  command: siteType == 'cli' ? command : null,
  autoStart: autoStart,
);

void main() {
  SiteCliStartup workflow(
    SiteStore store,
    SiteCliLifecycle cli,
    _FakeLog log,
  ) => SiteCliStartup(store: store, cli: cli, log: log.sink);

  group('SiteCliStartup', () {
    test('starts the auto-start CLI sites in store order', () async {
      final store = _FakeStore([
        site(id: 1, domain: 'vue.test'),
        site(id: 2, domain: 'react.test'),
      ]);
      final cli = _FakeCli();
      final log = _FakeLog();

      await workflow(store, cli, log).startAutoStartSites();

      expect(cli.startedIds, [1, 2]);
      expect(log.warnings, isEmpty);
      expect(log.errors, isEmpty);
    });

    test('a failing site does not prevent the remaining ones', () async {
      final store = _FakeStore([
        site(id: 1, domain: 'broken.test'),
        site(id: 2, domain: 'vue.test'),
      ]);
      final cli = _FakeCli()
        ..failures[1] = StateError('Root directory does not exist');
      final log = _FakeLog();

      await workflow(store, cli, log).startAutoStartSites();

      expect(cli.startedIds, [2]);
      expect(
        log.errors.single,
        'Auto-start failed for broken.test: '
        'Bad state: Root directory does not exist',
      );
      expect(log.warnings, isEmpty);
    });

    test('skips a CLI site with an empty command instead of throwing', () async {
      final store = _FakeStore([
        site(id: 1, domain: 'empty.test', command: '   '),
        site(id: 2, domain: 'vue.test'),
      ]);
      final cli = _FakeCli();
      final log = _FakeLog();

      await workflow(store, cli, log).startAutoStartSites();

      expect(cli.startedIds, [2]);
      expect(
        log.warnings.single,
        'Skipping auto-start for empty.test: no start command',
      );
      expect(log.errors, isEmpty);
    });

    test('an empty auto-start list spawns nothing', () async {
      final cli = _FakeCli();
      final log = _FakeLog();

      await workflow(_FakeStore(), cli, log).startAutoStartSites();

      expect(cli.startedIds, isEmpty);
      expect(log.warnings, isEmpty);
      expect(log.errors, isEmpty);
    });
  });

  group('sites composition', () {
    test('startup, lifecycle and UI runtime share the one manager binding', () {
      final cli = _FakeCli();
      final log = _FakeLog();
      final runtime = _NoopRuntime();
      final store = _FakeStore([site(id: 1, domain: 'vue.test')]);
      final container = ProviderContainer.test(
        overrides: [
          ...sitesOverrides(
            store: store,
            cli: cli,
            log: log.sink,
            runtime: runtime,
          ),
        ],
      );
      addTearDown(container.dispose);

      final startup = container.read(siteCliStartupProvider);
      expect(identical(startup.store, store), isTrue);
      expect(identical(startup.cli, cli), isTrue);
      expect(identical(startup.log, log.sink), isTrue);
      expect(identical(container.read(siteCliLifecycleProvider), cli), isTrue);
    });

    test('mounting the UI runtime watcher starts nothing', () async {
      final cli = _FakeCli();
      final runtime = _NoopRuntime();
      final container = ProviderContainer.test(
        overrides: [
          ...sitesOverrides(
            store: _FakeStore(),
            cli: cli,
            runtime: runtime,
          ),
        ],
      );
      addTearDown(container.dispose);

      // Reading the observed provider is what mounting the Sites screen does.
      // Auto-start must not ride on it, or a dev server stays down until the
      // tab is opened.
      expect(container.read(cliRunningSitesProvider), isEmpty);
      await Future<void>.delayed(Duration.zero);

      expect(cli.startedIds, isEmpty);
      expect(runtime.starts, 0);
    });

    test('unbound startup slot stays a clear composition error', () {
      final container = ProviderContainer.test();
      addTearDown(container.dispose);
      expect(
        () => container.read(siteCliStartupProvider),
        throwsA(
          predicate(
            (e) => e
                .toString()
                .contains('siteCliStartupProvider must be bound'),
          ),
        ),
      );
    });
  });
}
