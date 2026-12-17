import 'package:launch_at_startup/launch_at_startup.dart';

import '../config/app_brand.dart';

/// Whether a settings change may write the OS startup registration.
///
/// A change is only a user decision when it moves between two recorded
/// values. The first value a session reads is not one: after the storage
/// cutover the persisted default is `false`, and treating that as an opt-out
/// would silently remove a registration the user enabled in an earlier
/// version.
bool shouldSyncLaunchAtLogin(bool? previous, bool? next) =>
    previous != null && next != null && previous != next;

void syncLaunchAtLogin({
  required bool enabled,
  required String registrationId,
  required String executablePath,
  LaunchAtLogin? Function(String id, String displayName) create =
      LaunchAtLogin.createWithIdAndDisplayName,
}) {
  // Keep the registration key independent of user-facing branding.
  final login = create(registrationId, appDisplayName);
  if (login == null) {
    throw StateError('Could not create a startup registration');
  }

  try {
    if (enabled) {
      if (!login.setProgram(executablePath, const ['--minimized']) ||
          !login.enable()) {
        throw StateError('Could not enable startup with --minimized');
      }
    } else if (!login.disable()) {
      // Disable also removes entries that Windows already marked inactive.
      throw StateError('Could not remove the startup registration');
    }
  } finally {
    login.dispose();
  }
}
