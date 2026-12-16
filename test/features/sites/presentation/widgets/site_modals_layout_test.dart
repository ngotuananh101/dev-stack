import 'package:dev_stack/core/services/ssl_bindings.dart';
import 'package:dev_stack/core/services/ssl_preference.dart';
import 'package:dev_stack/core/theme/app_colors.dart';
import 'package:dev_stack/features/sites/presentation/providers/sites_dependencies.dart';
import 'package:dev_stack/features/sites/domain/site_editor_files.dart';
import 'package:dev_stack/features/sites/domain/site_effects.dart';
import 'package:dev_stack/features/sites/domain/site_model.dart';
import 'package:dev_stack/features/sites/domain/site_php_option.dart';
import 'package:dev_stack/features/sites/domain/site_store.dart';
import 'package:dev_stack/features/sites/domain/site_webserver_availability.dart';
import 'package:dev_stack/features/sites/presentation/widgets/add_site_modal.dart';
import 'package:dev_stack/features/sites/presentation/widgets/edit_site_modal.dart';
import 'package:dev_stack/shared/utils/modal_sizing.dart';
import 'package:dev_stack/shared/widgets/code_editor/config_code_editor.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

/// The certificate preference seam, bound so the modal can read a cert path
/// without the whole app composition. No privileged action runs here.
class _NoCertificate implements SslCertificatePreference {
  @override
  bool? read() => false;

  @override
  void Function() listen(void Function(bool? installed) listener) => () {};

  @override
  Future<void> write(bool installed) async {}
}

/// A read-only editor-file port: the modals only need their reads to resolve,
/// and this test asserts rendering, not file I/O.
final class _NoEditorFiles implements SiteEditorFiles {
  @override
  String configPath(String type, String domain) => '$type/$domain.conf';

  @override
  Future<Map<String, String>> getConfigs(SiteModel site) async => const {};

  @override
  Future<SiteConfigFile> readConfig(SiteModel site, String type) async =>
      const SiteConfigFile(text: '', byteSize: 0);

  @override
  Future<void> writeConfig(SiteModel site, String type, String content) async {}

  @override
  Future<Map<String, String>> getSslFiles(SiteModel site) async => const {};

  @override
  Future<void> writeSslFile(
    SiteModel site,
    String type,
    String content,
  ) async {}

  @override
  Future<String> getLogContent(
    SiteModel site,
    String logId, {
    int lines = 100,
  }) async => 'Log file not found';
}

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

