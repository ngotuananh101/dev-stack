import '../../apps/domain/app_model.dart';

/// Actions used by the database toolbar and companion app shortcuts.
abstract interface class DatabaseRuntime {
  Future<void> openPhpMyAdmin();
  Future<void> openApp(AppModel app);
  Future<void> startService(AppModel app);
  Future<void> stopService(AppModel app);
  Future<void> restartService(AppModel app);
  void clearError();
}
