import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/system_info.dart';

final systemInfoReaderProvider =
    Provider.autoDispose<Future<SystemInfo> Function()>(
      (ref) => throw StateError(
        'systemInfoReaderProvider must be bound by systemOverrides.',
      ),
    );
