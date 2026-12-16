/// The webserver and PHP-default capabilities the Settings UI needs.
///
/// Plain Dart port owned by Settings: the composition supplies the Apps and
/// Sites adapters, so this feature does not import either feature's data
/// layer.
///
/// The rewrite functions must not restart anything; the single restart pass is
/// [restartRunningWebservers]. A per-site failure is logged inside
/// [rewriteSiteConfigs] and permits the later sites and the restart.
library;

final class LanWebserverRewrite {
  const LanWebserverRewrite({
    required this.rewriteGlobalConfigs,
    required this.rewriteSiteConfigs,
    required this.restartRunningWebservers,
    required this.changeDefaultPhp,
  });

  /// Rewrites global webserver configuration with the new bind address but
  /// does not restart anything.
  final Future<void> Function() rewriteGlobalConfigs;

  /// Regenerates per-site configuration but does not restart anything.
  final Future<void> Function() rewriteSiteConfigs;

  /// Restarts only the webservers that were already running.
  final Future<void> Function() restartRunningWebservers;

  /// Marks [appId] as the system-wide default PHP version.
  final Future<void> Function(String appId) changeDefaultPhp;
}