final class _NoFileEffects implements SiteFileEffects {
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

/// Binds the Sites slots the edit modal reads through its provider.
List<Override> _sitesSlots() => [
  siteStoreProvider.overrideWithValue(_EmptyStore()),
  siteFileEffectsProvider.overrideWithValue(_NoFileEffects()),
  siteCliLifecycleProvider.overrideWithValue(_NoCli()),
  siteLogSinkProvider.overrideWithValue(
    SiteLogSink(warning: (_) {}, error: (_) {}),
  ),
  siteManagedHostsProvider.overrideWithValue((_) async => true),
  siteEditorFilesProvider.overrideWithValue(_NoEditorFiles()),
];

/// The typed PHP projection the forms read; an empty catalog keeps the form
/// rendering while the selected version stays unset.
AsyncValue<List<SitePhpOption>> _phpOptions() =>
    const AsyncValue.data(<SitePhpOption>[]);

/// The typed webserver projection the Logs tab reads.
SiteWebserverAvailability _availability({
  bool nginx = false,
  bool apache = false,
  bool caddy = false,
}) => (nginx: nginx, apache: apache, caddy: caddy);

/// Sets the window the test renders into. [MediaQuery] reads its size from the
/// view (not from `setSurfaceSize`), so the responsive modal width is driven
/// by these two fields.
void _setWindow(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

SiteModel _site() => SiteModel(
  id: 1,
  domain: 'my-project.test',
  rootDir: '/projects/my-project',
  siteType: 'php',
  phpVersion: '8.2',
  useSsl: true,
);

Finder _surfaceContainerFinder() => find.byWidgetPredicate(
  (w) =>
      w is Container &&
      (w.decoration is BoxDecoration) &&
      (w.decoration as BoxDecoration).color == AppColors.surface,
);

void main() {
  testWidgets(
    'AddSiteModal and EditSiteModal share a unified responsive width',
    (tester) async {
      _setWindow(tester, const Size(1920, 1080));

      // 1. Check AddSiteModal
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ..._sitesSlots(),
            sitePhpOptionsSourceProvider.overrideWithValue(_phpOptions()),
            siteWebserverAvailabilitySourceProvider.overrideWithValue(
              _availability(),
            ),
            sslCertificatePreferenceProvider.overrideWithValue(
              _NoCertificate(),
            ),
          ],
          child: const MaterialApp(home: Scaffold(body: AddSiteModal())),
        ),
      );
      await tester.pumpAndSettle();

      final addContainerFinder = _surfaceContainerFinder();
      expect(addContainerFinder, findsWidgets);
      final addModalContainer = tester.widget<Container>(
        addContainerFinder.first,
      );
      expect(addModalContainer.constraints?.maxWidth ?? 0, kModalWidthXl);
      expect(
        (addModalContainer.decoration as BoxDecoration).color,
        AppColors.surface,
      );

      // 2. Check EditSiteModal
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ..._sitesSlots(),
            sitePhpOptionsSourceProvider.overrideWithValue(_phpOptions()),
            siteWebserverAvailabilitySourceProvider.overrideWithValue(
              _availability(),
            ),
            sslCertificatePreferenceProvider.overrideWithValue(
              _NoCertificate(),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: EditSiteModal(site: _site(), onClose: () {}),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(Dialog), findsOneWidget);

      final editContainerFinder = _surfaceContainerFinder();
      expect(editContainerFinder, findsWidgets);
      final editModalContainer = tester.widget<Container>(
        editContainerFinder.first,
      );
      // Same computed width as AddSiteModal at the same window — the modals
      // stay visually unified while both tracking the window size.
      expect(editModalContainer.constraints?.maxWidth ?? 0, kModalWidthXl);
      expect(
        (editModalContainer.decoration as BoxDecoration).color,
        AppColors.surface,
      );

      // Verify all 4 tabs switch without overflow
      expect(find.widgetWithText(Tab, 'General'), findsOneWidget);
      expect(find.widgetWithText(Tab, 'Config'), findsOneWidget);
      expect(find.widgetWithText(Tab, 'SSL'), findsOneWidget);
      expect(find.widgetWithText(Tab, 'Logs'), findsOneWidget);

      // Switch to Config tab
      await tester.tap(find.widgetWithText(Tab, 'Config'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      expect(find.byType(ConfigCodeEditor), findsOneWidget);

      // Switch to SSL tab
      await tester.tap(find.widgetWithText(Tab, 'SSL'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);
      expect(find.text('Certificate'), findsOneWidget);
      expect(find.text('Private Key'), findsOneWidget);
      expect(find.text('Regenerate SSL'), findsOneWidget);
      expect(find.text('Save Changes'), findsOneWidget);

      // Switch to Logs tab
      await tester.tap(find.widgetWithText(Tab, 'Logs'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);
      expect(find.byType(ConfigCodeEditor), findsOneWidget);
    },
  );

  testWidgets('EditSiteModal Logs editor is wider than the old 620px modal', (
    tester,
  ) async {
    _setWindow(tester, const Size(1920, 1080));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ..._sitesSlots(),
          sitePhpOptionsSourceProvider.overrideWithValue(_phpOptions()),
            siteWebserverAvailabilitySourceProvider.overrideWithValue(
              _availability(),
            ),
          sslCertificatePreferenceProvider.overrideWithValue(_NoCertificate()),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: EditSiteModal(site: _site(), onClose: () {}),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(Tab, 'Logs'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);

    final editorWidth = tester.getSize(find.byType(ConfigCodeEditor)).width;
    expect(
      editorWidth,
      greaterThan(620),
      reason: 'a wide window must give the logs editor more than the old width',
    );
  });

  testWidgets('EditSiteModal fits without overflow on a narrow window', (
    tester,
  ) async {
    const window = Size(700, 800);
    _setWindow(tester, window);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ..._sitesSlots(),
          sitePhpOptionsSourceProvider.overrideWithValue(_phpOptions()),
            siteWebserverAvailabilitySourceProvider.overrideWithValue(
              _availability(),
            ),
          sslCertificatePreferenceProvider.overrideWithValue(_NoCertificate()),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: EditSiteModal(site: _site(), onClose: () {}),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final modalWidth = tester.getSize(_surfaceContainerFinder().first).width;
    expect(
      modalWidth,
      lessThanOrEqualTo(window.width - kModalInsetPadding.horizontal),
    );

    await tester.tap(find.widgetWithText(Tab, 'Logs'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'EditSiteModal Logs tab displays only logs of installed webserver',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1080, 720));
      addTearDown(() => tester.binding.setSurfaceSize(const Size(800, 600)));

      final site = SiteModel(
        id: 1,
        domain: 'my-project.test',
        rootDir: '/projects/my-project',
        siteType: 'php',
        phpVersion: '8.2',
        useSsl: true,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ..._sitesSlots(),
            sitePhpOptionsSourceProvider.overrideWithValue(_phpOptions()),
            siteWebserverAvailabilitySourceProvider.overrideWithValue(
              _availability(nginx: true),
            ),
            sslCertificatePreferenceProvider.overrideWithValue(
              _NoCertificate(),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: EditSiteModal(site: site, onClose: () {}),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Switch to Logs tab
      await tester.tap(find.widgetWithText(Tab, 'Logs'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);

      // Should only have Nginx logs
      expect(find.text('Nginx Access'), findsOneWidget);
      expect(find.text('Nginx Error'), findsOneWidget);
      expect(find.text('Apache Access'), findsNothing);
      expect(find.text('Caddy Access'), findsNothing);
      expect(find.byType(ConfigCodeEditor), findsOneWidget);
      expect(find.text('nginx_access.log'), findsOneWidget);

      // Switching between Nginx Access and Nginx Error works
      await tester.tap(find.text('Nginx Error'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      expect(find.text('nginx_error.log'), findsOneWidget);
    },
  );

  testWidgets(
    'EditSiteModal Logs tab displays only Apache logs when only Apache is installed',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1080, 720));
      addTearDown(() => tester.binding.setSurfaceSize(const Size(800, 600)));

      final site = SiteModel(
        id: 1,
        domain: 'my-project.test',
        rootDir: '/projects/my-project',
        siteType: 'php',
        phpVersion: '8.2',
        useSsl: true,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ..._sitesSlots(),
            sitePhpOptionsSourceProvider.overrideWithValue(_phpOptions()),
            siteWebserverAvailabilitySourceProvider.overrideWithValue(
              _availability(apache: true),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: EditSiteModal(site: site, onClose: () {}),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Switch to Logs tab
      await tester.tap(find.widgetWithText(Tab, 'Logs'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);

      // Should only have Apache logs
      expect(find.text('Apache Access'), findsOneWidget);
      expect(find.text('Apache Error'), findsOneWidget);
      expect(find.text('Nginx Access'), findsNothing);
      expect(find.text('Caddy Access'), findsNothing);
      expect(find.byType(ConfigCodeEditor), findsOneWidget);
      expect(find.text('apache_access.log'), findsOneWidget);
    },
  );

  testWidgets(
    'EditSiteModal Config tab switches between webservers in CodeEditor',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1080, 720));
      addTearDown(() => tester.binding.setSurfaceSize(const Size(800, 600)));

      final site = SiteModel(
        id: 1,
        domain: 'my-project.test',
        rootDir: '/projects/my-project',
        siteType: 'php',
        phpVersion: '8.2',
        useSsl: true,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ..._sitesSlots(),
            sitePhpOptionsSourceProvider.overrideWithValue(_phpOptions()),
            siteWebserverAvailabilitySourceProvider.overrideWithValue(
              _availability(),
            ),
            sslCertificatePreferenceProvider.overrideWithValue(
              _NoCertificate(),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: EditSiteModal(site: site, onClose: () {}),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Switch to Config tab
      await tester.tap(find.widgetWithText(Tab, 'Config'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(tester.takeException(), isNull);

      // Initial is Nginx
      expect(find.byType(ConfigCodeEditor), findsOneWidget);
      final nginxEditor = tester.widget<ConfigCodeEditor>(
        find.byType(ConfigCodeEditor),
      );
      expect(nginxEditor.filePath.toLowerCase().contains('nginx'), isTrue);

      // Switch to Apache
      await tester.tap(find.text('Apache'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      final apacheEditor = tester.widget<ConfigCodeEditor>(
        find.byType(ConfigCodeEditor),
      );
      expect(apacheEditor.filePath.toLowerCase().contains('apache'), isTrue);

      // Switch to Caddy
      await tester.tap(find.text('Caddy'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      final caddyEditor = tester.widget<ConfigCodeEditor>(
        find.byType(ConfigCodeEditor),
      );
      expect(caddyEditor.filePath.toLowerCase().contains('caddy'), isTrue);
    },
  );
}
