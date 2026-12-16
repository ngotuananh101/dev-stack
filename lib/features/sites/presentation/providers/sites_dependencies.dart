import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/site_cli_startup.dart';
import '../../application/site_mutation_workflow.dart';
import '../../domain/site_editor_files.dart';
import '../../domain/site_effects.dart';
import '../../domain/site_folders.dart';
import '../../domain/site_php_option.dart';
import '../../domain/site_store.dart';
import '../../domain/site_webserver_availability.dart';

/// Dependency slots for the Sites feature.
///
/// The slots name only domain/application contracts: no SQLite store, `dart:io`
/// adapter, certificate service or process manager appears here. Composition
/// binds them (see `lib/app/providers/sites_bindings.dart`) and `lib/main.dart`
/// mounts the overrides in the existing ready scope.
///
/// The slots are not coupled to the auto-disposed Sites UI provider: the store
/// and workflow providers are plain (keep-alive) so a mutation can be started
/// from a caller that never mounted the page and still share the one instance.
///
/// Presentation pages and widgets must not import this module; they use
/// `sites_controller.dart`, which exposes projections and actions without
/// re-exporting the slots.
final siteStoreProvider = Provider<SiteStore>((ref) {
  throw StateError(
    'siteStoreProvider must be bound by the app composition (sitesOverrides).',
  );
});

final siteFileEffectsProvider = Provider<SiteFileEffects>((ref) {
  throw StateError(
    'siteFileEffectsProvider must be bound by the app composition '
    '(sitesOverrides).',
  );
});

/// The config/certificate/log editor boundary. Bound by composition over the
/// same SSL service and path helpers as the vhost adapter, so both resolve the
/// identical files. Reading this provider never touches the filesystem or the
/// certificate service.
final siteEditorFilesProvider = Provider<SiteEditorFiles>((ref) {
  throw StateError(
    'siteEditorFilesProvider must be bound by the app composition '
    '(sitesOverrides).',
  );
});

final siteCliLifecycleProvider = Provider<SiteCliLifecycle>((ref) {
  throw StateError(
    'siteCliLifecycleProvider must be bound by the app composition '
    '(sitesOverrides).',
  );
});

final siteLogSinkProvider = Provider<SiteLogSink>((ref) {
  throw StateError(
    'siteLogSinkProvider must be bound by the app composition '
    '(sitesOverrides).',
  );
});

/// The managed hosts write, adapted by composition over the Hosts capability.
final siteManagedHostsProvider = Provider<Future<bool> Function(List<String>)>((
  ref,
) {
  throw StateError(
    'siteManagedHostsProvider must be bound by the app composition '
    '(sitesOverrides).',
  );
});

final siteMutationWorkflowProvider = Provider<SiteMutationWorkflow>((ref) {
  throw StateError(
    'siteMutationWorkflowProvider must be bound by the app composition '
    '(sitesOverrides).',
  );
});

/// The startup workflow that spawns persisted auto-start CLI sites.
///
/// Bound over the same store, CLI lifecycle and log sink the workflow uses, so
/// the desktop lifecycle never imports the concrete manager or a logger. The
/// UI never reads this slot, so mounting the Sites page cannot start anything.
final siteCliStartupProvider = Provider<SiteCliStartup>((ref) {
  throw StateError(
    'siteCliStartupProvider must be bound by the app composition '
    '(sitesOverrides).',
  );
});

/// The installed PHP apps the Sites forms offer and the batch planner selects.
///
/// Composition projects the Apps catalog onto [SitePhpOption]; the Sites
/// presentation never imports Apps wiring.
final sitePhpOptionsSourceProvider = Provider<AsyncValue<List<SitePhpOption>>>((ref) {
  throw StateError(
    'sitePhpOptionsSourceProvider must be bound by the app composition '
    '(sitesOverrides).',
  );
});

/// Which webserver families are installed, from the same Apps projection.
final siteWebserverAvailabilitySourceProvider =
    Provider<SiteWebserverAvailability>((ref) {
      throw StateError(
        'siteWebserverAvailabilitySourceProvider must be bound by the app '
        'composition (sitesOverrides).',
      );
    });

/// The stored domain template the batch-create confirmation names.
///
/// It keeps the Settings `AsyncValue` shape, so the page still reads a snapshot
/// at the moment the flow starts and skips while the value is not ready.
final siteTemplateSourceProvider = Provider<AsyncValue<String>>((ref) {
  throw StateError(
    'siteTemplateSourceProvider must be bound by the app composition '
    '(sitesOverrides).',
  );
});

/// The folder enumeration and existence boundary for batch create and forms.
final siteFolderGatewayProvider = Provider<SiteFolderGateway>((ref) {
  throw StateError(
    'siteFolderGatewayProvider must be bound by the app composition '
    '(sitesOverrides).',
  );
});
