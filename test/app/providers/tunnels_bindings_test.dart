import 'dart:async';

import 'package:dev_stack/app/providers/cron_bindings.dart';
import 'package:dev_stack/app/providers/desktop_bindings.dart';
import 'package:dev_stack/app/providers/sites_bindings.dart';
import 'package:dev_stack/app/providers/supervisor_bindings.dart';
import 'package:dev_stack/app/providers/tunnels_bindings.dart';
import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/features/sites/presentation/providers/sites_controller.dart';
import 'package:dev_stack/features/tunnels/data/sqlite_tunnels_store.dart';
import 'package:dev_stack/features/tunnels/domain/tunnel_model.dart';
import 'package:dev_stack/features/tunnels/domain/tunnel_session.dart';
import 'package:dev_stack/features/tunnels/presentation/providers/tunnels_controller.dart';
import 'package:dev_stack/features/tunnels/presentation/providers/tunnels_dependencies.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../features/tunnels/support/tunnel_fakes.dart';
import '../../helpers/offline_app_ports.dart';

void main() {
  test('autostart is visible to late Sites and Tunnels subscribers', () async {
    final db = AppDatabase.openInMemory(defaultBaseDir: '/fixture');
    addTearDown(db.close);
    final store = SqliteTunnelsStore(db);
    final first = store.save(
      TunnelModel(name: 'pending', autoStart: true, targetPort: 8081),
    );
    final second = store.save(
      TunnelModel(name: 'live', autoStart: true, targetPort: 8082),
    );
    store.save(TunnelModel(name: 'disabled', targetPort: 8083));
    final releaseFirst = Completer<void>();
    final secondDispatched = Completer<void>();
    final children = [
      FakeTunnelProcess(111),
      FakeTunnelProcess(222),
      FakeTunnelProcess(333),
    ];
    addTearDown(() async {
      for (final child in children) {
        await child.finish(0);
      }
    });
    final launches = <String>[];
    final scope = ProviderContainer.test(
      overrides: [
        ...offlineAppsOverrides(db: db, apps: const []),
        ...cronOverrides(
          runner: (_) async => throw StateError('Unexpected cron run'),
        ),
        ...supervisorOverrides(),
        ...sitesOverrides(),
        ...tunnelsOverrides(
          binaries: ReadyTunnelBinaries(),
          spawn: (_, args) async {
            launches.add(args[2]);
            switch (args[2]) {
              case 'http://127.0.0.1:8081':
                await releaseFirst.future;
                return children[0];
              case 'http://127.0.0.1:8082':
                secondDispatched.complete();
                return children[1];
              default:
                expect(args[2], 'http://127.0.0.1:8084');
                return children[2];
            }
          },
        ),
      ],
    );
    final runtime = scope.read(tunnelRuntimeProvider);
    final secondReady = runtime.sessionsStream.firstWhere(
      (sessions) => sessions[second.id]?.pid == 222,
    );
    scope.read(desktopBindingsProvider).startAutoStartTunnels();
    await secondDispatched.future;
    await secondReady;
    expect(launches, ['http://127.0.0.1:8081', 'http://127.0.0.1:8082']);

    final siteView = scope.read(siteTunnelViewProvider);
    expect(siteView.sessions, same(scope.read(tunnelSessionsProvider)));
    expect(siteView.sessions.keys, unorderedEquals([first.id, second.id]));
    expect(siteView.sessions[first.id]?.status, TunnelStatus.connecting);
    expect(siteView.sessions[first.id]?.pid, isNull);
    expect(siteView.sessions[second.id]?.pid, 222);

    final actions = scope.read(siteTunnelActionsProvider);
    await actions.stop(second.id);
    await actions.cancelStart(first.id);
    releaseFirst.complete();
    final third = await actions.save(
      TunnelModel(name: 'disposal', targetPort: 8084),
    );
    await actions.start(third);
    await scope.pump();
    expect(
      scope.read(siteTunnelViewProvider).sessions,
      same(scope.read(tunnelSessionsProvider)),
    );
    final runtimeClosed = runtime.sessionsStream.drain<void>();
    scope.dispose();
    await runtimeClosed.timeout(const Duration(seconds: 2));
    expect(children.map((child) => child.stopCount), [1, 1, 1]);
  });
}
