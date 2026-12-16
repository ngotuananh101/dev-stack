import 'package:dev_stack/features/sites/application/site_mutation_workflow.dart';
import 'package:dev_stack/features/sites/domain/site_editor_files.dart';
import 'package:dev_stack/features/sites/domain/site_effects.dart';
import 'package:dev_stack/features/sites/domain/site_model.dart';
import 'package:dev_stack/features/sites/domain/site_php_option.dart';
import 'package:dev_stack/features/sites/domain/site_store.dart';
import 'package:dev_stack/features/sites/presentation/providers/sites_controller.dart';
import 'package:dev_stack/features/sites/presentation/providers/sites_dependencies.dart';
import 'package:dev_stack/features/sites/presentation/widgets/edit_site_modal.dart';
import 'package:dev_stack/shared/widgets/code_editor/config_code_editor.dart';
import 'package:material_ui/material_ui.dart';
import 'package:re_editor/re_editor.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

/// An empty store: this test asserts editor reads, not list behavior.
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

/// Binds the modal's dependency slots. Widget tests never launch a process or
/// write a real file: the mutation workflow is inert and only the editor-file
/// recorder is exercised.
List<Override> _overrides({
  required SiteEditorFiles files,
  required SiteMutationWorkflow workflow,
}) => [
  siteStoreProvider.overrideWithValue(_EmptyStore()),
  siteFileEffectsProvider.overrideWithValue(_NoFiles()),
  siteCliLifecycleProvider.overrideWithValue(_NoCli()),
  siteLogSinkProvider.overrideWithValue(
    SiteLogSink(warning: (_) {}, error: (_) {}),
  ),
  siteEditorFilesProvider.overrideWithValue(files),
  siteMutationWorkflowProvider.overrideWithValue(workflow),
  sitePhpOptionsSourceProvider.overrideWithValue(
    const AsyncValue.data([
      SitePhpOption(appId: 'php82', name: 'PHP 8.2', isDefault: true),
    ]),
  ),
  siteWebserverAvailabilitySourceProvider.overrideWithValue((
    nginx: true,
    apache: false,
    caddy: false,
  )),
];

SiteMutationWorkflow _inertWorkflow() => SiteMutationWorkflow(
  store: _EmptyStore(),
  files: _NoFiles(),
  cli: _NoCli(),
  log: SiteLogSink(warning: (_) {}, error: (_) {}),
  updateManagedHosts: (_) async => true,
  publishSites: (_) {},
  reloadWebservers: () async {},
  phpPortFor: (_) => 9000,
);

/// Records each editor read and write, so the test can prove the read happens
/// only when the editor opens and that the write reaches the same type.
final class _RecordingEditorFiles implements SiteEditorFiles {
  final List<String> reads = [];
  final List<String> writes = [];

  @override
  String configPath(String type, String domain) => '$type/$domain.conf';

  @override
  Future<Map<String, String>> getConfigs(SiteModel site) async => const {};

  @override
  Future<SiteConfigFile> readConfig(SiteModel site, String type) async {
    reads.add(type);
    return SiteConfigFile(text: 'server { $type }', byteSize: 16);
  }

  @override
  Future<void> writeConfig(SiteModel site, String type, String content) async {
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
    writes.add('ssl:${site.domain}:$type');
  }

  @override
  Future<String> getLogContent(
    SiteModel site,
    String logId, {
    int lines = 100,
  }) async => 'Log file not found';
}

SiteModel _site() => SiteModel(
  id: 1,
  domain: 'app.test',
  rootDir: '/projects/app',
  siteType: 'php',
  phpVersion: '8.2',
  useSsl: true,
);

void main() {
  testWidgets('the config editor reads lazily and saves through its type', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => tester.binding.setSurfaceSize(const Size(800, 600)));

    final files = _RecordingEditorFiles();
    final workflow = _inertWorkflow();

    await tester.pumpWidget(
      ProviderScope(
        overrides: _overrides(files: files, workflow: workflow),
        child: MaterialApp(
          home: Scaffold(body: EditSiteModal(site: _site(), onClose: () {})),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // The General tab is open: the editor has not mounted, so nothing has been
    // read from disk.
    expect(files.reads, isEmpty);

    await tester.tap(find.widgetWithText(Tab, 'Config'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // Opening the tab mounts the editor, which loads through `readConfig` with
    // the selected type.
    expect(files.reads, ['nginx']);
    expect(find.byType(ConfigCodeEditor), findsOneWidget);

    // Switching the editor's webserver type loads the matching file.
    await tester.tap(find.text('Apache'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(files.reads, ['nginx', 'apache']);

    // Saving writes through the type the editor instance was opened with.
    // Dirty the buffer so the Save button enables, exactly as a user edit
    // would.
    final controller = tester
        .widget<CodeEditor>(find.byType(CodeEditor))
        .controller!;
    controller.text = 'server { apache edited }';
    await tester.pump();

    await tester.tap(find.text('Save Changes'));
    await tester.pumpAndSettle();

    // The write is the observable editor outcome. The restart-after-write
    // contract is asserted in sites_controller_editor_files_test.dart, where
    // the coalesced workflow can fail without a modal lifecycle in the way.
    expect(files.writes, ['config:app.test:apache']);
  });

  testWidgets('a callback retained from the old type keeps loading that type', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => tester.binding.setSurfaceSize(const Size(800, 600)));

    final files = _RecordingEditorFiles();
    final workflow = _inertWorkflow();

    await tester.pumpWidget(
      ProviderScope(
        overrides: _overrides(files: files, workflow: workflow),
        child: MaterialApp(
          home: Scaffold(
            // This test invokes callbacks the UI has already replaced, so it
            // keeps the auto-disposed Sites list alive for the whole test. In
            // the app the callbacks only run from the live editor instance.
            body: Consumer(
              builder: (context, ref, _) {
                ref.watch(sitesProvider);
                return EditSiteModal(site: _site(), onClose: () {});
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(Tab, 'Config'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // The nginx instance has loaded. Hold on to the callbacks it was built
    // with: a save dispatched before a tab switch still references them.
    expect(files.reads, ['nginx']);
    final nginxLoad = tester.widget<ConfigCodeEditor>(
      find.byType(ConfigCodeEditor),
    );
    final retainedOnLoad = nginxLoad.onLoad!;
    final retainedOnSave = nginxLoad.onSave!;

    // Switch to Apache: the tab rebuilds with a new editor instance/key, so the
    // Apache file is what the current instance shows.
    await tester.tap(find.text('Apache'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(files.reads, ['nginx', 'apache']);

    // The callbacks captured by the previous build still target nginx. Without
    // the per-build capture they would read the mutable `_selectedType` and
    // silently act on Apache.
    final loaded = await retainedOnLoad();
    expect(loaded.text, contains('nginx'));
    expect(files.reads, ['nginx', 'apache', 'nginx']);
    await retainedOnSave('server { nginx edited }');
    expect(files.writes, ['config:app.test:nginx']);

    await tester.pumpAndSettle();
  });
}
