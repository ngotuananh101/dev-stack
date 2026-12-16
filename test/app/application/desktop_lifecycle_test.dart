import 'dart:async';

import 'package:dev_stack/app/application/desktop_lifecycle.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('DesktopStartup', () {
    test('pending SSL does not delay the ordered startup stages', () async {
      final order = <String>[];
      final sslGate = Completer<void>();

      final startup = DesktopStartup(
        initiateSsl: () {
          order.add('ssl');
          // The prompt stays open for the whole startup: this future never
          // completes, so any stage that awaited it would hang the test.
          unawaited(sslGate.future);
        },
        startTunnels: () => order.add('tunnels'),
        startCliSites: () async => order.add('cli'),
        startSupervisor: () async => order.add('supervisor'),
        startCron: () => order.add('cron'),
        isActive: () => true,
      );

      await startup.run();

      expect(order, ['ssl', 'tunnels', 'cli', 'supervisor', 'cron']);
      expect(sslGate.isCompleted, isFalse);
    });

    test('SSL is initiated even when tunnel enumeration throws', () async {
      final order = <String>[];
      final startup = DesktopStartup(
        initiateSsl: () => order.add('ssl'),
        startTunnels: () {
          order.add('tunnels');
          throw StateError('tunnel store unavailable');
        },
        startCliSites: () async => order.add('cli'),
        startSupervisor: () async => order.add('supervisor'),
        startCron: () => order.add('cron'),
        isActive: () => true,
      );

      // SSL initiation must not depend on tunnel enumeration: the failing
      // stage propagates, but it runs after SSL was already initiated.
      await expectLater(startup.run(), throwsA(isA<StateError>()));
      expect(order, ['ssl', 'tunnels']);
    });

    test('each tunnel is started without waiting for the next', () async {
      final order = <String>[];
      final startup = DesktopStartup(
        initiateSsl: () => order.add('ssl'),
        startTunnels: () {
          order.add('tunnel-1');
          order.add('tunnel-2');
        },
        startCliSites: () async => order.add('cli'),
        startSupervisor: () async => order.add('supervisor'),
        startCron: () => order.add('cron'),
        isActive: () => true,
      );

      final running = startup.run();

      // The SSL initiation and tunnel starts happen synchronously, before the
      // first await; SSL comes first because it never depends on tunnel
      // enumeration. The CLI stage is the first one that yields, so Supervisor
      // and Cron are still pending at this point.
      expect(order, ['ssl', 'tunnel-1', 'tunnel-2', 'cli']);
      await running;
      expect(order, [
        'ssl',
        'tunnel-1',
        'tunnel-2',
        'cli',
        'supervisor',
        'cron',
      ]);
    });

    test('stops after CLI when the owner is no longer active', () async {
      final order = <String>[];
      var active = true;
      final startup = DesktopStartup(
        initiateSsl: () {},
        startTunnels: () {},
        startCliSites: () async {
          order.add('cli');
          active = false;
        },
        startSupervisor: () async => order.add('supervisor'),
        startCron: () => order.add('cron'),
        isActive: () => active,
      );

      await startup.run();

      expect(order, ['cli']);
    });

    test('stops after Supervisor when the owner is no longer active', () async {
      final order = <String>[];
      var active = true;
      final startup = DesktopStartup(
        initiateSsl: () {},
        startTunnels: () {},
        startCliSites: () async => order.add('cli'),
        startSupervisor: () async {
          order.add('supervisor');
          active = false;
        },
        startCron: () => order.add('cron'),
        isActive: () => active,
      );

      await startup.run();

      expect(order, ['cli', 'supervisor']);
    });

    test('does not check activity until an awaited stage has run', () async {
      var checks = 0;
      final startup = DesktopStartup(
        initiateSsl: () {},
        startTunnels: () {},
        startCliSites: () async {},
        startSupervisor: () async {},
        startCron: () {},
        isActive: () {
          checks++;
          return true;
        },
      );

      await startup.run();

      expect(checks, 2);
    });
  });

  group('DesktopShutdown', () {
    test('runs graceful stages, Cron, then synchronous cleanup', () async {
      final order = <String>[];
      final shutdown = DesktopShutdown(
        stopApps: () async {
          order.add('apps:start');
          await Future<void>.delayed(Duration.zero);
          order.add('apps:done');
        },
        stopCliSites: () async {
          order.add('cli:start');
          await Future<void>.delayed(Duration.zero);
          order.add('cli:done');
        },
        stopSupervisor: () async {
          order.add('supervisor:start');
          await Future<void>.delayed(Duration.zero);
          order.add('supervisor:done');
        },
        stopCron: () => order.add('cron'),
        stopCliSitesSync: () => order.add('cli-sync'),
        stopSupervisorSync: () => order.add('supervisor-sync'),
      );

      await shutdown.run();

      expect(order, [
        'apps:start',
        'apps:done',
        'cli:start',
        'cli:done',
        'supervisor:start',
        'supervisor:done',
        'cron',
        'cli-sync',
        'supervisor-sync',
      ]);
    });

    test(
      'synchronous cleanup still runs when a graceful stage throws',
      () async {
        final order = <String>[];
        final shutdown = DesktopShutdown(
          stopApps: () async => order.add('apps'),
          stopCliSites: () async {
            order.add('cli');
            throw StateError('graceful stop failed');
          },
          stopSupervisor: () async => order.add('supervisor'),
          stopCron: () => order.add('cron'),
          stopCliSitesSync: () => order.add('cli-sync'),
          stopSupervisorSync: () => order.add('supervisor-sync'),
        );

        // The failure still propagates: the caller decides how to report it.
        await expectLater(shutdown.run(), throwsA(isA<StateError>()));

        // The stages after the failure are skipped, but the synchronous final
        // cleanup is not: it is the last chance to kill children before the
        // window goes away.
        expect(order, ['apps', 'cli', 'cli-sync', 'supervisor-sync']);
      },
    );
  });
}
