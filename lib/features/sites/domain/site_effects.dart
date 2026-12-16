import 'site_model.dart';

/// Typed filesystem/certificate effects the mutation workflow coordinates.
///
/// Plain Dart: the adapter owns `dart:io`, paths, the settings bind policy and
/// the certificate files. The workflow decides when and in what order these
/// effects run, without knowing where the files live.
abstract interface class SiteFileEffects {
  /// Generates the nginx, Apache and Caddy vhost files for [site].
  Future<void> writeVhosts(SiteModel site);

  /// Removes the vhost files, the certificate directory and the log directory
  /// for [site]. Callers treat a failure as a best-effort warning.
  Future<void> removeVhosts(SiteModel site);

  /// Whether both the certificate and the key file exist for [domain].
  Future<bool> hasCertificate(String domain);

  /// Generates the certificate for [domain]. [force] bypasses the
  /// existing-file cache.
  Future<void> generateCertificate(String domain, {required bool force});

  /// Removes the certificate directory for [domain], when it exists.
  Future<void> removeCertificate(String domain);
}

/// The managed CLI lifecycle the workflow drives.
///
/// The root process manager implements it, so every caller shares one manager
/// and one process registry.
abstract interface class SiteCliLifecycle {
  Future<bool> startSite(SiteModel site);

  Future<bool> restartSite(SiteModel site);

  Future<bool> stopSite(int siteId);
}

/// The log sinks the workflow reports through.
///
/// A void callback matches the existing fire-and-forget logging semantics: the
/// logger serializes writes itself.
final class SiteLogSink {
  const SiteLogSink({required this.warning, required this.error});

  final void Function(String message) warning;
  final void Function(String message) error;
}
