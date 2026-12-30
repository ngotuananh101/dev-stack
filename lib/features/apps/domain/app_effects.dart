import 'app_model.dart';

/// Catalog feed download effect.
///
/// Platform feed URL selection, remote I/O and cache-file handling stay in the
/// data adapter or composition; policy above this boundary only asks for a
/// download of a URL and then reloads the one keep-alive Apps owner.
abstract interface class AppCatalogFeed {
  /// Downloads the catalog at [url] into the local cache. Throws on failure.
  Future<void> update(String url);
}

/// The keep-alive Apps owner's action capabilities that still live on it.
///
/// Install/cancel, launcher and service actions stay on their current owner
/// until Tasks 2–3; presentation calls them through
/// [AppCatalogPublication.owner] so it never imports the data notifier. The
/// owner is resolved per call, so an invalidated provider cannot leave a stale
/// handle behind.
abstract interface class AppCatalogOwner {
  /// Installs [app] at the explicit [version] picked in the version modal.
  ///
  /// A null [version] is the legacy no-selection intent: on an installed app it
  /// uninstalls. The selected version travels with the intent; widgets never
  /// write it into the shared row.
  Future<void> toggleInstallation(
    AppModel app,
    String? version, {
    Future<bool> Function(String command)? askPermission,
  });
  Future<void> togglePath(AppModel app);
  bool cancelInstall(String appId);
  Future<void> startService(AppModel app);
  Future<void> stopService(AppModel app);
  Future<void> restartService(AppModel app);
  Future<void> changeDefaultPhp(String appId);
  Future<void> openApp(AppModel app);

  /// Persists one PHP startup setting (`bind_address` or `port`).
  ///
  /// The caller has already written [value] into the shared row's extra info;
  /// this saves that row through the one owner's repository and republishes
  /// the list. A failure surfaces to the caller.
  Future<void> savePhpStartupSetting(AppModel app, String key, String value);
}

/// The one keep-alive Apps list, without exposing its notifier or providers.
///
/// Composition binds this over the existing `appsProvider`; a controller drives
/// loading/restore/rethrow policy and the owner keeps publishing the list.
abstract interface class AppCatalogPublication {
  /// The list currently published, or null while loading/failed.
  List<AppModel>? get currentApps;

  /// The root owner object, used to guard once-per-owner silent refreshes.
  Object get ownerIdentity;

  /// The action capabilities the controller delegates to.
  AppCatalogOwner get owner;

  /// Waits for the initial list build (repository load, state sync, startup
  /// pass) without triggering a second one.
  Future<void> awaitInitial();

  void publishLoading();
  void publishApps(List<AppModel> apps);
  void publishError(Object error, StackTrace stackTrace);

  /// Re-reads the catalog through the owner and publishes the list.
  Future<void> reload();
}

/// Finds the current catalog entry for an app id.
abstract interface class AppVersionCatalog {
  /// Throws when [appId] is not present in the current catalog.
  Future<AppModel> findApp(String appId);
}

/// Node.js metadata effects for LTS labels.
///
/// The adapter owns URL selection, the 24-hour cache file and transport; the
/// lookup policy only receives maps.
abstract interface class AppVersionMetadata {
  /// The nodejs/Release schedule, or null when offline with no cache.
  Future<Map<String, dynamic>?> nodeSchedule();

  /// LTS labels from the release index, restricted to [knownVersions].
  /// Empty when offline or unreachable.
  Future<Map<String, String>> nodeReleaseLtsLabels(List<String> knownVersions);
}
