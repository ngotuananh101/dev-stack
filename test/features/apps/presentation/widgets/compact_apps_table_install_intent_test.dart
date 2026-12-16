import 'package:dev_stack/app/providers/apps_bindings.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:dev_stack/features/apps/domain/app_version_info.dart';
import 'package:dev_stack/features/apps/presentation/providers/apps_controller.dart';
import 'package:dev_stack/features/apps/presentation/widgets/compact_apps_table.dart';
import 'package:dev_stack/shared/widgets/app_button.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../helpers/offline_app_ports.dart';

class _Versions extends AppVersionsController {
  _Versions(super.appId, this.info);
  final AppVersionInfo info;
  @override
  Future<AppVersionInfo> build() async => info;
}

/// Modal fixtures never download the catalog.
RecordingOfflineCatalogFeed _offlineFeed() => RecordingOfflineCatalogFeed();

void main() {
  Widget table(
    AppModel app,
    AppVersionInfo info, {
    required Future<void> Function(AppModel, String?) onToggleInstall,
  }) => ProviderScope(
    overrides: [
      ...appsOverrides(feed: _offlineFeed()),
      appVersionsProvider.overrideWith2((arg) => _Versions(arg, info)),
    ],
    child: MaterialApp(
      home: Scaffold(
        body: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            children: [
              Expanded(
                child: CompactAppsTable(
                  apps: [app],
                  onToggleInstall: onToggleInstall,
                  onTogglePath: (_) async {},
                  onStartService: (_) async {},
                  onStopService: (_) async {},
                  onRestartService: (_) async {},
                  onChangeDefault: (_) async {},
                  onOpen: (_) async {},
                  onCancelInstall: (_) {},
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  testWidgets(
    'a plain Install sends the version picked in the modal, never the row',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1600, 720));
      addTearDown(() => tester.binding.setSurfaceSize(const Size(800, 600)));

      final app = AppModel(
        appId: 'php84',
        name: 'PHP 8.4',
        categories: const ['runtime'],
        versions: const ['8.4.27'],
      );
      final requests = <(String, String?)>[];

      await tester.pumpWidget(
        table(
          app,
          const AppVersionInfo(
            name: 'PHP 8.4',
            versions: ['8.4.27'],
            downloadUrls: {'8.4.27': 'https://example.test/php.tar.gz'},
          ),
          onToggleInstall: (target, version) async {
            requests.add((target.appId, version));
          },
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.file_download_outlined));
      await tester.pumpAndSettle();

      // Nothing starts until the user picks a version and presses Install.
      expect(requests, isEmpty);

      await tester.tap(find.text('8.4.27'));
      await tester.pump();
      await tester.tap(
        find.byWidgetPredicate((w) => w is AppButton && w.label == 'Install 8.4.27'),
      );
      await tester.pumpAndSettle();

      expect(requests, [('php84', '8.4.27')]);
      // The picked version travels as the intent; the shared row is untouched.
      expect(app.selectedVersion, isNull);
    },
  );

  testWidgets(
    'the compatible-patch menu opens the picker without pre-selecting a version',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(700, 720));
      addTearDown(() => tester.binding.setSurfaceSize(const Size(800, 600)));

      final app = AppModel(
        appId: 'php84',
        name: 'PHP 8.4',
        categories: const ['runtime'],
        versions: const ['8.4.26', '8.4.27'],
        isInstalled: true,
        installedVersion: '8.4.26',
      );
      final requests = <(String, String?)>[];

      await tester.pumpWidget(
        table(
          app,
          const AppVersionInfo(
            name: 'PHP 8.4',
            versions: ['8.4.26', '8.4.27'],
            downloadUrls: {'8.4.27': 'https://example.test/php.tar.gz'},
          ),
          onToggleInstall: (target, version) async {
            requests.add((target.appId, version));
          },
        ),
      );
      await tester.pumpAndSettle();

      // Narrow row: the actions collapse into one menu.
      await tester.tap(find.byIcon(LucideIcons.moreHorizontal));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Update to new patch'));
      await tester.pumpAndSettle();

      // The legacy menu only opens the picker; it neither starts an update nor
      // pre-selects a version, so the footer still offers Close only.
      expect(requests, isEmpty);
      expect(app.selectedVersion, isNull);
      expect(find.text('Update to Latest'), findsNothing);
      expect(find.text('Update to 8.4.27'), findsNothing);
      expect(find.text('Close'), findsOneWidget);
    },
  );
}
