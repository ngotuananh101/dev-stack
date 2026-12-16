import '../../../core/services/background_process.dart';
import '../../../core/services/log_service.dart';
import '../application/base_directory_ports.dart';
import 'file_base_directory_migrator.dart';

/// Rewrites the process environment after a base-directory migration.
///
/// Windows keeps the user PATH and the PYENV variables in the environment, so
/// they have to follow the data. The commands, the environment maps and the
/// log messages are the ones the Settings notifier used; a failure here is
/// non-fatal, matching the previous behavior.
final class ProcessBaseDirectoryEnvironment
    implements BaseDirectoryEnvironment {
  const ProcessBaseDirectoryEnvironment();

  @override
  Future<void> rewrite(String oldDir, String newDir) async {
    try {
      // Read current User PATH
      final result = await BackgroundProcess.run('powershell', [
        '-NoProfile',
        '-Command',
        '[Environment]::GetEnvironmentVariable("Path", "User")',
      ]);

      if (result.exitCode == 0) {
        final currentPath = (result.stdout as String).trim();
        // Path-segment-aware: C:\Dev\bin -> C:\DevStack\bin but
        // C:\DevTools\bin is left untouched.
        final newPath = FileBaseDirectoryMigrator.replacePathPrefix(
          currentPath,
          oldDir,
          newDir,
        );
        if (newPath != currentPath) {
          await BackgroundProcess.run(
            'powershell',
            [
              '-NoProfile',
              '-Command',
              '[Environment]::SetEnvironmentVariable("Path", \$env:DEVSTACK_SETVALUE, "User")',
            ],
            environment: {'DEVSTACK_SETVALUE': newPath},
          );
          AppLogger.info('Updated User PATH: replaced $oldDir → $newDir');
        }
      }

      // Update PYENV-related env vars
      for (final envVar in ['PYENV', 'PYENV_HOME', 'PYENV_ROOT']) {
        final envResult = await BackgroundProcess.run(
          'powershell',
          [
            '-NoProfile',
            '-Command',
            '[Environment]::GetEnvironmentVariable(\$env:DEVSTACK_ENVVAR, "User")',
          ],
          environment: {'DEVSTACK_ENVVAR': envVar},
        );

        if (envResult.exitCode == 0) {
          final envValue = (envResult.stdout as String).trim();
          if (envValue.isNotEmpty) {
            final newEnvValue = FileBaseDirectoryMigrator.replacePathPrefix(
              envValue,
              oldDir,
              newDir,
            );
            if (newEnvValue != envValue) {
              await BackgroundProcess.run(
                'powershell',
                [
                  '-NoProfile',
                  '-Command',
                  '[Environment]::SetEnvironmentVariable(\$env:DEVSTACK_ENVVAR, \$env:DEVSTACK_SETVALUE, "User")',
                ],
                environment: {
                  'DEVSTACK_ENVVAR': envVar,
                  'DEVSTACK_SETVALUE': newEnvValue,
                },
              );
              AppLogger.info(
                'Updated env var $envVar: $envValue → $newEnvValue',
              );
            }
          }
        }
      }
    } catch (e) {
      AppLogger.warning('Warning: Failed to update Windows PATH: $e');
      // Non-fatal — user can fix PATH manually
    }
  }
}
