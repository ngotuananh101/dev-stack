import 'site_model.dart';

/// The Sites-owned runtime surface over the one CLI process manager.
///
/// Plain Dart: no `dart:io`, Flutter or provider types appear here, so
/// presentation can hold the runtime behind this contract instead of importing
/// the concrete manager. Composition binds the adapter over the same root
/// manager the workflow and desktop lifecycle use, so every caller addresses
/// one process registry.
abstract interface class SiteRuntime {
  /// Emits the id of a site whose process just started or stopped.
  Stream<int> get statusStream;

  /// Whether the site has a live process.
  bool isSiteRunning(int siteId);

  /// Starts [site] and reports whether it is running afterwards.
  Future<bool> startSite(SiteModel site);

  /// Stops the site's process by id and reports whether one was stopped.
  Future<bool> stopSite(int siteId);

  /// Restarts [site] and reports whether it is running afterwards.
  Future<bool> restartSite(SiteModel site);

  /// The bounded tail of buffered output for [siteId]. Retained after a natural
  /// exit until the site is explicitly stopped.
  List<String> getLogBuffer(int siteId);

  /// Streams new output lines for [siteId].
  Stream<String> getLogStream(int siteId);

  /// Clears the in-memory buffer for [siteId].
  void clearLogs(int siteId);

  /// Opens the site's CLI log file with the platform handler. A missing file is
  /// a no-op, matching the previous behavior.
  Future<void> openLogFile(String domain);

  /// Opens a native terminal at the site root, optionally with [phpDir] on
  /// `PATH`. Throws when no supported terminal can be started.
  Future<void> openTerminal(SiteModel site);
}
