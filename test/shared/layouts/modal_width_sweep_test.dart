import 'package:dev_stack/app/providers/apps_bindings.dart';
import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/core/database/app_database_provider.dart';
import 'package:dev_stack/core/theme/app_theme.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:dev_stack/features/apps/presentation/widgets/app_settings_modal.dart';
import 'package:dev_stack/features/apps/presentation/widgets/app_version_modal.dart';
import 'package:dev_stack/features/apps/presentation/widgets/pyenv_manage_modal.dart';
import 'package:dev_stack/features/apps/presentation/widgets/service_logs_modal.dart';
import 'package:dev_stack/features/cron/presentation/widgets/cron_form_modal.dart';
import 'package:dev_stack/features/databases/presentation/widgets/add_database_modal.dart';
import 'package:dev_stack/features/databases/presentation/widgets/add_redis_key_modal.dart';
import 'package:dev_stack/features/system/domain/build_info.dart';
import 'package:dev_stack/features/system/domain/system_info.dart';
import 'package:dev_stack/features/system/presentation/providers/system_info_dependencies.dart';
import 'package:dev_stack/features/system/presentation/widgets/system_info_modal.dart';
import 'package:dev_stack/app/providers/updates_bindings.dart';
import 'package:dev_stack/features/updates/domain/release.dart';
import 'package:dev_stack/features/updates/presentation/widgets/updates_modal.dart';

import '../../features/updates/fixture.dart';

import 'package:dev_stack/shared/utils/batch_models.dart';
import 'package:dev_stack/features/sites/domain/site_model.dart';
import 'package:dev_stack/features/sites/domain/site_php_option.dart';
import 'package:dev_stack/features/sites/presentation/providers/sites_controller.dart';
import 'package:dev_stack/features/sites/presentation/providers/sites_dependencies.dart';
import 'package:dev_stack/features/sites/presentation/widgets/add_site_modal.dart';
import 'package:dev_stack/features/sites/presentation/widgets/batch_progress_dialog.dart';
import 'package:dev_stack/features/sites/presentation/widgets/edit_site_modal.dart';
import 'package:dev_stack/features/sites/presentation/widgets/site_logs_modal.dart';
import 'package:dev_stack/features/sites/presentation/widgets/site_tunnel_dialog.dart';

import '../../helpers/site_runtime_fixture.dart';

import 'package:dev_stack/features/supervisor/presentation/widgets/program_form_modal.dart';
import 'package:dev_stack/features/tunnels/domain/tunnel_model.dart';
import 'package:dev_stack/features/tunnels/domain/tunnel_session.dart';
import 'package:dev_stack/features/tunnels/presentation/providers/tunnels_dependencies.dart';
import 'package:dev_stack/features/tunnels/presentation/widgets/create_tunnel_modal.dart';
import 'package:dev_stack/features/tunnels/presentation/widgets/tunnel_qr_modal.dart';
import 'package:dev_stack/features/tunnels/presentation/widgets/tunnel_logs_modal.dart';
import 'package:dev_stack/shared/widgets/app_button.dart';
import 'package:dev_stack/shared/widgets/app_text_field.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import '../../core/theme/test_font_harness.dart';
import '../../helpers/offline_app_ports.dart';

/// Modal fixtures never download the catalog: the offline feed fails like a
/// dead network, and the refresh paths swallow it.
final RecordingOfflineCatalogFeed _offlineFeed = RecordingOfflineCatalogFeed();

/// Modal read projections avoid host probes and the real app composition.
List<Override> _modalProjections() => [
  ...appsOverrides(feed: _offlineFeed, logInfo: (_) {}),
  ...updatesOverrides(
    '1.4.1',
    platform: 'linux',
    read: () async => Release.parse(fixture()),
  ),
  systemInfoReaderProvider.overrideWithValue(
    () async => SystemInfo(
      rawOutput: '[OS]\nName: Fixture Linux',
      operatingSystem: 'Linux',
      buildInfo: BuildInfo.fromValues(const {}),
      appVersion: '1.0+1',
      dartVersion: '3.14.2',
      sqliteVersion: '3.50.0',
      appPath: '/fixture',
      userDataPath: '/fixture/profile',
      generatedAt: DateTime(2026, 12, 16),
    ),
  ),
  sitePhpOptionsSourceProvider.overrideWithValue(
    const AsyncValue.data(<SitePhpOption>[]),
  ),
  siteWebserverAvailabilitySourceProvider.overrideWithValue((
    nginx: false,
    apache: false,
    caddy: false,
  )),
  tunnelSiteDomainOptionsSourceProvider.overrideWithValue(
    const AsyncValue.data(<String>[]),
  ),
  siteTunnelListProvider.overrideWithValue(
    const AsyncValue.data(<TunnelModel>[]),
  ),
  siteTunnelSessionsProvider.overrideWithValue(const <int, TunnelSession>{}),
];

