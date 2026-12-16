import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/app_effects.dart';
import '../../domain/app_model.dart';

/// Dependency slots for the Apps feature.
///
/// The slots name only the domain/application contracts: no repository, Dio
/// client, cache file or platform check appears here. Composition binds them
/// (see `lib/app/providers/apps_bindings.dart`) over the one keep-alive Apps
/// owner, the root repository and the existing launcher/service manager.
///
/// Presentation pages and widgets must not import this module; they use
/// `apps_controller.dart`, which exposes projections and actions without
/// re-exporting the slots.

/// Downloads the platform catalog feed into the local cache.
final appCatalogFeedProvider = Provider<AppCatalogFeed>((ref) {
  throw StateError(
    'appCatalogFeedProvider must be bound by the app composition '
    '(appsOverrides).',
  );
});

/// The one keep-alive Apps list publication the catalog policy drives.
final appCatalogPublicationProvider = Provider<AppCatalogPublication>((ref) {
  throw StateError(
    'appCatalogPublicationProvider must be bound by the app composition '
    '(appsOverrides).',
  );
});

/// The published Apps list as a read-only projection.
///
/// Composition binds it to the existing `appsProvider`; observing it never
/// creates a second owner or triggers a second load.
final appCatalogListProvider = Provider<AsyncValue<List<AppModel>>>((ref) {
  throw StateError(
    'appCatalogListProvider must be bound by the app composition '
    '(appsOverrides).',
  );
});

/// The platform feed URL for the current OS.
final appCatalogUrlProvider = Provider<String>((ref) {
  throw StateError(
    'appCatalogUrlProvider must be bound by the app composition '
    '(appsOverrides).',
  );
});

/// Writes the silent catalog refresh's informational lines.
///
/// The policy receives this as a plain callback; composition binds it to the
/// app logger, and tests can pass a recorder without touching log files.
final appCatalogLogInfoProvider = Provider<void Function(String message)>((ref) {
  throw StateError(
    'appCatalogLogInfoProvider must be bound by the app composition '
    '(appsOverrides).',
  );
});

/// Resolves an app id against the current catalog list.
final appVersionCatalogProvider = Provider<AppVersionCatalog>((ref) {
  throw StateError(
    'appVersionCatalogProvider must be bound by the app composition '
    '(appsOverrides).',
  );
});

/// Node.js release metadata for LTS labels.
final appVersionMetadataProvider = Provider<AppVersionMetadata>((ref) {
  throw StateError(
    'appVersionMetadataProvider must be bound by the app composition '
    '(appsOverrides).',
  );
});
