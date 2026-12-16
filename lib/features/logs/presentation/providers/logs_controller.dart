import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/log_sources.dart';
import 'logs_dependencies.dart';

enum LogSourceKind { service, file }

typedef LogSelection = ({LogSourceKind kind, String id});

final _logFilesProvider = FutureProvider.autoDispose<List<LogFileSource>>(
  (ref) => ref.watch(logFilesPortProvider).list(),
);

final _logTailProvider = FutureProvider.autoDispose.family<LogFileTail, String>(
  (ref, path) => ref.watch(logFilesPortProvider).readTail(path),
);

final logsControllerProvider =
    NotifierProvider.autoDispose<LogsController, LogSelection?>(
      LogsController.new,
    );

class LogsController extends Notifier<LogSelection?> {
  @override
  LogSelection? build() {
    ref.listen(serviceLogSourcesProvider, (_, _) => _resolveSelection());
    ref.listen(_logFilesProvider, (_, _) => _resolveSelection());
    return _fallbackSelection();
  }

  List<LogFileSource> get _files =>
      ref.read(_logFilesProvider).value ?? const [];
  List<ServiceLogSource> get _services => ref.read(serviceLogSourcesProvider);

  bool _available(LogSelection candidate) => switch (candidate.kind) {
    LogSourceKind.service => _services.any(
      (source) => source.id == candidate.id,
    ),
    LogSourceKind.file => _files.any((source) => source.path == candidate.id),
  };

  LogSelection? _fallbackSelection() {
    final services = _services;
    if (services.isNotEmpty) {
      return (kind: LogSourceKind.service, id: services.first.id);
    }
    final files = _files;
    if (files.isNotEmpty) {
      return (kind: LogSourceKind.file, id: files.first.path);
    }
    return null;
  }

  void _resolveSelection() {
    final selection = state;
    if (selection == null || !_available(selection)) {
      state = _fallbackSelection();
    }
  }

  void select(LogSelection source) {
    if (_available(source)) state = source;
  }

  void refresh() {
    final selection = state;
    ref.invalidate(_logFilesProvider);
    if (selection?.kind == LogSourceKind.file) {
      ref.invalidate(_logTailProvider(selection!.id));
    }
  }

  void clearService(String id) => ref.read(clearServiceLogProvider)(id);

  Future<bool> deleteFile(String path) async {
    final deleted = await ref.read(logFilesPortProvider).delete(path);
    if (deleted && ref.mounted) {
      ref.invalidate(_logFilesProvider);
      // The retained listing can still include the deleted file until reload.
      state = null;
    }
    return deleted;
  }
}

final class LogsViewState {
  const LogsViewState({
    required this.selection,
    required this.services,
    required this.files,
    required this.title,
    required this.lines,
    required this.truncated,
  });

  final LogSelection? selection;
  final List<ServiceLogSource> services;
  final List<LogFileSource> files;
  final String title;
  final List<String> lines;
  final bool truncated;
}

final logsViewProvider = Provider.autoDispose<LogsViewState>((ref) {
  final selection = ref.watch(logsControllerProvider);
  final services = ref.watch(serviceLogSourcesProvider);
  final files = ref.watch(_logFilesProvider).value ?? const <LogFileSource>[];
  var title = 'Console';
  var lines = const <String>[];
  var truncated = false;
  if (selection != null) {
    switch (selection.kind) {
      case LogSourceKind.service:
        final source = services
            .where((entry) => entry.id == selection.id)
            .firstOrNull;
        if (source != null) {
          title = '${source.name.toLowerCase()}.log';
          lines = source.lines;
        }
      case LogSourceKind.file:
        final source = files
            .where((entry) => entry.path == selection.id)
            .firstOrNull;
        final tail = ref.watch(_logTailProvider(selection.id)).value;
        title = source?.name ?? 'unknown.log';
        lines = tail?.lines ?? const ['Loading...'];
        truncated = tail?.truncated ?? false;
    }
  }
  return LogsViewState(
    selection: selection,
    services: services,
    files: files,
    title: title,
    lines: lines,
    truncated: truncated,
  );
});
