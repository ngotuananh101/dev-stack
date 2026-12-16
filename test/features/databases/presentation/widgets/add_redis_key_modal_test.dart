import 'dart:async';
import 'dart:io';

import 'package:dev_stack/app/providers/databases_bindings.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:dev_stack/features/databases/data/redis_cli.dart';
import 'package:dev_stack/features/databases/presentation/widgets/add_redis_key_modal.dart';
import 'package:dev_stack/shared/widgets/app_text_field.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  Future<void> open(
    WidgetTester tester,
    String type,
    RedisProcessRunner run,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: databasesOverrides(redis: RedisCli(run: run)),
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: AddRedisKeyModal(
                engine: AppModel(
                  appId: 'redis',
                  name: 'Redis',
                  categories: ['database'],
                  cliFilePath: '/nonexistent/fixture/redis-cli',
                ),
                dbIndex: 12,
                initialKey: 'item',
                initialType: type,
                initialValue: 'initial',
                onClose: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  ProcessResult ok(String text) => ProcessResult(0, 0, text, '');
  String value(WidgetTester tester) => tester
      .widget<AppTextField>(find.byType(AppTextField).at(1))
      .controller!
      .text;

  testWidgets('late GET never replaces an edit in progress', (tester) async {
    final response = Completer<ProcessResult>();
    final calls = <List<String>>[];
    await open(tester, 'string', (_, args) async {
      calls.add(args);
      return response.future;
    });
    expect(calls, [
      ['-n', '12', 'GET', 'item'],
    ]);
    await tester.enterText(find.byType(EditableText).at(1), 'draft');
    response.complete(ok('stale'));
    await tester.pump();
    expect(value(tester), 'draft');
  });
  testWidgets('large collections do not fetch a full preview', (tester) async {
    final calls = <List<String>>[];
    await open(tester, 'hash', (_, args) async {
      calls.add(args);
      return ok('501');
    });
    expect(calls, [
      ['-n', '12', 'HLEN', 'item'],
    ]);
    expect(value(tester), contains('exceeds the preview limit of 500 items'));
  });
  for (final (type, count, command, data, expected) in [
    (
      'list',
      'LLEN',
      ['LRANGE', 'item', '0', '-1'],
      'A\nB\n',
      '[\n  "A",\n  "B"\n]',
    ),
    ('set', 'SCARD', ['SMEMBERS', 'item'], 'A\nB\n', '[\n  "A",\n  "B"\n]'),
    ('hash', 'HLEN', ['HGETALL', 'item'], 'A\nB\n', '{\n  "A": "B"\n}'),
    (
      'zset',
      'ZCARD',
      ['ZRANGE', 'item', '0', '-1', 'WITHSCORES'],
      'A\n42\n',
      '[\n  {\n    "value": "A",\n    "score": "42"\n  }\n]',
    ),
  ]) {
    testWidgets(
      '$type preview stays read-only and loads at the 500-item limit',
      (tester) async {
        final calls = <List<String>>[];
        await open(tester, type, (_, args) async {
          calls.add(args);
          return ok(args[2] == count ? '500' : data);
        });
        expect(calls, [
          ['-n', '12', count, 'item'],
          ['-n', '12', ...command],
        ]);
        expect(value(tester), expected);
        expect(find.text('Update Key'), findsNothing);
      },
    );
  }
}
