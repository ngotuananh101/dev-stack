import 'package:dev_stack/app/application/ssl_transition_effect.dart';

import 'dart:io';

import 'package:dev_stack/core/config/app_config.dart';
import 'package:dev_stack/core/services/background_process.dart';
import 'package:dev_stack/core/services/ssl_preference.dart';
import 'package:dev_stack/core/services/ssl_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// A stored flag that never changes on its own.
final class _FixedPreference implements SslCertificatePreference {
  _FixedPreference(this.stored);

  bool? stored;
  final List<bool> writes = [];

  @override
  bool? read() => stored;

  @override
  void Function() listen(void Function(bool? installed) listener) => () {};

  @override
  Future<void> write(bool installed) async {
    writes.add(installed);
    stored = installed;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    AppConfig.initialize(
      baseDir: Directory.systemTemp.createTempSync('devstack-ssl-effect-').path,
    );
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

  test('the initial known value never reconfigures', () {
    var passes = 0;
    final effect = SslTransitionEffect(reconfigure: () async => passes++);

    effect.update(null); // loading
    effect.update(false); // first known value
    expect(passes, 0);
    expect(effect.lastKnown, isFalse);
  });

  test('repeated and unknown emissions never reconfigure', () async {
    var passes = 0;
    final effect = SslTransitionEffect(reconfigure: () async => passes++);

    effect.update(false);
    effect.update(false);
    await pumpEventQueue();

    expect(passes, 0);
  });

  test('a change between two known bools runs one installer pass', () async {
    var passes = 0;
    final effect = SslTransitionEffect(reconfigure: () async => passes++);

    effect.update(false);
    effect.update(true);
    await pumpEventQueue();
    expect(passes, 1);

    effect.update(true);
    effect.update(false);
    await pumpEventQueue();
    expect(passes, 2);
  });

  test(
    'an error frame breaks adjacency, so the next value is a baseline',
    () async {
      var passes = 0;
      final effect = SslTransitionEffect(reconfigure: () async => passes++);

      effect.update(true);
      effect.update(null); // error or loading frame
      effect.update(false); // fresh baseline, not a true -> false change
      await pumpEventQueue();

      expect(passes, 0);
      expect(effect.lastKnown, isFalse);

      effect.update(true);
      await pumpEventQueue();
      expect(passes, 1);
    },
  );

  test('runtime true to false from a verification pass triggers one pass', () async {
    // The old MainScreen listened to the runtime widget-facing status, not the
    // stored Settings row: a verification that finds the CA gone emits a data
    // false without writing any preference, and that still reconfigures.
    final preference = _FixedPreference(true);
    final service = SslService(preference);
    addTearDown(service.dispose);
    await service.start();
    addTearDown(() => SslService.debugStatusProbe = null);

    var passes = 0;
    final effect = SslTransitionEffect(reconfigure: () async => passes++);
    final stop = service.addStatusListener(effect.update);
    addTearDown(stop);
    expect(passes, 0);

    // Verification finishes without the CA: the action reports the runtime
    // false, but nothing is persisted (a failed install writes no preference).
    SslService.debugStatusProbe = () async => false;
    SslService.debugMkcertPath = '/bin/true';
    addTearDown(() => SslService.debugMkcertPath = null);
    BackgroundProcess.debugRun = (_, _) async => ProcessResult(0, 0, '', '');
    BackgroundProcess.debugRunElevated = (_, _) async =>
        ProcessResult(0, 0, '', '');

    await service.initializeRootCA(askPermission: (_) async => true);

    await pumpEventQueue();
    expect(effect.lastKnown, isFalse);
    expect(passes, 1);
    expect(preference.writes, isEmpty);
  });
}
