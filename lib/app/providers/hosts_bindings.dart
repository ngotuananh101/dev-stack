import 'package:flutter_riverpod/misc.dart' show Override;

import '../../features/hosts/application/hosts_managed_block.dart';
import '../../features/hosts/data/hosts_file_adapter.dart';
import '../../features/hosts/presentation/providers/hosts_dependencies.dart';

/// Binds the Hosts dependency slots to their concrete adapters.
///
/// One native adapter serves both the manual editor boundary and the managed
/// block operation, so there is a single access path, encoding, and
/// privileged-write implementation. The managed-block operation reads through
/// the adapter's lenient managed read, which keeps Sites' previous fallback
/// until phase 3b moves them onto this capability.
///
/// Tests that need a scripted document boundary override
/// `hostsDocumentPortProvider` directly; [adapter] exists for tests that want
/// the real composition over a temporary target.
List<Override> hostsOverrides({
  HostsFileAdapter adapter = const HostsFileAdapter(),
}) => [
  hostsDocumentPortProvider.overrideWithValue(adapter),
  hostsManagedBlockProvider.overrideWithValue(
    HostsManagedBlock(read: adapter.readLenient, write: adapter.write),
  ),
];
