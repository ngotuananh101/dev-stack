import 'dart:async';

import 'package:flutter_riverpod/misc.dart';

import '../../core/database/app_database_provider.dart';
import '../../core/services/log_service.dart';
import '../../features/settings/data/sqlite_settings_store.dart';
import '../../features/tunnels/application/tunnel_binaries.dart';
import '../../features/tunnels/application/tunnel_process.dart';
import '../../features/tunnels/application/tunnel_runtime.dart';
import '../../features/tunnels/data/drivers/cloudflare_driver.dart';
import '../../features/tunnels/data/drivers/ngrok_driver.dart';
import '../../features/tunnels/data/sqlite_tunnels_store.dart';
import '../../features/tunnels/data/tunnel_binaries_adapter.dart';
import '../../features/tunnels/data/tunnel_downloader_service.dart';
import '../../features/tunnels/data/tunnel_process_adapter.dart';
import '../../features/tunnels/presentation/providers/tunnels_dependencies.dart';

List<Override> tunnelsOverrides({
  TunnelSpawner? spawn,
  TunnelBinaries? binaries,
  String? Function(String provider)? defaultTokenFor,
  DateTime Function()? now,
}) => [
  tunnelRuntimeProvider.overrideWith((ref) {
    final db = ref.watch(appDatabaseProvider);
    final logger = ref.read(logServiceProvider);
    final settings = SqliteSettingsStore(db);
    final runtime = TunnelRuntime(
      store: SqliteTunnelsStore(db),
      spawn: spawn ?? TunnelProcessAdapter().start,
      binaries: binaries ?? TunnelBinariesAdapter(TunnelDownloaderService()),
      drivers: {'cloudflare': CloudflareDriver(), 'ngrok': NgrokDriver()},
      defaultTokenFor:
          defaultTokenFor ??
          (provider) {
            final current = settings.read();
            return switch (provider) {
              'cloudflare' => current.cloudflareDefaultToken,
              'ngrok' => current.ngrokDefaultToken,
              _ => null,
            };
          },
      now: now ?? DateTime.now,
      logError: (message) => unawaited(logger.error(message)),
    );
    ref.onDispose(() => unawaited(runtime.dispose()));
    return runtime;
  }),
];
