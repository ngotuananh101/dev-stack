import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/config/app_config.dart';
import '../../../core/database/app_database_provider.dart';
import '../../../core/security/app_http_overrides.dart';
import '../domain/app_settings.dart';
import 'sqlite_settings_store.dart';

part 'settings_provider.g.dart';

@Riverpod(keepAlive: true)
class Settings extends _$Settings {
  @override
  Future<AppSettings> build() async =>
      SqliteSettingsStore(ref.watch(appDatabaseProvider)).read();

  /// Persists the provided fields and publishes the new settings.
  ///
  /// The base-directory migration and the filesystem/config work live in the
  /// Settings application workflows; this method owns only the stored row and
  /// the process-wide projections that follow it.
  Future<void> updateField({
    String? baseDir,
    String? siteTemplate,
    bool? autoCreateSite,
    bool? minimizeToTray,
    bool? autoStartWithWindows,
    bool? isSslInstalled,
    bool? allowLanAccess,
    bool? allowInsecureSsl,
  }) async {
    if (baseDir != null && baseDir.isEmpty) return;
    final store = SqliteSettingsStore(ref.read(appDatabaseProvider));
    final updated = store.patch((currentSettings) {
      if (baseDir != null) currentSettings.baseDir = baseDir;
      if (siteTemplate != null) currentSettings.siteTemplate = siteTemplate;
      if (autoCreateSite != null) {
        currentSettings.autoCreateSite = autoCreateSite;
      }
      if (minimizeToTray != null) {
        currentSettings.minimizeToTray = minimizeToTray;
      }
      if (autoStartWithWindows != null) {
        currentSettings.autoStartWithWindows = autoStartWithWindows;
      }
      if (isSslInstalled != null) {
        currentSettings.isSslInstalled = isSslInstalled;
      }
      if (allowLanAccess != null) {
        currentSettings.allowLanAccess = allowLanAccess;
      }
      if (allowInsecureSsl != null) {
        currentSettings.allowInsecureSsl = allowInsecureSsl;
      }
      return currentSettings;
    });
    AppHttpOverrides.setAllowInsecureSsl(updated.allowInsecureSsl);
    if (baseDir != null) AppConfig.initialize(baseDir: baseDir);
    state = AsyncData(updated);
    if (baseDir != null) await updateBaseDirEnvVar(baseDir);
  }
}
