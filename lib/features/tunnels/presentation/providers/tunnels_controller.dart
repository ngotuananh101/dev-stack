import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/tunnel_runtime.dart';
import '../../domain/tunnel_model.dart';
import '../../domain/tunnel_session.dart';
import '../../domain/tunnel_update_result.dart';
import 'tunnels_dependencies.dart';

/// The local site domains offered as tunnel targets.
final tunnelSiteDomainOptionsProvider = Provider<AsyncValue<List<String>>>((
  ref,
) {
  return ref.watch(tunnelSiteDomainOptionsSourceProvider);
});

/// Persists a tunnel through the shared runtime.
final tunnelSaveProvider = Provider<Future<TunnelModel> Function(TunnelModel)>(
  (ref) => ref.watch(tunnelRuntimeProvider).saveTunnel,
);

final tunnelsStreamProvider = StreamProvider<List<TunnelModel>>(
  (ref) => ref.watch(tunnelRuntimeProvider).watchTunnels(),
);

final tunnelSessionsProvider =
    NotifierProvider<TunnelSessionsNotifier, Map<int, TunnelSession>>(
      TunnelSessionsNotifier.new,
    );

/// Providers with a manual binary update in progress.
final tunnelUpdatesProvider = Provider<Set<String>>(
  (ref) => ref.watch(_tunnelUpdatesNotifierProvider),
);

final _tunnelUpdatesNotifierProvider =
    NotifierProvider<_TunnelUpdatesNotifier, Set<String>>(
      _TunnelUpdatesNotifier.new,
    );

class _TunnelUpdatesNotifier extends Notifier<Set<String>> {
  @override
  Set<String> build() {
    final runtime = ref.watch(tunnelRuntimeProvider);
    final subscription = runtime.updatesStream.listen((updates) {
      state = updates;
    });
    ref.onDispose(() => unawaited(subscription.cancel()));
    return runtime.currentUpdates;
  }
}

class TunnelSessionsNotifier extends Notifier<Map<int, TunnelSession>> {
  late TunnelRuntime _runtime;

  @override
  Map<int, TunnelSession> build() {
    _runtime = ref.watch(tunnelRuntimeProvider);
    final subscription = _runtime.sessionsStream.listen((sessions) {
      state = sessions;
    });
    ref.onDispose(() => unawaited(subscription.cancel()));
    return _runtime.currentSessions;
  }

  Future<void> start(TunnelModel tunnel) => _runtime.startTunnel(tunnel);
  Future<void> stop(int tunnelId) => _runtime.stopTunnel(tunnelId);
  Future<void> cancelStart(int tunnelId) => _runtime.cancelStart(tunnelId);
  Future<void> delete(int tunnelId) => _runtime.deleteTunnel(tunnelId);
  Future<TunnelUpdateResult> updateBinary(String provider) =>
      _runtime.updateBinary(provider);
}
