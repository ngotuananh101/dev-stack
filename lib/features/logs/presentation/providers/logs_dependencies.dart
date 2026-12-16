import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/log_sources.dart';

final logFilesPortProvider = Provider.autoDispose<LogFiles>(
  (ref) =>
      throw StateError('logFilesPortProvider must be bound by logsOverrides.'),
);

final serviceLogSourcesProvider = Provider.autoDispose<List<ServiceLogSource>>(
  (ref) => throw StateError(
    'serviceLogSourcesProvider must be bound by logsOverrides.',
  ),
);

final clearServiceLogProvider = Provider.autoDispose<void Function(String id)>(
  (ref) => throw StateError(
    'clearServiceLogProvider must be bound by logsOverrides.',
  ),
);
