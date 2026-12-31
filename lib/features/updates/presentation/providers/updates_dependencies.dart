import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/check_for_updates.dart';
import '../../domain/release.dart';

final checkForUpdatesProvider = Provider<CheckForUpdates>(
  (ref) =>
      throw StateError('Bind checkForUpdatesProvider via updatesOverrides.'),
);
final openReleaseProvider = Provider<Future<bool> Function(Release)>(
  (ref) => throw StateError('Bind openReleaseProvider via updatesOverrides.'),
);
