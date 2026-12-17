import 'dart:async';
import 'dart:io';

import 'package:dev_stack/app/application/windows_profile_startup.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final target = Directory('unused-by-test');

  test(
    'requests restart only after publication and never opens on that launch',
    () async {
      final publication = Completer<bool>();
      final restart = Completer<void>();
      final restarted = Completer<void>();
      final startup = WindowsProfileStartup(
        supportDirectory: () async => target,
        migrate: (_) => publication.future,
        restart: () {
          restarted.complete();
          return restart.future;
        },
      );

      final opening = startup.prepare();
      await Future<void>.delayed(Duration.zero);
      expect(restarted.isCompleted, isFalse);
      publication.complete(true);
      await restarted.future;
      restart.complete();
      expect(await opening, isNull);
    },
  );

  test('opens normally when migration is not needed', () async {
    final startup = WindowsProfileStartup(
      supportDirectory: () async => target,
      migrate: (_) async => false,
      restart: () async => fail('Unexpected restart'),
    );
    expect(await startup.prepare(), same(target));
  });

  test('a failed copy cannot restart or open the new profile', () async {
    final startup = WindowsProfileStartup(
      supportDirectory: () async => target,
      migrate: (_) async => throw const FileSystemException('Copy failed'),
      restart: () async => fail('Unexpected restart'),
    );
    await expectLater(startup.prepare(), throwsA(isA<Exception>()));
  });

  test('retries a failed restart without copying again', () async {
    var migrations = 0;
    var restartAttempts = 0;
    final startup = WindowsProfileStartup(
      supportDirectory: () async => target,
      migrate: (_) async {
        migrations++;
        return true;
      },
      restart: () async {
        if (++restartAttempts == 1) throw const ProcessException('fixture', []);
      },
    );
    await expectLater(startup.prepare(), throwsA(isA<Exception>()));
    expect(await startup.prepare(), isNull);
    expect(migrations, 1);
    expect(restartAttempts, 2);
  });
}
