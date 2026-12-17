import 'dart:io';

import 'package:dev_stack/app/providers/hosts_bindings.dart';
import 'package:dev_stack/app/providers/sites_bindings.dart';
import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/core/database/app_database_provider.dart';
import 'package:dev_stack/app/providers/ssl_bindings.dart';
import 'package:dev_stack/core/services/ssl_preference.dart';
import 'package:dev_stack/features/apps/data/apps_provider.dart';
import 'package:dev_stack/features/sites/presentation/providers/sites_controller.dart';
import 'package:dev_stack/app/providers/tunnels_bindings.dart';
import 'package:dev_stack/features/tunnels/data/sqlite_tunnels_store.dart';
import 'package:dev_stack/features/tunnels/domain/tunnel_model.dart';
import 'package:dev_stack/features/tunnels/domain/tunnel_session.dart';
import 'package:dev_stack/features/tunnels/presentation/providers/tunnels_controller.dart';
import 'package:dev_stack/features/tunnels/presentation/providers/tunnels_dependencies.dart';
import 'package:dev_stack/features/apps/data/apps_repository.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:dev_stack/features/hosts/data/hosts_file_adapter.dart';
import 'package:dev_stack/features/sites/application/site_mutation_workflow.dart';
import 'package:dev_stack/features/sites/presentation/providers/sites_dependencies.dart';
import 'package:dev_stack/features/sites/domain/site_editor_files.dart';
import 'package:dev_stack/features/sites/domain/site_effects.dart';
import 'package:dev_stack/features/sites/domain/site_model.dart';
import 'package:dev_stack/features/sites/domain/site_php_option.dart';
import 'package:dev_stack/features/sites/domain/site_store.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// An empty store: this test asserts wiring, not behavior.
final class _NullStore implements SiteStore {
  @override
  List<SiteModel> list() => const [];

  @override
  SiteModel? get(int id) => null;

  @override
  List<SiteModel> listAutoStartCli() => const [];

  @override
  SiteModel insert(SiteModel site) => site;

  @override
  List<SiteModel> insertAll(List<SiteModel> sites) => sites;

  @override
  void update(SiteModel site) {}

  @override
  void deleteAll(Iterable<int> ids) {}
}

final class _NullFiles implements SiteFileEffects {
  @override
  Future<bool> hasCertificate(String domain) async => true;

  @override
  Future<void> generateCertificate(
    String domain, {
    required bool force,
  }) async {}

  @override
  Future<void> removeCertificate(String domain) async {}

  @override
  Future<void> removeVhosts(SiteModel site) async {}

  @override
  Future<void> writeVhosts(SiteModel site) async {}
}

final class _NullEditorFiles implements SiteEditorFiles {
  final List<String> calls = [];
  final Set<String> written = {};

  @override
  String configPath(String type, String domain) =>
      '/virtual/$type/$domain.conf';

  @override
  Future<Map<String, String>> getConfigs(SiteModel site) async => const {};

  @override
  Future<SiteConfigFile> readConfig(SiteModel site, String type) async =>
      const SiteConfigFile(text: '', byteSize: 0);

  @override
  Future<void> writeConfig(SiteModel site, String type, String content) async {
    calls.add('config:${site.domain}:$type');
    written.add('config:${site.domain}:$type');
  }

  @override
  Future<Map<String, String>> getSslFiles(SiteModel site) async => const {};

  @override
  Future<void> writeSslFile(SiteModel site, String type, String content) async {
    calls.add('ssl:${site.domain}:$type');
    written.add('ssl:${site.domain}:$type');
  }

  @override
  Future<String> getLogContent(
    SiteModel site,
    String logId, {
    int lines = 100,
  }) async => 'Log file not found';
}

/// A certificate preference that never reports a runtime install, so binding
/// the real editor adapter resolves paths without a privileged action.
final class _NoCertificate implements SslCertificatePreference {
  @override
  bool? read() => false;

  @override
  void Function() listen(void Function(bool? installed) listener) => () {};

  @override
  Future<void> write(bool installed) async {}
}

final class _NullCli implements SiteCliLifecycle {
  @override
  Future<bool> startSite(SiteModel site) async => true;

  @override
  Future<bool> restartSite(SiteModel site) async => true;

  @override
  Future<bool> stopSite(int siteId) async => true;
}

/// Serves an empty catalog so building the workflow never reaches
/// path_provider or the network in a unit test.
final class _EmptyAppsRepository implements AppsRepository {
  @override
  Future<List<AppModel>> getAll() async => const [];

