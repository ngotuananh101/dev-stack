import '../domain/app_effects.dart';

/// Catalog load/update policy over typed feed and publication effects.
///
/// The keep-alive Apps owner still publishes the single list; this policy only
/// decides when to flip it to loading, when to keep the last good list, when to
/// rethrow, and when a silent startup refresh is allowed. Platform URL
/// selection, transport and cache files stay in the feed adapter/composition.
class AppCatalogPolicy {
  AppCatalogPolicy({
    required AppCatalogFeed feed,
    required AppCatalogPublication publication,
    required String catalogUrl,
    void Function(String message)? logInfo,
  }) : this._(feed, publication, catalogUrl, logInfo ?? ((_) {}));

  AppCatalogPolicy._(
    this._feed,
    this._publication,
    this._catalogUrl,
    this._logInfo,
  );

  final AppCatalogFeed _feed;
  final AppCatalogPublication _publication;
  final String _catalogUrl;
  final void Function(String message) _logInfo;

  /// The root Apps owner the silent startup refresh already ran for.
  ///
  /// Comparing the owner identity preserves the existing invalidation
  /// semantics: a remount of the same owner never retries, while a new owner
  /// created by an explicit invalidation may refresh again.
  Object? _autoRefreshedOwner;

  /// Manual catalog update from the Marketplace refresh action.
  ///
  /// Publishes loading, then restores the last good list on failure and
  /// rethrows so the caller keeps its toast/dialog. An error state survives
  /// only when there was no previous list at all.
  Future<void> updateCatalog() async {
    final previousApps = _publication.currentApps;
    _publication.publishLoading();
    try {
      await _feed.update(_catalogUrl);
      await _publication.reload();
    } catch (error, stackTrace) {
      if (previousApps != null) {
        _publication.publishApps(previousApps);
      } else {
        _publication.publishError(error, stackTrace);
      }
      rethrow;
    }
  }

  /// Silent startup catalog refresh: waits for the initial load, then
  /// re-downloads the catalog if the network allows it.
  ///
  /// Unlike [updateCatalog] it never flips the state to loading or error, so
  /// the UI keeps showing the current list and offline startups are a no-op.
  /// Guarded per root Apps owner, even when the Marketplace screen unmounts
  /// and remounts across navigation tab switches.
  Future<void> autoUpdateCatalog() async {
    final owner = _publication.ownerIdentity;
    if (identical(owner, _autoRefreshedOwner)) return;
    _autoRefreshedOwner = owner;
    try {
      await _publication.awaitInitial();
      await _feed.update(_catalogUrl);
      await _publication.reload();
      _logInfo('App catalog auto-updated on startup');
    } catch (error) {
      // Offline or unreachable catalog: keep the existing list as-is.
      _logInfo('App catalog auto-update skipped: $error');
    }
  }
}
