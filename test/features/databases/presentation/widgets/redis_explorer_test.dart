import 'dart:async';
import 'dart:io';

import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:dev_stack/app/providers/databases_bindings.dart';
import 'package:dev_stack/features/databases/data/redis_cli.dart';
import 'package:dev_stack/features/databases/presentation/providers/redis_controller.dart';
import 'package:dev_stack/features/databases/presentation/widgets/redis_explorer.dart';
import 'package:dev_stack/shared/widgets/compact_pagination.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

AppModel _redisApp() => AppModel(
  appId: 'redis',
  name: 'Redis',
  categories: const ['database'],
  isInstalled: true,
  status: 'installed',
  cliFilePath: '/fake/redis-cli',
);

ProcessResult _ok(String stdout, [String stderr = '']) =>
    ProcessResult(0, 0, stdout, stderr);

class _Harness extends StatefulWidget {
  final AppModel app;

  const _Harness({required this.app});

  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  String searchQuery = '';
  int selectedDb = 0;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: Column(
          children: [
            TextField(
              key: const Key('search'),
              onChanged: (value) => setState(() => searchQuery = value),
            ),
            TextButton(
              key: const Key('db1'),
              onPressed: () => setState(() => selectedDb = 1),
              child: const Text('DB1'),
            ),
            Expanded(
              child: RedisExplorer(
                app: widget.app,
                searchQuery: searchQuery,
                selectedDb: selectedDb,
                onDbChanged: (db) => setState(() => selectedDb = db),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

void main() {
  for (final delete in [false, true]) {
    testWidgets(
      'Redis ${delete ? 'clamps after delete' : 'keeps page after edit'} through a delayed refresh',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(580, 550));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final refresh = Completer<ProcessResult>();
        ProcessResult keys(int count) =>
            _ok('0\n${List.generate(count, (i) => 'key-$i').join('\n')}\n');
        var initial = true;
        Future<ProcessResult> runner(String exe, List<String> args) async {
          if (args.contains('INFO')) return _ok('db0:keys=11,expires=0\n');
          if (args.contains('SCAN')) {
            if (!initial) return refresh.future;
            initial = false;
            return keys(11);
          }
          if (args.contains('TYPE')) return _ok('string\n');
          if (args.contains('TTL')) return _ok('-1\n');
          return _ok('value\n');
        }

        final app = _redisApp();
        final container = ProviderContainer.test(
          overrides: databasesOverrides(redis: RedisCli(run: runner)),
        );
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: _Harness(app: app),
          ),
        );
        await tester.pumpAndSettle();
        final pager = find.byType(CompactPagination);
        expect(tester.widget<CompactPagination>(pager).endItem, 5);
        await tester.tap(find.text(delete ? '3' : '2'));
        await tester.pumpAndSettle();
        final redis = container.read(redisProvider.notifier);
        final write = delete
            ? redis.deleteKey(app, 0, 'key-10')
            : redis.setKey(app, 0, 'key-5', 'new');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(find.byTooltip('Delete'), findsNothing);
        refresh.complete(keys(delete ? 10 : 11));
        await tester.pumpAndSettle();
        await write;
        expect(tester.widget<CompactPagination>(pager).currentPage, 2);
        expect(find.byTooltip('Edit').first.hitTestable(), findsOneWidget);
      },
    );
  }

  testWidgets('Redis paginates keys locally and resets when switching DB', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(580, 520));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var scans = 0;
    Future<ProcessResult> runner(String exe, List<String> args) async {
      if (args.contains('INFO')) return _ok('db0:keys=15,expires=0\n');
      if (args.contains('SCAN')) {
        scans++;
        return _ok('0\n${List.generate(15, (i) => 'key-$i').join('\n')}\n');
      }
      if (args.contains('TYPE')) return _ok('string\n');
      if (args.contains('TTL')) return _ok('-1\n');
      return _ok('value\n');
    }

    await tester.pumpWidget(
      ProviderScope(
        overrides: databasesOverrides(redis: RedisCli(run: runner)),
        child: _Harness(app: _redisApp()),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.textContaining('Showing 1-'), findsOneWidget);
    expect(find.byTooltip('Edit').first.hitTestable(), findsOneWidget);
    expect(find.byTooltip('Delete').first.hitTestable(), findsOneWidget);
    await tester.tap(find.byIcon(Icons.chevron_right));
    await tester.pumpAndSettle();
    expect(find.textContaining('Showing 1-'), findsNothing);
    expect(scans, 1);
    await tester.tap(find.byKey(const Key('db1')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Showing 1-'), findsOneWidget);
    expect(scans, 2);
  });

  testWidgets(
    'debounces search, fetches immediately on init/db switch, and ignores stale results',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final firstDb0Completer = Completer<ProcessResult>();
      final scanLog = <String>[];
      Future<ProcessResult> runner(String exe, List<String> args) async {
        if (args.contains('INFO')) {
          return _ok('db0:keys=1,expires=0\ndb1:keys=1,expires=0\n');
        }
        if (args.contains('SCAN')) {
          final db = args[1];
          final pattern = args[5];
          scanLog.add('$db|$pattern');
          if (db == '0' && pattern == '*') {
            if (scanLog.where((e) => e == '0|*').length == 1) {
              return firstDb0Completer.future;
            }
            return _ok('0\nslow\n');
          }
          if (db == '0' && pattern == '*ab*') {
            return _ok('0\nab-key\n');
          }
          if (db == '1' && pattern == '*abc*') {
            return _ok('0\ndb1-key\n');
          }
          return _ok('0\n');
        }
        if (args.contains('TYPE')) return _ok('string\n');
        if (args.contains('TTL')) return _ok('-1\n');
        if (args.contains('GET')) return _ok('value\n');
        return _ok('');
      }

      await tester.pumpWidget(
        ProviderScope(
          overrides: databasesOverrides(redis: RedisCli(run: runner)),
          child: _Harness(app: _redisApp()),
        ),
      );
      await tester.pump();
      // Initial load is not debounced.
      expect(scanLog.where((e) => e == '0|*'), hasLength(1));

      await tester.enterText(find.byKey(const Key('search')), 'a');
      await tester.pump();
      firstDb0Completer.complete(_ok('9\nslow\n'));
      await tester.pump(const Duration(milliseconds: 100));
      // The old scan must stop even before the debounced replacement starts.
      expect(scanLog, ['0|*']);
      expect(find.text('slow'), findsNothing);

      await tester.enterText(find.byKey(const Key('search')), 'ab');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 299));
      expect(scanLog, ['0|*']);

      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();
      expect(scanLog, ['0|*', '0|*ab*']);
      expect(find.text('ab-key'), findsOneWidget);

      await tester.enterText(find.byKey(const Key('search')), 'abc');
      await tester.pump();
      await tester.tap(find.byKey(const Key('db1')));
      await tester.pump();
      // DB switch uses the current filter without waiting for its timer.
      expect(scanLog, ['0|*', '0|*ab*', '1|*abc*']);
      await tester.pump(const Duration(milliseconds: 300));
      expect(scanLog, ['0|*', '0|*ab*', '1|*abc*']);
      expect(find.text('db1-key'), findsOneWidget);
      expect(find.text('ab-key'), findsNothing);

      await tester.enterText(find.byKey(const Key('search')), 'abcd');
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 300));
      expect(scanLog, ['0|*', '0|*ab*', '1|*abc*']);
    },
  );
}
