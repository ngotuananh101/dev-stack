import 'tunnel_process.dart';

/// Binary lookup, download and update operations for tunnel providers.
abstract interface class TunnelBinaries {
  String getBinaryPath(String provider);

  Future<bool> isBinaryDownloaded(String provider);

  Future<void> downloadBinary(
    String provider, {
    void Function(double progress)? onProgress,
    TunnelCancellation? cancellation,
  });
}
