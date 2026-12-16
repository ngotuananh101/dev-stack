import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/hosts_managed_block.dart';
import '../../domain/hosts_document_port.dart';

/// Dependency slots for the Hosts feature.
///
/// The slots name only domain/application contracts: the document boundary and
/// the managed-block operation. No `dart:io`, native adapter, or privilege
/// runner appears here. Composition binds them (see
/// `lib/app/providers/hosts_bindings.dart`) and `lib/main.dart` mounts the
/// overrides in the existing ready scope.
///
/// Presentation pages and widgets must not import this module; they use
/// `hosts_controller.dart`, which exposes the path, load and save without
/// re-exporting the slots.

/// The manual editor boundary. Bound by composition to the native adapter.
final hostsDocumentPortProvider = Provider<HostsDocumentPort>((ref) {
  throw StateError(
    'hostsDocumentPortProvider must be bound by the app composition '
    '(hostsOverrides).',
  );
});

/// The managed-block operation Sites consumes. Bound by composition over the
/// same adapter, so there is one privileged file path.
final hostsManagedBlockProvider = Provider<HostsManagedBlock>((ref) {
  throw StateError(
    'hostsManagedBlockProvider must be bound by the app composition '
    '(hostsOverrides).',
  );
});