void main() {
  setUpAll(() => loadThemeWithTestFonts(includeMono: true));
  late AppDatabase db;
  setUp(() => db = AppDatabase.openInMemory(defaultBaseDir: '/fixture'));
  tearDown(() => db.close());
  // The window a modal may be resized to. [MediaQuery] reads the size from the
  // view, so the test drives the view rather than the surface.
  void setWindow(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
  }

  final app = AppModel(
    appId: 'nginx',
    name: 'Nginx',
    categories: const ['webserver'],
  );
  final site = SiteModel(
    id: 1,
    domain: 'my-project.test',
    rootDir: '/projects/my-project',
    siteType: 'php',
    phpVersion: '8.2',
    useSsl: true,
  );
  final modals = <String, Widget Function()>{
    'app version': () =>
        AppVersionModal(app: app, onInstall: (_) {}, onClose: () {}),
    'app settings': () => AppSettingsModal(app: app, onClose: () {}),
    'pyenv manage': () => PyenvManageModal(app: app, onClose: () {}),
    'service logs': () => ServiceLogsModal(app: app, onClose: () {}),
    'add site': () => const AddSiteModal(),
    'edit site': () => EditSiteModal(site: site, onClose: () {}),
    'site logs': () => SiteLogsModal(site: site),
    'site tunnel': () => SiteTunnelDialog(site: site),
    'batch progress': () => BatchProgressDialog(
      title: 'Creating sites',
      progress: ValueNotifier(
        const BatchProgress(
          current: 2,
          total: 5,
          currentLabel: 'site-2.test',
          phase: BatchPhase.processing,
        ),
      ),
      onCancel: () {},
    ),
    'add database': () => AddDatabaseModal(engine: app, onClose: () {}),
    'add redis key': () =>
        AddRedisKeyModal(engine: app, dbIndex: 0, onClose: () {}),
    'system info': () => const SystemInfoModal(),
    'updates': () => const UpdatesModal(),
    'cron form': () => const CronFormModal(),
    'program form': () => const ProgramFormModal(),
    'create tunnel': () => const CreateTunnelModal(),
    'tunnel qr': () => TunnelQrModal(
      tunnelName: 'My Tunnel',
      publicUrl: 'https://example.trycloudflare.com',
    ),
    'tunnel logs': () =>
        TunnelLogsModal(tunnelName: 'My Tunnel', session: null),
  };

  for (final name in ['add site', 'edit site', 'cron form', 'program form']) {
    testWidgets(
      'the $name folder button aligns with its directory field',
      (tester) async {
        setWindow(tester, const Size(1000, 800));
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              ...siteRuntimeOverrides(),
              ..._modalProjections(),
            ],
            child: MaterialApp(
              theme: AppTheme.darkTheme,
              home: Scaffold(body: modals[name]!()),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));

        final field = find.byWidgetPredicate(
          (widget) =>
              widget is AppTextField && widget.prefixIcon == LucideIcons.folder,
        );
        final button = find.ancestor(
          of: find.byIcon(LucideIcons.folderOpen),
          matching: find.byType(AppButton),
        );
        final fieldBefore = tester.getRect(field);
        final buttonBefore = tester.getRect(button);
        expect(buttonBefore.height, fieldBefore.height);
        expect(buttonBefore.top, fieldBefore.top);
        final label = find.descendant(
          of: button,
          matching: find.text('Browse'),
        );
        expect(label, findsOneWidget);
        expect(
          tester.getRect(find.byIcon(LucideIcons.folderOpen)).right,
          lessThan(tester.getRect(label).left),
        );

        if (name != 'cron form') {
          final invalidPath = name == 'program form' ? '/dev/null' : '';
          await tester.enterText(field, invalidPath);
          final formField = find.descendant(
            of: field,
            matching: find.byType(TextFormField),
          );
          final state = tester.state<FormFieldState<String>>(formField);
          expect(state.validate(), isFalse);
          await tester.pumpAndSettle();
          expect(tester.getSize(field).height, greaterThan(fieldBefore.height));
          expect(tester.getRect(button), buttonBefore);
        }
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.linux,
        TargetPlatform.windows,
      }),
    );
  }

  for (final entry in modals.entries) {
    testWidgets('the ${entry.key} modal fits every window width', (
      tester,
    ) async {
      // The window can be resized to any width, so every width must work.
      final failures = <String>[];
      for (var width = 720; width <= 1600; width += 40) {
        setWindow(tester, Size(width.toDouble(), 800));
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              ...siteRuntimeOverrides(),
              ..._modalProjections(),
            ],
            child: MaterialApp(home: Scaffold(body: entry.value())),
          ),
        );
        // A fixed number of frames rather than pumpAndSettle: some modals run
        // a perpetual animation, which would never let the tree settle.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        final error = tester.takeException();
        if (error != null) {
          failures.add('$width px: $error');
        }
      }

      expect(
        failures,
        isEmpty,
        reason: 'the ${entry.key} modal must fit every window width',
      );
    });
  }
}