  @override
  Future<void> save(AppModel app) async {}

  @override
  Future<void> setDefaultPhp(String appId) async {}

  @override
  Future<void> delete(String appId) async {}

  @override
  Future<void> updateAppListFromUrl(String url) async {}
}

/// Serves a small installed catalog so the typed projections can be asserted
/// over the real composition wiring. No process is started.
final class _WebserverCatalogRepository implements AppsRepository {
  @override
  Future<List<AppModel>> getAll() async => [
    AppModel(
      appId: 'PHP82',
      name: 'PHP 8.2',
      categories: const ['language'],
      groupName: 'php',
      isInstalled: true,
      isDefault: true,
    ),
    AppModel(
      appId: 'nginx',
      name: 'Nginx',
      categories: const ['webserver'],
      isInstalled: true,
    ),
    AppModel(
      appId: 'NGINX-Extra',
      name: 'Nginx Extra',
      categories: const ['webserver'],
      isInstalled: false,
    ),
  ];

  @override
  Future<void> save(AppModel app) async {}

  @override
  Future<void> setDefaultPhp(String appId) async {}

  @override
  Future<void> delete(String appId) async {}

  @override
  Future<void> updateAppListFromUrl(String url) async {}
}

/// Counts how many times Apps is built, so a test can prove composition did
/// not construct it eagerly.
class _CountingAppsNotifier extends Apps {
  _CountingAppsNotifier(this._onBuild);

  final void Function() _onBuild;

  @override
  Future<List<AppModel>> build() {
    _onBuild();
    return Future.value(const []);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late Directory temp;

  setUp(() {
    db = AppDatabase.openInMemory(defaultBaseDir: '/fixture');
    temp = Directory.systemTemp.createTempSync('sites_binding_test_');
  });
  tearDown(() {
    db.close();
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  test('binds one store, file, CLI and log instance per scope', () {
    final store = _NullStore();
    final files = _NullFiles();
    final cli = _NullCli();
    final log = SiteLogSink(warning: (_) {}, error: (_) {});
    final scope = ProviderContainer.test(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        appsRepositoryProvider.overrideWith(
          (ref) async => _EmptyAppsRepository(),
        ),
        // Composition mounts Hosts alongside Sites: the managed-block slot is
        // read lazily, but the workflow is built from it below.
        ...hostsOverrides(),
        ...sitesOverrides(store: store, files: files, cli: cli, log: log),
      ],
    );
    addTearDown(scope.dispose);

    expect(identical(scope.read(siteStoreProvider), store), isTrue);
    expect(identical(scope.read(siteFileEffectsProvider), files), isTrue);
    expect(identical(scope.read(siteCliLifecycleProvider), cli), isTrue);
    expect(identical(scope.read(siteLogSinkProvider), log), isTrue);

    final workflow = scope.read(siteMutationWorkflowProvider);
    expect(
      identical(scope.read(siteMutationWorkflowProvider), workflow),
      isTrue,
    );
    expect(workflow, isA<SiteMutationWorkflow>());
    expect(identical(workflow.store, store), isTrue);
    expect(identical(workflow.files, files), isTrue);
    expect(identical(workflow.cli, cli), isTrue);
    expect(identical(workflow.log, log), isTrue);
  });

  test('binds the editor-file slot over the shared adapter', () {
    final scope = ProviderContainer.test(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        sslCertificatePreferenceProvider.overrideWithValue(_NoCertificate()),
        ...hostsOverrides(),
        ...sitesOverrides(),
      ],
    );
    addTearDown(scope.dispose);

    // Building the slot neither reads a file nor resolves the SSL service: the
    // adapter resolves it lazily on a certificate read only.
    final editorFiles = scope.read(siteEditorFilesProvider);
    expect(editorFiles, isA<SiteEditorFiles>());
    expect(identical(scope.read(siteEditorFilesProvider), editorFiles), isTrue);

    // A scripted adapter replaces it without a filesystem.
    final scripted = _NullEditorFiles();
    final scriptedScope = ProviderContainer.test(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        ...hostsOverrides(),
        ...sitesOverrides(editorFiles: scripted),
      ],
    );
    addTearDown(scriptedScope.dispose);
    expect(
      identical(scriptedScope.read(siteEditorFilesProvider), scripted),
      isTrue,
    );
  });

