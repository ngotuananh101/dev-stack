import 'dart:async';
import 'dart:io';

import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:dev_stack/app/providers/databases_bindings.dart';
import 'package:dev_stack/features/databases/data/redis_cli.dart';
import 'package:dev_stack/features/databases/application/redis_workflow.dart';
import 'package:dev_stack/features/databases/presentation/providers/redis_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

AppModel _app() => AppModel(
  appId: 'redis',
  name: 'Redis',
  categories: const ['database'],
  cliFilePath: '/fake/redis-cli',
);

ProcessResult _ok(String stdout, [String stderr = '']) =>
    ProcessResult(0, 0, stdout, stderr);

String _keyFromArgs(List<String> args) => args.last;

ProviderContainer _container(RedisProcessRunner runner) =>
    ProviderContainer.test(
      overrides: databasesOverrides(redis: RedisCli(run: runner)),
    );

void main() {
  group('Redis key probing', () {
    test('caps how many keys are probed per fetch', () {
      // Each probe is 2–4 `redis-cli` invocations; an unbounded probe list
      // spawns thousands of processes on a large database.
      expect(RedisWorkflow.maxProbedKeys, greaterThan(0));
      expect(RedisWorkflow.maxProbedKeys, lessThanOrEqualTo(100));
    });
  });

  group('RedisWorkflow.formatTtl', () {
    test('reports the Redis sentinel values', () {
      expect(RedisWorkflow.formatTtl(-1), 'No limit');
      expect(RedisWorkflow.formatTtl(-2), 'Expired');
    });

    test('formats seconds, minutes and hours', () {
      expect(RedisWorkflow.formatTtl(45), '45s');
      expect(RedisWorkflow.formatTtl(90), '1m 30s');
      expect(RedisWorkflow.formatTtl(3661), '1h 1m 1s');
    });
  });

  group('Redis.fetchKeys', () {
    test('switching from DB7 to DB12 stops a pending TTL probe', () async {
      final started = Completer<void>();
      final ttl = Completer<ProcessResult>();
      final staleCommands = <String>[];
      Future<ProcessResult> runner(String exe, List<String> args) async {
        if (args[1] == '7' && started.isCompleted) staleCommands.add(args[2]);
        if (args[2] == 'SCAN') {
          return _ok(args[1] == '7' ? '0\nold\n' : '0\nnew\n');
        }
        if (args[2] == 'TYPE') return _ok('string');
        if (args[2] == 'TTL' && args[1] == '7') {
          started.complete();
          return ttl.future;
        }
        return _ok('1');
      }

      final container = _container(runner);
      container.listen(redisProvider, (_, _) {});
      final controller = container.read(redisProvider.notifier);
      final first = controller.fetchKeys(_app(), 7);
      await started.future;
      await controller.fetchKeys(_app(), 12);
      ttl.complete(_ok('60'));
      await first;
      final keys = container.read(redisProvider).requireValue;
      expect(keys.single.key, 'new');
      expect(staleCommands, isEmpty);
    });

    test('disposal during SCAN prevents another page or key probe', () async {
      final scan = Completer<ProcessResult>();
      final commands = <String>[];
      Future<ProcessResult> runner(String exe, List<String> args) async {
        commands.add(args[2]);
        return scan.future;
      }

      final container = ProviderContainer(
        overrides: databasesOverrides(redis: RedisCli(run: runner)),
      );
      container.listen(redisProvider, (_, _) {});
      final first = container.read(redisProvider.notifier).fetchKeys(_app(), 7);
      expect(commands, ['SCAN']);
      container.dispose();
      scan.complete(_ok('9\nold\n'));
      await first;
      expect(commands, ['SCAN']);
    });

    test(
      'late delete cannot refresh DB7 over a newer DB12 selection',
      () async {
        final deletion = Completer<ProcessResult>();
        final scans = <String>[];
        Future<ProcessResult> runner(String exe, List<String> args) async {
          if (args[2] == 'DEL') return deletion.future;
          if (args[2] == 'SCAN') {
            scans.add(args[1]);
            return _ok('0\n');
          }
          return _ok('OK');
        }

        final container = _container(runner);
        container.listen(redisProvider, (_, _) {});
        final controller = container.read(redisProvider.notifier);
        final app = _app();
        final pending = controller.deleteKey(app, 7, 'item');
        await controller.fetchKeys(app, 12);
        deletion.complete(_ok('1'));
        await pending;
        expect(scans, ['12']);
      },
    );

    test('stops SCAN at 50 unique keys in encounter order', () async {
      final scanCalls = <List<String>>[];
      Future<ProcessResult> runner(String exe, List<String> args) async {
        if (args.contains('SCAN')) {
          scanCalls.add(List<String>.from(args));
          final cursor = args[3];
          if (cursor == '0') {
            final keys = List.generate(
              30,
              (i) => 'k${i.toString().padLeft(2, '0')}',
            );
            return _ok('7\n${keys.join('\n')}\n');
          }
          if (cursor == '7') {
            // 30 more keys (total 60 unique) plus a duplicate from first page.
            final keys = [
              'k00',
              ...List.generate(
                30,
                (i) => 'k${(i + 30).toString().padLeft(2, '0')}',
              ),
            ];
            return _ok('8\n${keys.join('\n')}\n');
          }
          return _ok('0\n');
        }
        if (args.contains('TYPE')) return _ok('string\n');
        if (args.contains('TTL')) return _ok('-1\n');
        if (args.contains('GET')) return _ok('value:${_keyFromArgs(args)}\n');
        return _ok('');
      }

      final container = _container(runner);
      await container.read(redisProvider.notifier).fetchKeys(_app(), 0);

      // Must stop scanning once 50 unique keys are collected; second page
      // already provided enough, so no third SCAN command should be issued.
      expect(scanCalls, hasLength(2));
      final state = container.read(redisProvider);
      final keys = state.requireValue;
      expect(keys, hasLength(50));
      expect(keys.first.key, 'k00');
      expect(keys.last.key, 'k49');
      expect(keys.map((e) => e.key).toSet(), hasLength(50));
    });

    test(
      'drops stale scan results and avoids launching further scan commands',
      () async {
        final firstScanCompleter = Completer<ProcessResult>();
        var scanCallCount = 0;
        Future<ProcessResult> runner(String exe, List<String> args) async {
          if (args.contains('SCAN')) {
            scanCallCount++;
            if (scanCallCount == 1) return firstScanCompleter.future;
            if (scanCallCount == 2) {
              return _ok('0\n${List.generate(3, (i) => 'new$i').join('\n')}\n');
            }
            fail('stale fetch must not launch further SCAN commands');
          }
          if (args.contains('TYPE')) return _ok('string\n');
          if (args.contains('TTL')) return _ok('-1\n');
          if (args.contains('GET')) return _ok('v\n');
          return _ok('');
        }

        final container = _container(runner);
        container.listen(redisProvider, (_, _) {});
        final notifier = container.read(redisProvider.notifier);

        final first = notifier.fetchKeys(_app(), 0, query: '*a*');
        await Future<void>.delayed(Duration.zero);
        final second = notifier.fetchKeys(_app(), 0, query: '*b*');

        // First scan command already started; completing it must not trigger
        // another scan/probe cycle for the stale fetch.
        firstScanCompleter.complete(
          _ok('9\n${List.generate(5, (i) => 'old$i').join('\n')}\n'),
        );

        await Future.wait([first, second]);
        final keys = container.read(redisProvider).requireValue;
        expect(keys.map((e) => e.key), ['new0', 'new1', 'new2']);
        expect(scanCallCount, 2);
      },
    );

    test(
      'drops stale probe results and avoids launching further probe commands',
      () async {
        final delayedTypeCompleter = Completer<ProcessResult>();
        var typeCalls = 0;
        var commandsAfterStale = 0;
        var staleFetchActive = true;
        Future<ProcessResult> runner(String exe, List<String> args) async {
          if (args.contains('SCAN')) {
            if (args[5] == '*a*') {
              return _ok('0\na1\na2\na3\n');
            }
            return _ok('0\nb1\n');
          }
          if (args.contains('TYPE')) {
            typeCalls++;
            final key = args.last;
            if (key == 'a1') return delayedTypeCompleter.future;
            if (key.startsWith('a') && !staleFetchActive) {
              commandsAfterStale++;
            }
            return _ok('string\n');
          }
          if (args.contains('TTL')) {
            if (args.last.startsWith('a') && !staleFetchActive) {
              commandsAfterStale++;
            }
            return _ok('-1\n');
          }
          if (args.contains('GET')) {
            if (args.last.startsWith('a') && !staleFetchActive) {
              commandsAfterStale++;
            }
            return _ok('v\n');
          }
          return _ok('');
        }

        final container = _container(runner);
        container.listen(redisProvider, (_, _) {});
        final notifier = container.read(redisProvider.notifier);

        final first = notifier.fetchKeys(_app(), 0, query: '*a*');
        await Future<void>.delayed(Duration.zero);
        final second = notifier.fetchKeys(_app(), 0, query: '*b*');
        staleFetchActive = false;

        delayedTypeCompleter.complete(_ok('string\n'));
        await Future.wait([first, second]);

        expect(container.read(redisProvider).requireValue.map((e) => e.key), [
          'b1',
        ]);
        // Commands already started for stale probes may finish, but no further
        // stale scan/probe commands should be launched after invalidation.
        expect(commandsAfterStale, 0);
        expect(typeCalls, greaterThanOrEqualTo(2));
      },
    );
  });

  group('Redis mutations', () {
    late ProviderContainer container;
    late Redis controller;
    late List<List<String>> calls;

    setUp(() {
      calls = [];
      Future<ProcessResult> runner(String exe, List<String> args) async {
        calls.add(List.of(args));
        if (args[2] == 'BGSAVE') throw Exception('Snapshot in progress');
        if (args[2] == 'SCAN') return _ok('0\ncart\n');
        if (args[2] == 'TYPE') return _ok('hash\n');
        if (args[2] == 'TTL') return _ok('90\n');
        if (args[2] == 'HLEN') return _ok('3\n');
        return _ok('OK\n');
      }

      container = _container(runner);
      container.listen(redisProvider, (_, _) {});
      controller = container.read(redisProvider.notifier);
    });

    test('keeps the selected index through expiry and refresh after a failed snapshot', () async {
      await controller.setKey(_app(), 12, 'item', 'two words', ttl: 90);
      expect(calls, [
        ['-n', '12', 'SET', 'item', 'two words'],
        ['-n', '12', 'EXPIRE', 'item', '90'],
        ['-n', '12', 'BGSAVE'],
        ['-n', '12', 'SCAN', '0', 'MATCH', '*', 'COUNT', '500'],
        ['-n', '12', 'TYPE', 'cart'],
        ['-n', '12', 'TTL', 'cart'],
        ['-n', '12', 'HLEN', 'cart'],
      ]);
      final key = container.read(redisProvider).requireValue.single;
      expect(key.key, 'cart');
      expect(key.length, 3);
      expect(key.type, 'hash');
      expect(key.rawTtl, 90);
      expect(key.ttl, '1m 30s');
    });

    test('zero TTL leaves the value persistent and delete targets only the selected key', () async {
      await controller.setKey(_app(), 7, 'item', 'v', ttl: 0);
      expect(calls.map((args) => args[2]), [
        'SET',
        'BGSAVE',
        'SCAN',
        'TYPE',
        'TTL',
        'HLEN',
      ]);
      calls.clear();
      await controller.deleteKey(_app(), 7, 'item');
      expect(calls.first, ['-n', '7', 'DEL', 'item']);
      expect(calls.map((args) => args[2]), [
        'DEL',
        'BGSAVE',
        'SCAN',
        'TYPE',
        'TTL',
        'HLEN',
      ]);
      expect(calls.every((args) => args[1] == '7'), isTrue);
    });
  });

  group('redisDbStats', () {
    test('uses the injectable process runner', () async {
      Future<ProcessResult> runner(String exe, List<String> args) async {
        expect(args, ['INFO', 'keyspace']);
        return _ok('db0:keys=3,expires=0,avg_ttl=0\ndb2:keys=7,expires=1\n');
      }

      final container = _container(runner);
      final stats = await container.read(redisDbStatsProvider(_app()).future);
      expect(stats, {0: 3, 2: 7});
    });
  });
}
