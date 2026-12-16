import 'dart:async';
import 'dart:io';

import 'package:dev_stack/core/config/app_config.dart';
import 'package:dev_stack/core/services/background_process.dart';
import 'package:dev_stack/core/services/ssl_preference.dart';
import 'package:dev_stack/core/services/ssl_service.dart';
import 'package:flutter_test/flutter_test.dart';

const _root = '/tmp/devstack-ssl-state-test';

/// One stored flag with a listener registry, so tests can hold the first value
/// pending and then deliver it, without touching Settings or a certificate
/// store.
final class _FakePreference implements SslCertificatePreference {
  _FakePreference({this.stored});

  bool? stored;
  final List<void Function(bool?)> listeners = [];
  final List<bool> writes = [];

  @override
  bool? read() => stored;

  @override
  void Function() listen(void Function(bool? installed) listener) {
    listeners.add(listener);
    return () => listeners.remove(listener);
  }

  @override
  Future<void> write(bool installed) async {
    writes.add(installed);
    stored = installed;
    for (final listener in List.of(listeners)) {
      listener(installed);
    }
  }

  /// Delivers a later Settings value, like a real persisted change.
  void emit(bool? installed) {
    stored = installed;
    for (final listener in List.of(listeners)) {
      listener(installed);
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    AppConfig.initialize(baseDir: _root);
    SslService.debugStatusProbe = null;
    SslService.debugMkcertPath = null;
    BackgroundProcess.debugRun = null;
    BackgroundProcess.debugRunElevated = null;
  });

  tearDown(() {
    SslService.debugStatusProbe = null;
    SslService.debugMkcertPath = null;
    BackgroundProcess.debugRun = null;
    BackgroundProcess.debugRunElevated = null;
  });

  group('startup readiness', () {
    test(
      'a pending preference leaves the service unready until it arrives',
      () async {
        final preference = _FakePreference();
        final service = SslService(preference);
        addTearDown(service.dispose);

        expect(service.isReady, isFalse);
        expect(await service.start(), isFalse);
        expect(service.isReady, isFalse);

        var released = false;
        unawaited(service.ready.then((_) => released = true));
        await pumpEventQueue();
        expect(released, isFalse);

        preference.stored = false;
        preference.emit(false);
        await pumpEventQueue();
        expect(released, isTrue);
        expect(service.isReady, isTrue);
        expect(service.isInstalled, isFalse);
      },
    );

    test('a stored value completes start and ready immediately', () async {
      final preference = _FakePreference(stored: true);
      final service = SslService(preference);
      addTearDown(service.dispose);

      expect(await service.start(), isTrue);
      expect(service.isReady, isTrue);
      await service.ready;
      expect(service.isInstalled, isTrue);
    });
  });

  group('action outcomes', () {
    test(
      'an unsuccessful verified uninstall leaves the failure visible',
      () async {
        final preference = _FakePreference(stored: true);
        final service = SslService(preference);
        addTearDown(service.dispose);
        await service.start();

        SslService.debugStatusProbe = () async => true;
        BackgroundProcess.debugRunElevated = (_, _) async =>
            ProcessResult(1, 1, '', 'uninstall failed');
        await service.uninstallRootCA();

        expect(service.hasError, isTrue);
        expect(service.isInstalled, isTrue);
        expect(preference.writes, isEmpty);
      },
    );

    test('a later successful action clears the earlier failure', () async {
      final preference = _FakePreference(stored: true);
      final service = SslService(preference);
      addTearDown(service.dispose);
      await service.start();

      SslService.debugStatusProbe = () async => true;
      BackgroundProcess.debugRunElevated = (_, _) async =>
          ProcessResult(1, 1, '', 'uninstall failed');
      await service.uninstallRootCA();
      expect(service.hasError, isTrue);

      // The next action starts from a clean outcome and finds the CA still
      // installed, so it writes no preference and must not report a failure.
      SslService.debugStatusProbe = () async => true;
      service.beginAction();
      await service.initializeRootCA();

      expect(service.hasError, isFalse);
      expect(service.isInstalled, isTrue);
      expect(preference.writes, isEmpty);
    });
  });

  group('runtime status emissions', () {
    test('the first data frame is the baseline, not a transition', () async {
      final preference = _FakePreference(stored: true);
      final service = SslService(preference);
      addTearDown(service.dispose);

      final statuses = <bool?>[];
      final stop = service.addStatusListener(statuses.add);
      addTearDown(stop);
      expect(statuses, [null]);

      await service.start();
      expect(statuses, [null, true]);
    });

    test(
      'a failed action emits unknown, the next success emits the bool',
      () async {
        final preference = _FakePreference(stored: true);
        final service = SslService(preference);
        addTearDown(service.dispose);
        await service.start();

        final statuses = <bool?>[];
        final stop = service.addStatusListener(statuses.add);
        addTearDown(stop);
        expect(statuses, [true]);

        SslService.debugStatusProbe = () async => true;
        BackgroundProcess.debugRunElevated = (_, _) async =>
            ProcessResult(1, 1, '', 'uninstall failed');
        await service.uninstallRootCA();
        expect(statuses, [true, null]);
        expect(service.hasError, isTrue);

        SslService.debugStatusProbe = () async => true;
        service.beginAction();
        await service.initializeRootCA();
        expect(statuses.last, true);
        expect(service.hasError, isFalse);
      },
    );

    test('a persisted change emits the new runtime status', () async {
      final preference = _FakePreference(stored: true);
      final service = SslService(preference);
      addTearDown(service.dispose);
      await service.start();

      final statuses = <bool?>[];
      final stop = service.addStatusListener(statuses.add);
      addTearDown(stop);

      preference.emit(false);
      expect(statuses, [true, false]);
      expect(service.isInstalled, isFalse);
      expect(service.hasError, isFalse);
    });
  });
}
