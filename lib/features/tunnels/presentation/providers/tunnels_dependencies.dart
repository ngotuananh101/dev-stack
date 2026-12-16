import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../sites/domain/site_model.dart';
import '../../application/tunnel_runtime.dart';

final tunnelRuntimeProvider = Provider<TunnelRuntime>((ref) {
  throw StateError('tunnelRuntimeProvider must be bound by tunnelsOverrides.');
});

/// The Tunnels-owned read projection of the Sites list.
///
/// The create modal needs the local site domains for its Target Site dropdown.
/// It must not import Sites provider wiring, so Tunnels declares its own narrow
/// slot and composition binds it from the same live Sites list. The widget
/// reads it through `tunnels_controller.dart`; a standalone modal test binds a
/// fake projection instead of constructing Sites at all.
final tunnelSiteDomainOptionsSourceProvider =
    Provider<AsyncValue<List<String>>>((ref) {
      throw StateError(
        'tunnelSiteDomainOptionsSourceProvider must be bound by the app '
        'composition (sitesOverrides).',
      );
    });

/// Maps the Sites list projection to the domain options the create modal shows.
///
/// Composition uses this so the two features keep one expression of the
/// projection and the ordering follows the live Sites list.
AsyncValue<List<String>> projectTunnelSiteDomains(
  AsyncValue<List<SiteModel>> sites,
) {
  return sites.whenData((rows) => [for (final site in rows) site.domain]);
}
