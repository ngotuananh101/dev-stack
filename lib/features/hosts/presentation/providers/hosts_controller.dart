import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/hosts_controller.dart';
import 'hosts_dependencies.dart';

/// Presentation-facing state and actions for the Hosts feature.
///
/// The page imports this module only. It exposes the controller over the bound
/// document port and deliberately does not re-export the dependency slots: the
/// concrete adapter and managed-block operation are bound once by the app
/// composition.
final hostsControllerProvider = Provider<HostsController>(
  (ref) => HostsController(ref.watch(hostsDocumentPortProvider)),
);
