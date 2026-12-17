import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/services/ssl_preference.dart';
import '../../core/services/ssl_service.dart';

final sslCertificatePreferenceProvider = Provider<SslCertificatePreference>((
  ref,
) {
  throw StateError(
    'sslCertificatePreferenceProvider must be bound by the app composition '
    '(settingsOverrides).',
  );
});

/// One lazy SSL adapter per root scope, shared by startup, Apps, Sites and
/// Settings. Observing any of those surfaces starts one preference listener.
final sslServiceProvider = Provider<SslService>((ref) {
  final service = SslService(ref.watch(sslCertificatePreferenceProvider));
  ref.onDispose(service.dispose);
  unawaited(service.start());
  return service;
});

/// Projects the adapter's live outcome, not just the last stored preference.
final sslRuntimeStatusProvider =
    NotifierProvider<_SslRuntimeStatus, AsyncValue<bool>>(
      _SslRuntimeStatus.new,
    );

final class _SslRuntimeStatus extends Notifier<AsyncValue<bool>> {
  @override
  AsyncValue<bool> build() {
    final ssl = ref.watch(sslServiceProvider);
    final stop = ssl.addStatusListener(_onStatus);
    ref.onDispose(stop);
    return _snapshot(ssl);
  }

  void _onStatus(bool? value) {
    state = _snapshot(ref.read(sslServiceProvider), value: value);
  }

  AsyncValue<bool> _snapshot(SslService service, {bool? value}) {
    if (service.hasError) {
      return AsyncError(service.error!, StackTrace.current);
    }
    final known = value ?? (service.isReady ? service.isInstalled : null);
    if (known == null) return const AsyncLoading();
    return AsyncData(known);
  }
}
