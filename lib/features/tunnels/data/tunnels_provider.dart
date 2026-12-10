import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/database/app_database_provider.dart';
import 'sqlite_tunnels_store.dart';
import '../domain/tunnel_model.dart';
import '../domain/tunnel_session.dart';
import 'tunnel_manager_service.dart';

final tunnelsStreamProvider = StreamProvider<List<TunnelModel>>(
  (ref) => SqliteTunnelsStore(ref.watch(appDatabaseProvider)).watch(),
);

final tunnelSessionsProvider =
    NotifierProvider<TunnelSessionsNotifier, Map<int, TunnelSession>>(
      TunnelSessionsNotifier.new,
    );

class TunnelSessionsNotifier extends Notifier<Map<int, TunnelSession>> {
  late TunnelManagerService _manager;
  StreamSubscription<Map<int, TunnelSession>>? _subscription;

  @override
  Map<int, TunnelSession> build() {
    _manager = ref.watch(tunnelManagerServiceProvider);

    // sessionsStream is a broadcast stream, so it replays nothing on listen:
    // seed from the manager's current map and follow it from here.
    _subscription = _manager.sessionsStream.listen((sessions) {
      state = sessions;
    });

    ref.onDispose(() {
      _subscription?.cancel();
      _subscription = null;
    });

    return _manager.currentSessions;
  }

  Future<void> start(TunnelModel tunnel) => _manager.startTunnel(tunnel);
  Future<void> stop(int tunnelId) => _manager.stopTunnel(tunnelId);
  Future<void> cancelStart(int tunnelId) => _manager.cancelStart(tunnelId);
  Future<void> delete(int tunnelId) => _manager.deleteTunnel(tunnelId);
}
