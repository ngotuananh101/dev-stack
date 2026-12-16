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

/// A sidebar state that is fixed instead of user-toggleable.
class _StaticSidebar extends SidebarCollapsed {
  _StaticSidebar({required this.collapsed});

  final bool collapsed;

  @override
  bool build() => collapsed;
}

void main() {
  late AppDatabase db;
  late Directory hostsTemp;
  late HostsFileAdapter hostsAdapter;
  setUp(() async {
    db = AppDatabase.openInMemory(defaultBaseDir: '/fixture');
    hostsTemp = await Directory.systemTemp.createTemp('ponta_sweep_hosts_');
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
    testWidgets('the ${entry.key} page fits every window width', (
      tester,
    ) async {
      addTearDown(() => tester.binding.setSurfaceSize(const Size(800, 600)));

      // The window can be resized to any width, so every width must work. The
      // sidebar folds below the collapse breakpoint and is open above it, so
      // both states are checked at every width.
      final failures = <String>[];
      for (var width = 720; width <= 1600; width += 20) {
        for (final collapsed in [true, false]) {
          await tester.binding.setSurfaceSize(Size(width.toDouble(), 700));
          // The scope sits directly under pumpWidget on purpose: a scope
          // returned from a helper counts as nested, and the lint then
          // demands the overridden providers declare dependencies.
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
                  () => _StaticSidebar(collapsed: collapsed),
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
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));

          final error = tester.takeException();
          if (error != null) {
            failures.add(
              '${width}px ${collapsed ? 'collapsed' : 'expanded'}: $error',
            );
          }
        }
      }

      expect(
        failures,
        isEmpty,
        reason: 'the ${entry.key} page must fit every window width',
      );
    });
  }
}
