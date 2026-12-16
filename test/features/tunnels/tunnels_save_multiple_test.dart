import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/features/tunnels/application/tunnel_runtime.dart';
import 'package:dev_stack/features/tunnels/data/sqlite_tunnels_store.dart';
import 'package:dev_stack/features/tunnels/domain/tunnel_model.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/tunnel_fakes.dart';

void main() {
  test('saving multiple tunnels with default id=0 assigns unique IDs and does not overwrite', () async {
    final db = AppDatabase.openInMemory(defaultBaseDir: '/fixture');
    addTearDown(db.close);
    final store = SqliteTunnelsStore(db);
    final runtime = TunnelRuntime(
      store: store,
      spawn: (_, _) async => throw StateError('Saving must not spawn'),
      binaries: ReadyTunnelBinaries(),
      drivers: {},
      defaultTokenFor: (_) => null,
      now: DateTime.now,
      logError: (_) {},
    );
    addTearDown(runtime.dispose);

    final tunnel1 = TunnelModel(name: 'Tunnel 1', targetPort: 80);
    final tunnel2 = TunnelModel(name: 'Tunnel 2', targetPort: 81);
    final saved1 = await runtime.saveTunnel(tunnel1);
    final saved2 = await runtime.saveTunnel(tunnel2);

    expect(saved1.id, isNot(0));
    expect(saved2.id, isNot(0));
    expect(saved1.id, isNot(saved2.id));
    expect(tunnel1.id, saved1.id);
    expect(tunnel2.id, saved2.id);
    expect(store.list(), hasLength(2));
  });
}
