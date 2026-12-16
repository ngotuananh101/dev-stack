import 'app_settings.dart';

/// The persistence capability the Settings UI drives.
///
/// Plain Dart: the presentation controller depends on this contract, while the
/// composition binds it to the single published Settings source so the stored
/// row and every consumer stay in step. Field names mirror the stored settings,
/// and a null field means "leave unchanged".
abstract interface class SettingsGateway {
  /// The currently published settings, or null while the first read is pending.
  AppSettings? get current;

  Future<void> update({
    String? baseDir,
    String? siteTemplate,
    bool? autoCreateSite,
    bool? minimizeToTray,
    bool? autoStartWithWindows,
    bool? isSslInstalled,
    bool? allowLanAccess,
    bool? allowInsecureSsl,
  });
}
