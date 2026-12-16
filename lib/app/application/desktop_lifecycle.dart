/// Ordering for desktop startup and shutdown.
///
/// Plain Dart on purpose: the coordinator receives operations from the
/// composition root instead of importing feature types. That is what keeps the
/// window adapter, the database bootstrap and the root providers free of
/// knowledge about Apps, Sites, Tunnels, Supervisor or Cron.
library;

/// The startup stages, in the order they run.
///
/// The SSL prompt is initiated (unawaited) first, then the per-tunnel starts,
/// so SSL initiation never depends on tunnel enumeration. The blocking stages
/// then run CLI, then Supervisor, then Cron, checking
/// [DesktopStartup.isActive] after every awaited stage so a torn-down screen
/// starts nothing further.
final class DesktopStartup {
  const DesktopStartup({
    required this.initiateSsl,
    required this.startTunnels,
    required this.startCliSites,
    required this.startSupervisor,
    required this.startCron,
    required this.isActive,
  });

  /// Starts the SSL root CA workflow without awaiting it.
  ///
  /// The workflow can wait on a permission dialog, so the caller passes a
  /// callback that returns already-started work; the tunnel, CLI, Supervisor
  /// and Cron stages must never wait for it.
  final void Function() initiateSsl;

  /// Starts every auto-start tunnel. Each tunnel is started without awaiting
  /// its own session setup, exactly as the inline boot path did.
  final void Function() startTunnels;

  /// Starts the persisted CLI sites and completes when they are all spawned.
  final Future<void> Function() startCliSites;

  /// Starts the Supervisor auto-start programs.
  final Future<void> Function() startSupervisor;

  /// Starts the in-app Cron scheduler.
  final void Function() startCron;

  /// Whether the owner is still mounted; checked after every awaited stage.
  final bool Function() isActive;

  /// Runs the blocking stages in order, stopping at the first one whose
  /// completion finds the owner inactive.
  Future<void> run() async {
    // SSL initiation and the tunnel starts happen before the first await,
    // exactly like the inline path: the SSL prompt is initiated first so it
    // cannot depend on tunnel enumeration, and neither delays the other.
    initiateSsl();
    startTunnels();

    await startCliSites();
    if (!isActive()) return;

    await startSupervisor();
    if (!isActive()) return;

    startCron();
  }
}

/// The shutdown stages: graceful stop first, then synchronous final cleanup.
///
/// The graceful stages are awaited and ordered so no child outlives the
/// process. The synchronous final cleanup runs in a `finally` block, so it
/// runs after the graceful stages on the success path and still runs when one
/// of them throws; it must not await anything, because the window is already
/// being destroyed.
final class DesktopShutdown {
  const DesktopShutdown({
    required this.stopApps,
    required this.stopCliSites,
    required this.stopSupervisor,
    required this.stopCron,
    required this.stopCliSitesSync,
    required this.stopSupervisorSync,
  });

  /// Stops managed app services without persisting the change to their
  /// auto-start flags.
  final Future<void> Function() stopApps;

  /// Stops every managed CLI site process.
  final Future<void> Function() stopCliSites;

  /// Stops every supervised program.
  final Future<void> Function() stopSupervisor;

  /// Stops the in-app Cron scheduler.
  final void Function() stopCron;

  /// Kills any remaining CLI site process without waiting.
  final void Function() stopCliSitesSync;

  /// Reaps any remaining supervised program without waiting.
  final void Function() stopSupervisorSync;

  /// Graceful teardown, in the documented order.
  ///
  /// The synchronous cleanups always run, including when an awaited graceful
  /// stage throws.
  Future<void> run() async {
    try {
      await stopApps();
      await stopCliSites();
      await stopSupervisor();
      stopCron();
    } finally {
      stopCliSitesSync();
      stopSupervisorSync();
    }
  }
}
