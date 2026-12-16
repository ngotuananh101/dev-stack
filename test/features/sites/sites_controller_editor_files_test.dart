import 'dart:io';

import 'package:dev_stack/features/sites/application/site_batch_creation.dart';
import 'package:dev_stack/features/sites/application/site_mutation_workflow.dart';
import 'package:dev_stack/features/sites/data/site_folder_adapter.dart';
import 'package:dev_stack/features/sites/data/site_paths.dart';
import 'package:dev_stack/features/sites/presentation/providers/sites_controller.dart';
import 'package:dev_stack/features/sites/presentation/providers/sites_dependencies.dart';
import 'package:dev_stack/features/sites/domain/site_editor_files.dart';
import 'package:dev_stack/features/sites/domain/site_effects.dart';
import 'package:dev_stack/features/sites/domain/site_folders.dart';
import 'package:dev_stack/features/sites/domain/site_model.dart';
import 'package:dev_stack/features/sites/domain/site_php_option.dart';
import 'package:dev_stack/features/sites/domain/site_store.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

final class _EmptyStore implements SiteStore {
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

final class _NoFiles implements SiteFileEffects {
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

final class _NoCli implements SiteCliLifecycle {
  @override
  Future<bool> startSite(SiteModel site) async => true;

  @override
  Future<bool> restartSite(SiteModel site) async => true;

  @override
  Future<bool> stopSite(int siteId) async => true;
}

/// Records writes and fails a scripted one, so the test can prove the restart
/// runs only after a successful write.
final class _RecordingEditorFiles implements SiteEditorFiles {
  final List<String> writes = [];
  String? failOnType;

  @override
  String configPath(String type, String domain) => '$type/$domain.conf';

  @override
  Future<Map<String, String>> getConfigs(SiteModel site) async => const {};

  @override
  Future<SiteConfigFile> readConfig(SiteModel site, String type) async =>
      const SiteConfigFile(text: '', byteSize: 0);

  @override
  Future<void> writeConfig(SiteModel site, String type, String content) async {
    if (failOnType == type) throw StateError('denied');
    writes.add('config:${site.domain}:$type');
  }

  @override
  Future<Map<String, String>> getSslFiles(SiteModel site) async => const {};

  @override
  Future<void> writeSslFile(
    SiteModel site,
    String type,
    String content,
  ) async {
    if (failOnType == type) throw StateError('denied');
    writes.add('ssl:${site.domain}:$type');
  }

