import 'dart:io';

import 'package:dev_stack/core/services/background_process.dart';
import 'package:dev_stack/core/services/ssl_preference.dart';
import 'package:dev_stack/core/services/ssl_service.dart';
import 'package:flutter_test/flutter_test.dart';

final class _DelayedPreference implements SslCertificatePreference {
  bool? stored;
  final List<void Function(bool?)> listeners = [];

  @override
  bool? read() => stored;

  @override
  void Function() listen(void Function(bool? installed) listener) {
    listeners.add(listener);
    return () => listeners.remove(listener);
  }

  @override
  Future<void> write(bool installed) async {
    stored = installed;
    for (final listener in List.of(listeners)) {
      listener(installed);
    }
  }

  void deliver(bool installed) {
    stored = installed;
    for (final listener in List.of(listeners)) {
      listener(installed);
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<String> commands;
  late List<String> prompts;

  setUp(() {
    commands = <String>[];
    prompts = <String>[];
    SslService.debugStatusProbe = () async {
      commands.add('status');
      return false;
    };
    BackgroundProcess.debugRun = (executable, arguments) async {
      commands.add('$executable ${arguments.join(' ')}');
      return ProcessResult(0, 0, '', '');
    };
    BackgroundProcess.debugRunElevated = (executable, arguments) async {
      commands.add('elevated $executable ${arguments.join(' ')}');
      return ProcessResult(0, 0, '', '');
    };
    SslService.debugMkcertPath = '/bin/true';
  });

  tearDown(() {
    SslService.debugStatusProbe = null;
    SslService.debugMkcertPath = null;
    BackgroundProcess.debugRun = null;
    BackgroundProcess.debugRunElevated = null;
  });

  test('no certificate probe or prompt runs while the first Settings value is pending', () async {
    final preference = _DelayedPreference();
    final service = SslService(preference);
    addTearDown(service.dispose);
    await service.start();
    expect(service.isReady, isFalse);

    final install = service.initializeRootCA(
      askPermission: (prompt) async {
        prompts.add(prompt.command);
        return true;
      },
    );

    // Give the install every chance to run while the value is unknown: no
    // status probe and no permission prompt may happen.
    await pumpEventQueue();
    for (var i = 0; i < 5; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(commands, isEmpty);
    expect(prompts, isEmpty);

    preference.deliver(false);
    await install;

    // The install then runs against the delivered value.
    expect(commands, isNotEmpty);
  });

  test('the probe runs only after the delivered value', () async {
    final preference = _DelayedPreference();
    final service = SslService(preference);
    addTearDown(service.dispose);
    await service.start();

    final install = service.initializeRootCA(askPermission: (_) async => true);
    await pumpEventQueue();
    expect(commands, isEmpty);

    preference.deliver(true);
    SslService.debugStatusProbe = () async {
      commands.add('status');
      return true;
    };
    await install;

    expect(commands, contains('status'));
    expect(commands.contains('status'), isTrue);
    // The status probe is the first probe, but resolving CAROOT may precede it.
    expect(commands.where((c) => c == 'status').length, 1);
  });
}
