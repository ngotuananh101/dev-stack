import '../domain/site_effects.dart';
import '../domain/site_store.dart';

/// Starts every persisted CLI site whose `autoStart` flag is set.
///
/// Plain Dart: the store, CLI lifecycle and log sink are injected ports, so the
/// workflow never imports the process manager or a logger. Composition binds
/// the same root manager instance the UI observes; building an auto-disposed
/// UI provider must never spawn anything, which is why startup lives here and
/// is invoked from the desktop lifecycle only.
///
/// [SiteCliLifecycle.startSite] only spawns the process; it does not wait for
/// the dev server to listen. A short 502 window after boot is therefore
/// expected and not something this workflow can remove.
///
/// A site that cannot start (missing directory, empty command, bad port) is
/// logged and skipped: one broken record must not stop the others, and nothing
/// here may crash startup. The existing message strings are preserved.
final class SiteCliStartup {
  const SiteCliStartup({
    required this.store,
    required this.cli,
    required this.log,
  });

  final SiteStore store;
  final SiteCliLifecycle cli;
  final SiteLogSink log;

  Future<void> startAutoStartSites() async {
    for (final site in store.listAutoStartCli()) {
      if (site.command == null || site.command!.trim().isEmpty) {
        log.warning('Skipping auto-start for ${site.domain}: no start command');
        continue;
      }

      try {
        await cli.startSite(site);
      } catch (e) {
        log.error('Auto-start failed for ${site.domain}: $e');
      }
    }
  }
}
