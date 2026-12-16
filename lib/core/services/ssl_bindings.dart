import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;

import 'ssl_preference.dart';
import 'ssl_service.dart';

// Composition seam for the certificate adapter.
//
// `SslService` is a plain core class: it reads, listens to and writes one
// stored bool through `SslCertificatePreference`. The app composition binds
// this slot to the single Settings source (see
// `lib/app/providers/desktop_bindings.dart`), so core never imports the
// Settings feature and every consumer observes the same instance.

final sslCertificatePreferenceProvider = Provider<SslCertificatePreference>((
  ref,
) {
  throw StateError(
    'sslCertificatePreferenceProvider must be bound by the app composition '
    '(settingsOverrides).',
  );
});

/// The one SSL adapter for this root scope.
///
/// Reading it starts the preference listener exactly once; the composition
/// owns its lifetime, and the feature data layers read the same instance the
/// Settings page drives.
final sslServiceProvider = Provider<SslService>((ref) {
  final service = SslService(ref.watch(sslCertificatePreferenceProvider));
  ref.onDispose(service.dispose);
  unawaited(service.start());
  return service;
});

/// The runtime certificate status in the shape the old notifier exposed:
/// `AsyncData(bool)` for a known status, `AsyncLoading` before the first
/// value, and `AsyncError` after a failed action. Settings shows it and the
/// webserver effect reacts to it; a persisted preference write is not needed
/// for an action that failed verification to change what is displayed.
final sslRuntimeStatusProvider = sslRuntimeStatusFor(sslServiceProvider);

/// The runtime status notifier over one certificate adapter. Split out so a
/// test can bind a scripted adapter without the real [SslService].
NotifierProvider<SslRuntimeStatusNotifier, AsyncValue<bool>>
sslRuntimeStatusFor(ProviderListenable<SslService> service) =>
    NotifierProvider<SslRuntimeStatusNotifier, AsyncValue<bool>>(
      () => SslRuntimeStatusNotifier(service),
    );

class SslRuntimeStatusNotifier extends Notifier<AsyncValue<bool>> {
  SslRuntimeStatusNotifier(this._service);

  final ProviderListenable<SslService> _service;

  @override
  AsyncValue<bool> build() {
    final ssl = ref.watch(_service);
    final stop = ssl.addStatusListener(_onStatus);
    ref.onDispose(stop);
    return _snapshot(ssl);
  }

  void _onStatus(bool? value) {
    state = _snapshot(ref.read(_service), value: value);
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
