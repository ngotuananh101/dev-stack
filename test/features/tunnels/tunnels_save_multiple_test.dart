import 'dart:io';

import 'package:dev_stack/features/tunnels/data/tunnel_downloader_service.dart';
import 'package:dev_stack/features/tunnels/data/tunnel_manager_service.dart';
import 'package:dev_stack/features/tunnels/domain/tunnel_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/features/tunnels/data/sqlite_tunnels_store.dart';

class _FakeDownloader extends TunnelDownloaderService {
  _FakeDownloader()
    : super(baseDirResolver: () => '', isWindowsResolver: () => true);

  @override
  Future<bool> isBinaryDownloaded(String provider) async => true;

  @override
  String getBinaryPath(String provider) => 'fake_binary';
}

void main() {
  late AppDatabase db;
  late TunnelManagerService manager;

  setUp(() {
    final tempDir = Directory.systemTemp.createTempSync(
      'devstack_tunnels_test_',
    );
    addTearDown(() => tempDir.deleteSync(recursive: true));

    db = AppDatabase.openInMemory(defaultBaseDir: '/fixture');
    addTearDown(db.close);

    manager = TunnelManagerService(
      store: SqliteTunnelsStore(db),
      downloader: _FakeDownloader(),
      startProcessFn: (exec, args) async => FakeManagedProcess(0),
      stopProcessFn: (pid) async {},
    );
    addTearDown(manager.dispose);
  });

  group('TunnelManagerService.saveTunnel', () {
    test('saving multiple tunnels with default id=0 assigns unique IDs and does not overwrite', () async {
      final tunnel1 = TunnelModel(name: 'Tunnel 1', targetPort: 80);
      final tunnel2 = TunnelModel(name: 'Tunnel 2', targetPort: 81);

      final saved1 = await manager.saveTunnel(tunnel1);
      final saved2 = await manager.saveTunnel(tunnel2);

      expect(saved1.id, isNot(equals(0)));
      expect(saved2.id, isNot(equals(0)));
      expect(saved1.id, isNot(equals(saved2.id)));

      final all = SqliteTunnelsStore(db).list();
      expect(all.length, equals(2));
    });
  });
}
