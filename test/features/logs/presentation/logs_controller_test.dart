import 'dart:async';

import 'package:dev_stack/features/logs/domain/log_sources.dart';
import 'package:dev_stack/features/logs/presentation/providers/logs_controller.dart';
import 'package:dev_stack/features/logs/presentation/providers/logs_dependencies.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/logs_fakes.dart';

const _a = LogFileSource(path: '/a.log', name: 'a.log');
const _b = LogFileSource(path: '/b.log', name: 'b.log');
const _fileA = (kind: LogSourceKind.file, id: '/a.log');
const _fileB = (kind: LogSourceKind.file, id: '/b.log');
const _service = (kind: LogSourceKind.service, id: 'db');

final _services = NotifierProvider<_Services, List<ServiceLogSource>>(
  _Services.new,
);

class _Services extends Notifier<List<ServiceLogSource>> {
  @override
  List<ServiceLogSource> build() => [];

  void publish(List<ServiceLogSource> sources) => state = sources;
}

ProviderContainer _scope(FakeLogFiles files, {void Function()? onDispose}) =>
    ProviderContainer.test(
      overrides: [
        logFilesPortProvider.overrideWith((ref) {
          if (onDispose != null) ref.onDispose(onDispose);
          return files;
        }),
        serviceLogSourcesProvider.overrideWith((ref) => ref.watch(_services)),
        clearServiceLogProvider.overrideWith((ref) => (_) {}),
      ],
    );

ServiceLogSource _db() =>
    ServiceLogSource(id: 'db', name: 'DB', isRunning: true, lines: ['live']);

LogFileTail _tail(String line) => LogFileTail(lines: [line], truncated: false);

Future<void> _flush(ProviderContainer scope) async {
  // Let completed file futures enqueue refreshes before pump captures them.
  await scope.pump();
  await Future<void>.delayed(Duration.zero);
  await scope.pump();
}

void main() {
  test(
    'prefers service, falls back to file, then clears absent selection',
    () async {
      final files = FakeLogFiles()..sources = [_a, _b];
      final scope = _scope(files);
      scope.read(_services.notifier).publish([_db()]);
      final view = scope.listen(logsViewProvider, (_, _) {});
      await _flush(scope);
      expect(view.read().selection, _service);
      expect(view.read().lines, ['live']);
      expect(files.reads, isEmpty);

      scope.read(_services.notifier).publish([]);
      await _flush(scope);
      expect(view.read().selection, _fileA);
      scope.read(_services.notifier).publish([_db()]);
      await _flush(scope);
      expect(view.read().selection, _fileA);

      files.sources = [];
      scope.read(logsControllerProvider.notifier).refresh();
      await _flush(scope);
      expect(view.read().selection, _service);
      scope.read(_services.notifier).publish([]);
      await _flush(scope);
      expect(view.read().selection, isNull);
    },
  );

  test(
    'only the selected tail is read and old source completion is ignored',
    () async {
      final oldRead = Completer<LogFileTail>();
      final files = FakeLogFiles()
        ..sources = [_a, _b]
        ..onRead = (path) =>
            path == _a.path ? oldRead.future : Future.value(_tail('B'));
      final scope = _scope(files);
      final view = scope.listen(logsViewProvider, (_, _) {});
      await _flush(scope);
      expect(files.reads, [_a.path]);

      scope.read(logsControllerProvider.notifier).select(_fileB);
      await _flush(scope);
      expect(view.read().lines, ['B']);
      oldRead.complete(_tail('A'));
      await _flush(scope);
      expect(view.read().selection, _fileB);
      expect(view.read().lines, ['B']);
    },
  );

  test('refresh supersedes an older read of the same path', () async {
    final before = Completer<LogFileTail>();
    final after = Completer<LogFileTail>();
    final files = FakeLogFiles()..sources = [_a, _b];
    files.onRead = (_) =>
        files.reads.length == 1 ? before.future : after.future;
    final scope = _scope(files);
    final view = scope.listen(logsViewProvider, (_, _) {});
    await _flush(scope);
    scope.read(logsControllerProvider.notifier).refresh();
    await _flush(scope);
    expect(files.lists, 2);
    expect(files.reads, [_a.path, _a.path]);
    after.complete(_tail('new'));
    await _flush(scope);
    before.complete(_tail('old'));
    await _flush(scope);
    expect(view.read().lines, ['new']);
  });

  test(
    'closing the last view disposes file dependencies and ignores late data',
    () async {
      final read = Completer<LogFileTail>();
      final files = FakeLogFiles()
        ..sources = [_a]
        ..onRead = (_) => read.future;
      var disposed = false;
      final scope = _scope(files, onDispose: () => disposed = true);
      final view = scope.listen(logsViewProvider, (_, _) {});
      await _flush(scope);
      expect(files.reads, [_a.path]);
      view.close();
      await _flush(scope);
      expect(disposed, isTrue);
      expect(scope.read(logsViewProvider.exists), isFalse);
      expect(scope.read(logsControllerProvider.exists), isFalse);
      read.complete(_tail('late'));
      await _flush(scope);
      expect(scope.read(logsViewProvider.exists), isFalse);
    },
  );
}
