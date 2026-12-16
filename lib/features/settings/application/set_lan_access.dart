/// The Allow LAN Access workflow.
///
/// Plain Dart on purpose: the page passes the four existing operations and its
/// own mounted check, so the ordering and the early-exit behavior are testable
/// without widgets or real webservers. The order is the one the page used:
/// persist the preference, rewrite global webserver configs without restarting,
/// rewrite per-site configuration without restarting, then restart the running
/// webservers once.
///
/// A throwing stage propagates and no later stage runs. An inactive owner
/// (the Settings page was disposed) stops silently before the next stage.
final class SetLanAccess {
  const SetLanAccess({
    required this.persist,
    required this.rewriteGlobalConfigs,
    required this.rewriteSiteConfigs,
    required this.restartRunningWebservers,
  });

  /// Persists `allowLanAccess`; completion means the stored value changed.
  final Future<void> Function(bool enabled) persist;

  /// Rewrites global webserver configuration with the new bind address. Must
  /// not restart anything: the single restart pass comes later.
  final Future<void> Function() rewriteGlobalConfigs;

  /// Regenerates per-site configuration. A per-site failure is logged by the
  /// Sites adapter and does not abort the remaining sites or the restart.
  final Future<void> Function() rewriteSiteConfigs;

  /// Restarts only the webservers that were already running.
  final Future<void> Function() restartRunningWebservers;

  Future<void> call(bool enabled, {required bool Function() isActive}) async {
    await persist(enabled);
    if (!isActive()) return;

    await rewriteGlobalConfigs();
    if (!isActive()) return;

    await rewriteSiteConfigs();
    if (!isActive()) return;

    await restartRunningWebservers();
  }
}
