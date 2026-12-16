import '../../apps/domain/app_model.dart';
import 'database_record.dart';

/// Capture one installation before the first asynchronous engine operation.
final class DatabaseTarget {
  DatabaseTarget(AppModel app)
    : appId = app.appId,
      cliFilePath = app.cliFilePath,
      installedVersion = app.installedVersion;

  final String appId;
  final String? cliFilePath;
  final String? installedVersion;
}

abstract interface class DatabaseEngine {
  Future<List<String>> discover(DatabaseTarget app);
  Future<void> create(
    DatabaseTarget app,
    String name,
    String user,
    String password,
  );

  /// Returns true only if the server committed a rename.
  Future<bool> rename(DatabaseTarget app, String oldUser, String newUser);
  Future<void> changePassword(
    DatabaseTarget app,
    String newUser,
    String newPassword,
  );
  Future<void> drop(DatabaseTarget app, DatabaseRecord record);
}
