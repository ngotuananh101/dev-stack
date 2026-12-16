import '../domain/app_effects.dart';

/// Catalog feed download effect over the existing Apps repository.
///
/// The platform feed URL and secure-URL validation stay in the repository;
/// policy passes the URL it already chose and this adapter adds no transport.
class AppsCatalogFeed implements AppCatalogFeed {
  const AppsCatalogFeed(this._updateAppListFromUrl);

  final Future<void> Function(String url) _updateAppListFromUrl;

  @override
  Future<void> update(String url) => _updateAppListFromUrl(url);
}
