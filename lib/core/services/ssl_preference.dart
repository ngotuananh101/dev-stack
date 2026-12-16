/// The certificate preference the SSL adapter reads and writes.
///
/// Plain Dart seam: `SslService` lives in core and must not import the Settings
/// feature. Composition adapts this to the one Settings source, so the SSL
/// status and the stored flag stay the same value.
library;

abstract interface class SslCertificatePreference {
  /// The stored flag, or null before the first Settings read completes.
  bool? read();

  /// Emits the stored flag on every change, and the current value immediately
  /// when [fireImmediately] is set. A null payload means "not known yet".
  void Function() listen(void Function(bool? installed) listener);

  /// Persists the flag.
  Future<void> write(bool installed);
}

/// What the SSL install prompt asks the user, and the exact command behind it.
class SslInstallPrompt {
  const SslInstallPrompt({
    required this.title,
    required this.message,
    required this.command,
  });

  final String title;
  final String message;
  final String command;
}

/// Where a privileged install is: the caller shows [message] to the user, and
/// [status] tells it which shape to use — a toast for the start and the
/// success, an alert for a failure.
class SslInstallProgress {
  const SslInstallProgress({required this.status, required this.message});

  final InstallStatus status;
  final String message;
}

enum InstallStatus {
  /// The command has been started; it may still be waiting on the desktop's
  /// authentication dialog.
  starting,
  succeeded,
  failed,
}
