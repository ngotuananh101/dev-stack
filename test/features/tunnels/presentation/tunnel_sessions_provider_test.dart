import 'package:dev_stack/app/providers/tunnels_bindings.dart';
import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/core/database/app_database_provider.dart';
import 'package:dev_stack/features/tunnels/presentation/providers/tunnels_controller.dart';
import 'package:dev_stack/features/tunnels/domain/tunnel_model.dart';
import 'package:dev_stack/features/tunnels/domain/tunnel_session.dart';
import 'package:dev_stack/features/tunnels/presentation/providers/tunnels_dependencies.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/tunnel_fakes.dart';

void main() {
  test(
    'build() seeds from currentSessions and then follows sessionsStream',
    () async {
      final db = AppDatabase.openInMemory(defaultBaseDir: '/fixture');
      addTearDown(db.close);
      final child = FakeTunnelProcess(123);
      addTearDown(() => child.finish(0));
      final container = ProviderContainer.test(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          ...tunnelsOverrides(
            spawn: (_, _) async => child,
            binaries: ReadyTunnelBinaries(),
          ),
        ],
      );
      final runtime = container.read(tunnelRuntimeProvider);
      final row = TunnelModel(name: 'quick', targetPort: 8080);
      await runtime.startTunnel(row);

      expect(container.read(tunnelSessionsProvider)[row.id]?.pid, 123);
      await container.read(tunnelSessionsProvider.notifier).stop(row.id);
      await container.pump();
      expect(
        container.read(tunnelSessionsProvider)[row.id]?.status,
        TunnelStatus.stopped,
      );
      expect(child.stopCount, 1);
    },
  );
}