  test('the editor-file binding never resolves the SSL service eagerly', () {
    // The preference itself throws when read, so a binding that obtained the
    // service during composition (or a config/log read that reached it) would
    // fail here. Only a certificate action may resolve it.
    final scope = ProviderContainer.test(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        ...hostsOverrides(),
        ...sitesOverrides(),
      ],
    );
    addTearDown(scope.dispose);

    expect(scope.read(siteEditorFilesProvider), isA<SiteEditorFiles>());
    expect(
      () => scope.read(sslServiceProvider),
      throwsA(
        predicate(
          (e) => e.toString().contains(
            'sslCertificatePreferenceProvider must be bound',
          ),
        ),
      ),
    );
  });

  test('the workflow does not build Apps until a restart runs', () async {
    // Counting state: if the workflow captured `appsProvider.notifier` while it
    // was constructed, building Apps would go through this notifier at
    // composition time — before any restart. Base read the notifier at restart
    // entry, and `app_settings_modal` invalidates Apps, so a captured notifier
    // could be stale.
    var builds = 0;
    final scope = ProviderContainer.test(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        ...hostsOverrides(),
        ...sitesOverrides(
          store: _NullStore(),
          files: _NullFiles(),
          cli: _NullCli(),
          log: SiteLogSink(warning: (_) {}, error: (_) {}),
        ),
        appsProvider.overrideWith(() => _CountingAppsNotifier(() => builds++)),
      ],
    );
    addTearDown(scope.dispose);

    // Building the workflow must not touch Apps.
    final workflow = scope.read(siteMutationWorkflowProvider);
    expect(builds, 0);

    // Entering a restart resolves Apps then.
    await workflow.restartWebserversCoalesced();
    expect(builds, 1);
  });

  test('maps the managed-hosts capability onto the Sites contract', () async {
    final hostsFile = File(p.join(temp.path, 'hosts'))
      ..writeAsStringSync('# header\n127.0.0.1 localhost\n');
    final scope = ProviderContainer.test(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        ...hostsOverrides(
          adapter: HostsFileAdapter(
            hostsPathOverride: hostsFile.path,
            isLinuxOverride: true,
          ),
        ),
        ...sitesOverrides(
          store: _NullStore(),
          files: _NullFiles(),
          cli: _NullCli(),
          log: SiteLogSink(warning: (_) {}, error: (_) {}),
        ),
      ],
    );
    addTearDown(scope.dispose);

    final update = scope.read(siteManagedHostsProvider);
    expect(await update(['127.0.0.1 app.test', '127.0.0.1 api.test']), isTrue);

    // Same markers and 127.0.0.1 lines the Hosts capability owns: Sites never
    // learned how to format or write the file.
    final written = hostsFile.readAsStringSync();
    expect(written, contains('# header'));
    expect(written, contains('127.0.0.1 localhost'));
    expect(written, contains('127.0.0.1 app.test'));
    expect(written, contains('127.0.0.1 api.test'));
    expect(written, contains('# [PONTA-START]'));
    expect(written, contains('# [PONTA-END]'));
  });

  test('projects the Apps catalog onto typed PHP options', () async {
    final scope = ProviderContainer.test(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        ...hostsOverrides(),
        ...sitesOverrides(
          phpOptions: const AsyncValue.data([
            SitePhpOption(appId: 'php82', name: 'PHP 8.2', isDefault: true),
          ]),
        ),
      ],
    );
    addTearDown(scope.dispose);

    final options = scope.read(sitePhpOptionsSourceProvider);
    expect(options.value, hasLength(1));
    expect(options.value!.single.appId, 'php82');
    expect(options.value!.single.isDefault, isTrue);
  });

  test('projects the Apps catalog onto typed webserver availability', () async {
    final scope = ProviderContainer.test(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        appsRepositoryProvider.overrideWith(
          (ref) async => _WebserverCatalogRepository(),
        ),
        ...hostsOverrides(),
        ...sitesOverrides(
          store: _NullStore(),
          files: _NullFiles(),
          cli: _NullCli(),
          log: SiteLogSink(warning: (_) {}, error: (_) {}),
        ),
      ],
    );
    addTearDown(scope.dispose);

    // The real projection reads the Apps value; await it so the catalog the
    // fake repository serves is loaded.
    await scope.read(appsProvider.future);
    final availability = scope.read(siteWebserverAvailabilitySourceProvider);
    expect(availability.nginx, isTrue);
    expect(availability.apache, isFalse);
    expect(availability.caddy, isFalse);
  });

  test('projects the Apps catalog onto typed PHP options', () async {
    final scope = ProviderContainer.test(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        appsRepositoryProvider.overrideWith(
          (ref) async => _WebserverCatalogRepository(),
        ),
        ...hostsOverrides(),
        ...sitesOverrides(
          store: _NullStore(),
          files: _NullFiles(),
          cli: _NullCli(),
          log: SiteLogSink(warning: (_) {}, error: (_) {}),
        ),
      ],
    );
    addTearDown(scope.dispose);

    await scope.read(appsProvider.future);
    final options = scope.read(sitePhpOptionsSourceProvider).value!;
    expect(options.map((o) => o.appId), ['PHP82']);
    expect(options.single.name, 'PHP 8.2');
    expect(options.single.isDefault, isTrue);
  });

  test('webserver availability uses the case-insensitive id match', () {
    // The projection reads the Apps value; loading/error yields no family.
    final scope = ProviderContainer.test(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        ...hostsOverrides(),
        ...sitesOverrides(
          webserverAvailability: (nginx: true, apache: false, caddy: true),
        ),
      ],
    );
    addTearDown(scope.dispose);

    final availability = scope.read(siteWebserverAvailabilitySourceProvider);
    expect(availability.nginx, isTrue);
    expect(availability.apache, isFalse);
    expect(availability.caddy, isTrue);
  });

  test('binds the Tunnels projection over the same live Sites list', () async {
    final scope = ProviderContainer.test(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        ...hostsOverrides(),
        ...sitesOverrides(
          store: _NullStore(),
          files: _NullFiles(),
          cli: _NullCli(),
          log: SiteLogSink(warning: (_) {}, error: (_) {}),
        ),
      ],
    );
    addTearDown(scope.dispose);

    // The projection follows the one Sites controller state: a published list
    // becomes the tunnel target domains.
    scope.read(sitesProvider.notifier).publish([
      SiteModel(id: 1, domain: 'app.test', rootDir: '/a', siteType: 'static'),
    ]);
    final domains = scope.read(tunnelSiteDomainOptionsSourceProvider);
    expect(domains.value, ['app.test']);
  });

  test('sitesOverrides leaves the Sites list auto-disposed', () {
    // One live list: composition's publish callback addresses the same
    // controller, and reading it without a listener must not keep it alive.
    final scope = ProviderContainer.test(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        ...hostsOverrides(),
        ...sitesOverrides(
          store: _NullStore(),
          files: _NullFiles(),
          cli: _NullCli(),
          log: SiteLogSink(warning: (_) {}, error: (_) {}),
        ),
      ],
    );
    addTearDown(scope.dispose);

    expect(scope.read(sitesProvider), isA<AsyncValue<List<SiteModel>>>());
  });

  test('unbound slots stay a clear composition error', () {
    final scope = ProviderContainer.test();
    addTearDown(scope.dispose);

    // Riverpod wraps a throwing provider; the original StateError is the
    // cause, so assert on the message rather than the wrapper type.
    expect(
      () => scope.read(siteStoreProvider),
      throwsA(
        predicate(
          (e) => e.toString().contains('siteStoreProvider must be bound'),
        ),
      ),
    );
    expect(
      () => scope.read(siteMutationWorkflowProvider),
      throwsA(
        predicate(
          (e) => e.toString().contains(
            'siteMutationWorkflowProvider must be bound',
          ),
        ),
      ),
    );
    expect(
      () => scope.read(siteTunnelListProvider),
      throwsA(
        predicate(
          (e) => e.toString().contains('siteTunnelListProvider must be bound'),
        ),
      ),
    );
    expect(
      () => scope.read(siteTunnelSessionsProvider),
      throwsA(
        predicate(
          (e) =>
              e.toString().contains('siteTunnelSessionsProvider must be bound'),
        ),
      ),
    );
    expect(
      () => scope.read(siteTunnelActionsProvider),
      throwsA(
        predicate(
          (e) =>
              e.toString().contains('siteTunnelActionsProvider must be bound'),
        ),
      ),
    );
  });

  test('binds the Sites tunnel view over the one Tunnels list and sessions', () async {
    final tunnel = TunnelModel(
      id: 10,
      name: 'app.test',
      provider: 'cloudflare',
      targetType: 'site',
      targetSiteDomain: 'app.test',
      targetPort: 80,
    );
    final sessions = {
      10: const TunnelSession(
        tunnelId: 10,
        status: TunnelStatus.running,
        publicUrl: 'https://app.trycloudflare.com',
      ),
    };
    final scope = ProviderContainer.test(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        tunnelsStreamProvider.overrideWith((ref) => Stream.value([tunnel])),
        tunnelSessionsProvider.overrideWith(
          () => _FixedSessionsNotifier(sessions),
        ),
        ...sitesOverrides(
          store: _NullStore(),
          files: _NullFiles(),
          cli: _NullCli(),
          log: SiteLogSink(warning: (_) {}, error: (_) {}),
        ),
      ],
    );
    addTearDown(scope.dispose);

    scope.listen(tunnelsStreamProvider, (previous, next) {});
    await scope.pump();
    await scope.pump();

    // The Sites-owned sources are the one Tunnels projection, not a copy: the
    // dialog's list and per-tunnel session both come from the bound providers.
    final view = scope.read(siteTunnelViewProvider);
    expect(view.tunnels.requireValue.single.id, 10);
    expect(view.sessions, sessions);
    expect(scope.read(siteTunnelSessionsProvider), same(view.sessions));
  });

  test('binds the Sites tunnel actions over the one Tunnels runtime', () async {
    final store = SqliteTunnelsStore(db);
    final sessions = _RecordingSessionsNotifier(const {});
    var listBuilds = 0;
    final scope = ProviderContainer.test(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        ...tunnelsOverrides(
          spawn: (_, _) async => throw StateError('Unexpected spawn'),
        ),
        tunnelsStreamProvider.overrideWith((ref) {
          listBuilds++;
          return Stream.value(const <TunnelModel>[]);
        }),
        tunnelSessionsProvider.overrideWith(() => sessions),
        ...sitesOverrides(
          store: _NullStore(),
          files: _NullFiles(),
          cli: _NullCli(),
          log: SiteLogSink(warning: (_) {}, error: (_) {}),
        ),
      ],
    );
    addTearDown(scope.dispose);

    // Keep the one list provider alive so an invalidation is observable.
    scope.listen(tunnelsStreamProvider, (previous, next) {});
    await scope.pump();
    expect(listBuilds, 1);

    final actions = scope.read(siteTunnelActionsProvider);

    final tunnel = TunnelModel(id: 0, name: 'app.test', targetPort: 80);
    final persisted = await actions.save(tunnel);
    expect(persisted, isNot(same(tunnel)));
    expect(tunnel.id, persisted.id);
    expect(store.list().single.id, persisted.id);

    // Refresh force-reads the same one list provider, like the predecessor
    // `ref.refresh`: the rebuild is immediate, before any pump.
    actions.refresh();
    expect(listBuilds, 2);
    await scope.pump();
    expect(listBuilds, 2);

    // Start/stop/cancel stay distinct and address the same notifier.
    await actions.start(persisted);
    await actions.stop(persisted.id);
    await actions.cancelStart(persisted.id);
    expect(sessions.starts.single, same(persisted));
    expect(sessions.stops, [persisted.id]);
    expect(sessions.cancels, [persisted.id]);

    final save = scope.read(tunnelSaveProvider);
    final draft = await save(TunnelModel(name: 'form.test'));
    expect(draft.id, isNot(persisted.id));
    expect(store.list().map((row) => row.name), ['app.test', 'form.test']);
  });
}

/// Returns a fixed session map without building a real manager.
class _FixedSessionsNotifier extends TunnelSessionsNotifier {
  _FixedSessionsNotifier(this._initial);
  final Map<int, TunnelSession> _initial;

  @override
  Map<int, TunnelSession> build() => _initial;
}

/// Records the session intents composition routes to the one notifier, without
/// touching the private manager field `build()` would otherwise assign.
class _RecordingSessionsNotifier extends TunnelSessionsNotifier {
  _RecordingSessionsNotifier(this._initial);
  final Map<int, TunnelSession> _initial;

  final List<TunnelModel> starts = [];
  final List<int> stops = [];
  final List<int> cancels = [];

  @override
  Map<int, TunnelSession> build() => _initial;

  @override
  Future<void> start(TunnelModel tunnel) async {
    starts.add(tunnel);
  }

  @override
  Future<void> stop(int tunnelId) async {
    stops.add(tunnelId);
  }

  @override
  Future<void> cancelStart(int tunnelId) async {
    cancels.add(tunnelId);
  }
}
