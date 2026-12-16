import 'package:dev_stack/app/providers/supervisor_bindings.dart';
import 'package:dev_stack/app/providers/tunnels_bindings.dart';

import 'dart:io';

import 'package:dev_stack/app/providers/databases_bindings.dart';
import 'package:dev_stack/app/providers/desktop_bindings.dart';
import 'package:dev_stack/app/providers/hosts_bindings.dart';
import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/features/apps/presentation/apps_page.dart';
import 'package:dev_stack/features/cron/presentation/cron_page.dart';
import 'package:dev_stack/features/databases/presentation/databases_page.dart';
import 'package:dev_stack/features/hosts/data/hosts_file_adapter.dart';
import 'package:dev_stack/features/hosts/presentation/hosts_page.dart';
import 'package:dev_stack/features/logs/presentation/logs_page.dart';
import 'package:dev_stack/features/settings/presentation/settings_page.dart';
import 'package:dev_stack/features/sites/presentation/sites_page.dart';
import 'package:dev_stack/features/supervisor/presentation/supervisor_page.dart';
import 'package:dev_stack/features/tunnels/presentation/tunnels_page.dart';
import 'package:dev_stack/shared/layouts/sidebar.dart';
import 'package:dev_stack/shared/providers/sidebar_provider.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dev_stack/app/providers/logs_bindings.dart';

import '../../features/logs/support/logs_fakes.dart';
import '../../helpers/offline_app_ports.dart';

/// The window's minimum size, as set in `main.dart`.
const Size kMinimumWindowSize = Size(720, 520);

void main() {
  late AppDatabase db;
  late Directory hostsTemp;
  late HostsFileAdapter hostsAdapter;
  setUp(() async {
    db = AppDatabase.openInMemory(defaultBaseDir: '/fixture');
    hostsTemp = await Directory.systemTemp.createTemp('ponta_layout_hosts_');
    final hostsFile = File('${hostsTemp.path}/hosts')
      ..writeAsStringSync('127.0.0.1 localhost\n');
    hostsAdapter = HostsFileAdapter(hostsPathOverride: hostsFile.path);
  });
  tearDown(() async {
    db.close();
    await hostsTemp.delete(recursive: true);
  });
  final pages = <String, Widget>{
    'apps': const AppsPage(),
    'sites': const SitesPage(),
    'databases': const DatabasesPage(),
    'tunnels': const TunnelsPage(),
    'supervisor': const SupervisorPage(),
    'cron': const CronPage(),
    'logs': const LogsPage(),
    'hosts': const HostsPage(),
    'settings': const SettingsPage(),
  };

  for (final entry in pages.entries) {
    for (final scenario in const [
      // The narrowest window the app allows, with the sidebar folded away.
      (size: kMinimumWindowSize, collapsed: true),
      // A window just above the collapse breakpoint, with the sidebar still
      // open: the page gets the least room of any realistic layout.
      (size: Size(1000, 700), collapsed: false),
      (size: Size(1400, 900), collapsed: false),
    ]) {
      final label =
          '${scenario.size.width}x${scenario.size.height}'
          '${scenario.collapsed ? ' collapsed' : ''}';
      testWidgets('the ${entry.key} page lays out at $label', (tester) async {
        await tester.binding.setSurfaceSize(scenario.size);
        addTearDown(() => tester.binding.setSurfaceSize(const Size(800, 600)));

        // The real layout is a sidebar next to the page, so the page only
        // gets the window width minus the sidebar's. Reproducing both here
        // makes the test measure the width the page really has. The scope
        // sits directly under pumpWidget on purpose: a scope returned from
        // a helper counts as nested, and the lint then demands the
        // overridden providers declare dependencies.
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              ...supervisorOverrides(),
              ...logsOverrides(files: FakeLogFiles()),
              ...tunnelsOverrides(
                spawn: (_, _) async =>
                    throw StateError('Unexpected tunnel spawn'),
              ),
              ...databasesOverrides(),
              ...offlineAppsOverrides(db: db, apps: const []),
              ...settingsOverrides(),
              ...hostsOverrides(adapter: hostsAdapter),
              sidebarCollapsedProvider.overrideWith(
                () => _StaticSidebar(collapsed: scenario.collapsed),
              ),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: Row(
                  children: [
                    const Sidebar(),
                    Expanded(child: entry.value),
                  ],
                ),
              ),
            ),
          ),
        );
        // A fixed number of frames rather than pumpAndSettle: some pages run a
        // perpetual animation, which would never let the tree settle.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // A RenderFlex overflow is thrown as an exception, so a null exception
        // is the proof that the page fits the window.
        expect(
          tester.takeException(),
          isNull,
          reason: 'the ${entry.key} page must not overflow at $label',
        );
      });
    }
  }
}

/// A sidebar state that is fixed instead of user-toggleable.
class _StaticSidebar extends SidebarCollapsed {
  _StaticSidebar({required this.collapsed});

  final bool collapsed;

  @override
  bool build() => collapsed;
}
