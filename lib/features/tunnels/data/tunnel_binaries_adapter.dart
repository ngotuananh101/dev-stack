import 'dart:async';

import 'package:dio/dio.dart';

import '../application/tunnel_binaries.dart';
import '../application/tunnel_process.dart';
import 'tunnel_downloader_service.dart';

/// Maps the framework-neutral binary port to the existing Dio downloader.
final class TunnelBinariesAdapter implements TunnelBinaries {
  TunnelBinariesAdapter(this._downloader);

  final TunnelDownloaderService _downloader;

  @override
  String getBinaryPath(String provider) =>
      _downloader.getBinaryPath(provider);

  @override
  Future<bool> isBinaryDownloaded(String provider) =>
      _downloader.isBinaryDownloaded(provider);

  @override
  Future<void> downloadBinary(
    String provider, {
    void Function(double progress)? onProgress,
    TunnelCancellation? cancellation,
  }) async {
    CancelToken? token;
    StreamSubscription<String>? cancellationSubscription;

    if (cancellation != null) {
      token = CancelToken();
      if (cancellation.isCancelled) {
        token.cancel();
      } else {
        cancellationSubscription = cancellation.whenCancelled
            .asStream()
            .listen((reason) {
              if (!token!.isCancelled) token.cancel(reason);
            });
      }
    }

    try {
      await _downloader.downloadBinary(
        provider,
        onProgress: onProgress,
        cancelToken: token,
      );
    } finally {
      await cancellationSubscription?.cancel();
    }
  }
}
