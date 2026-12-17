import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/system_info.dart';
import 'system_info_dependencies.dart';

final _systemInfoReadProvider =
    FutureProvider.autoDispose<AsyncValue<SystemInfo>>((ref) async {
      final read = ref.read(systemInfoReaderProvider);
      // Explicit reloads report an error immediately; first loads keep
      // Riverpod's normal retry policy. Invalidation drops obsolete results.
      if (ref.isReload) return AsyncValue.guard(read);
      return AsyncData(await read());
    });

final systemInfoProvider = Provider.autoDispose<AsyncValue<SystemInfo>>(
  (ref) => ref
      .watch(_systemInfoReadProvider)
      .when(
        skipLoadingOnRefresh: false,
        data: (result) => result,
        loading: AsyncLoading.new,
        error: AsyncError.new,
      ),
);

final refreshSystemInfoProvider = Provider.autoDispose<void Function()>(
  (ref) =>
      () => ref.invalidate(_systemInfoReadProvider, asReload: true),
);