  @override
  Future<String> getLogContent(
    SiteModel site,
    String logId, {
    int lines = 100,
  }) async => 'Log file not found';
}

SiteModel _site() =>
    SiteModel(domain: 'app.test', rootDir: '/srv/app', siteType: 'static');

/// Folder enumeration is the adapter's own behavior; the gateway contract
/// keeps the source iteration order and direct subfolders only.
void _expectFolderRules() {
  final temp = Directory.systemTemp.createTempSync('sites_folders_');
  addTearDown(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  for (final name in ['beta', 'alpha', 'gamma']) {
    Directory(p.join(temp.path, name)).createSync();
  }
  // A nested folder and a regular file must both be skipped.
  Directory(p.join(temp.path, 'alpha', 'nested')).createSync();
  File(p.join(temp.path, 'notes.txt')).writeAsStringSync('x');

  // The contract is the source directory's own iteration order, not a sort:
  // compare against `listSync()` filtered to directories at this level.
  final expected = [
    for (final entry in Directory(temp.path).listSync())
      if (entry is Directory) entry,
  ];
  expect(expected, hasLength(3));

  const gateway = SiteFolderAdapter();
  final folders = gateway.listDirectSubfolders(temp.path);

  expect(folders.map((f) => f.name), expected.map((e) => p.basename(e.path)));
  expect(folders.map((f) => f.path), expected.map((e) => e.path));
  expect(folders.map((f) => f.name).toSet(), {'beta', 'alpha', 'gamma'});
  expect(gateway.directoryExists(temp.path), isTrue);
  expect(gateway.directoryExists(p.join(temp.path, 'beta')), isTrue);
  expect(gateway.directoryExists(p.join(temp.path, 'missing')), isFalse);
  expect(gateway.directoryExists(p.join(temp.path, 'notes.txt')), isFalse);
}

void main() {
  late _RecordingEditorFiles files;
  late List<String> writesWhenRestarted;
  late int restarts;

  ProviderContainer container() {
    final log = SiteLogSink(warning: (_) {}, error: (_) {});
    final workflow = SiteMutationWorkflow(
      store: _EmptyStore(),
      files: _NoFiles(),
      cli: _NoCli(),
      log: log,
      updateManagedHosts: (_) async => true,
      publishSites: (_) {},
      reloadWebservers: () async {
        restarts++;
        writesWhenRestarted.addAll(files.writes);
      },
      phpPortFor: (_) => 9000,
    );
    return ProviderContainer.test(
      overrides: [
        siteStoreProvider.overrideWithValue(_EmptyStore()),
        siteFileEffectsProvider.overrideWithValue(_NoFiles()),
        siteCliLifecycleProvider.overrideWithValue(_NoCli()),
        siteLogSinkProvider.overrideWithValue(log),
        siteEditorFilesProvider.overrideWithValue(files),
        siteMutationWorkflowProvider.overrideWithValue(workflow),
      ],
    );
  }

  setUp(() {
    files = _RecordingEditorFiles();
    writesWhenRestarted = [];
    restarts = 0;
  });

  test('saveConfig writes through the port, then restarts once', () async {
    final scope = container();
    addTearDown(scope.dispose);

    await scope.read(sitesProvider.notifier).saveConfig(
      _site(),
      'nginx',
      'server {}\n',
    );

    expect(files.writes, ['config:app.test:nginx']);
    expect(restarts, 1);
    expect(writesWhenRestarted, ['config:app.test:nginx']);
  });

  test('saveSslFile writes through the port, then restarts once', () async {
    final scope = container();
    addTearDown(scope.dispose);

    await scope.read(sitesProvider.notifier).saveSslFile(
      _site(),
      'cert',
      'CERT',
    );

    expect(files.writes, ['ssl:app.test:cert']);
    expect(restarts, 1);
    expect(writesWhenRestarted, ['ssl:app.test:cert']);
  });

  test('a failed write propagates and never restarts', () async {
    files.failOnType = 'nginx';
    final scope = container();
    addTearDown(scope.dispose);

    await expectLater(
      scope.read(sitesProvider.notifier).saveConfig(_site(), 'nginx', 'x'),
      throwsA(isA<StateError>()),
    );
    expect(files.writes, isEmpty);
    expect(restarts, 0);
  });

  test('a failed certificate write propagates and never restarts', () async {
    files.failOnType = 'key';
    final scope = container();
    addTearDown(scope.dispose);

    await expectLater(
      scope.read(sitesProvider.notifier).saveSslFile(_site(), 'key', 'x'),
      throwsA(isA<StateError>()),
    );
    expect(files.writes, isEmpty);
    expect(restarts, 0);
  });

  test('saveConfig reaches the workflow restart exactly once', () async {
    // Proves the modal's save intent still ends in the shared coalesced
    // restart path (the same port the editor's onSave calls).
    final scope = container();
    addTearDown(scope.dispose);

    await scope.read(sitesProvider.notifier).saveConfig(
      _site(),
      'apache',
      'server {}',
    );

    expect(files.writes, ['config:app.test:apache']);
    expect(restarts, 1);
  });

  test('pins config and log paths from the one path helper', () {
    // The editor sidebar and the log reader resolve the same managed paths;
    // both expressions now come from site_paths.dart.
    expect(
      siteVhostConfigPath('nginx', 'app.test'),
      endsWith('nginx/app.test.conf'),
    );
    expect(siteLogsDirFor('app.test'), endsWith('logs/app.test'));
    expect(
      siteLogFileFor('app.test', 'nginx_access').path,
      endsWith('logs/app.test/nginx_access.log'),
    );
    expect(
      siteLogFileFor('app.test', 'caddy_error').path,
      endsWith('logs/caddy_error.log'),
    );
    expect(
      siteEditableWebserverTypes,
      {'nginx', 'apache', 'caddy'},
    );
  });

  test('reads delegate to the one editor-file slot', () async {
    final scope = container();
    addTearDown(scope.dispose);

    final sites = scope.read(sitesProvider.notifier);
    expect(await sites.getConfigs(_site()), isEmpty);
    expect(
      (await sites.readConfig(_site(), 'nginx')).text,
      isEmpty,
    );
    expect(await sites.getSslFiles(_site()), isEmpty);
    expect(await sites.getLogContent(_site(), 'nginx_access'), 'Log file not found');
    expect(files.writes, isEmpty);
    expect(restarts, 0);
  });

  test('folder enumeration keeps direct subfolders in source order', () {
    _expectFolderRules();
  });

  test('batch PHP priority picks default, then first, then static', () {
    // The batch planner's priority is the existing one.
    expect(defaultBatchPhpAppId(const []), 'static');
    expect(
      defaultBatchPhpAppId(const [
        SitePhpOption(appId: 'php82', name: 'PHP 8.2', isDefault: false),
        SitePhpOption(appId: 'php83', name: 'PHP 8.3', isDefault: false),
      ]),
      'php82',
    );
    expect(
      defaultBatchPhpAppId(const [
        SitePhpOption(appId: 'php82', name: 'PHP 8.2', isDefault: false),
        SitePhpOption(appId: 'php83', name: 'PHP 8.3', isDefault: true),
      ]),
      'php83',
    );
  });

  test('batch specs keep php type, SSL and the template substitution', () {
    final specs = buildBatchSiteSpecs(
      folders: const [
        SiteFolder(name: 'alpha', path: '/projects/alpha'),
        SiteFolder(name: 'beta', path: '/projects/beta'),
      ],
      template: '[site-name].test',
      phpAppId: 'static',
    );

    expect(specs, hasLength(2));
    expect(specs.first.domain, 'alpha.test');
    expect(specs.first.rootDir, '/projects/alpha');
    expect(specs.first.siteType, 'php');
    expect(specs.first.phpAppId, 'static');
    expect(specs.first.useSsl, isTrue);
    expect(specs.last.domain, 'beta.test');
    expect(specs.last.useSsl, isTrue);
  });

  test('an empty PHP catalog still creates php sites as static', () {
    // The controller reads the typed projection; an empty one must not crash
    // and must fall back to `static` while keeping the site type unchanged.
    final scope = container();
    addTearDown(scope.dispose);
    expect(defaultBatchPhpAppId(const []), 'static');
    expect(
      buildBatchSiteSpecs(
        folders: const [SiteFolder(name: 'solo', path: '/projects/solo')],
        template: '{name}.test',
        phpAppId: defaultBatchPhpAppId(const []),
      ).single.siteType,
      'php',
    );
  });
}
