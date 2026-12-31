import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/check_for_updates.dart';
import 'updates_dependencies.dart';

export '../../application/check_for_updates.dart' show UpdateStatus;

final updateTargetProvider = Provider((ref) {
  final check = ref.watch(checkForUpdatesProvider);
  return (installed: check.installed, platform: check.platform);
});

final updatesControllerProvider =
    NotifierProvider<UpdatesController, UpdateResult?>(UpdatesController.new);

/// One check at a time per app session. The manual dialog takes precedence
/// over a pending startup toast and never displays an old release on retry.
final class UpdatesController extends Notifier<UpdateResult?> {
  bool _started = false;
  bool _manual = false;
  bool _checking = false;

  @override
  UpdateResult? build() => null;

  Future<String?> checkAtStartup() async {
    if (_started || _manual) return null;
    _started = true;
    await _check();
    if (!ref.mounted || _manual) return null;
    return state?.available?.version;
  }

  Future<void> checkManually() {
    _manual = true;
    return _check();
  }

  Future<void> _check() async {
    if (_checking) return;
    _checking = true;
    state = null;
    try {
      final result = await ref.read(checkForUpdatesProvider)();
      if (ref.mounted) state = result;
    } finally {
      _checking = false;
    }
  }

  Future<bool> openRelease() async {
    final release = state?.available;
    if (release == null) return false;
    try {
      return await ref.read(openReleaseProvider)(release);
    } on Exception {
      return false;
    }
  }
}
