import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../config/app_brand.dart';
import '../security/local_secret_vault.dart';
import 'app_database.dart';
import 'sqlite_schema.dart';

const _legacyProfileName = 'dev_stack';
const _vaultKeyName = '.devstack_vault.key';
const _profileFiles = [_vaultKeyName, 'apps.json', 'node_schedule.json'];

/// Publishes a Windows profile only after all of its files have been staged.
/// The Windows runner holds the app's single-instance mutex throughout.
Future<bool> migrateWindowsProfile(Directory target) async {
  // Don't migrate into a fallback support path if version metadata is missing.
  if (p.basename(target.path) != appDisplayName) return false;
  if (!await _canPublishTo(target)) return false;

  final legacy = p.join(target.parent.path, _legacyProfileName);
  final legacyType = await _type(legacy);
  if (legacyType == FileSystemEntityType.notFound) return false;
  if (legacyType != FileSystemEntityType.directory) {
    throw FileSystemException('Expected a legacy profile directory', legacy);
  }
  final source = p.join(legacy, AppDatabase.filename);
  if (!await _isProfileFile(source)) return false;

  final stage = await target.parent.createTemp('DevStack-migration-');
  try {
    final snapshot = p.join(stage.path, AppDatabase.filename);
    for (final name in _profileFiles) {
      final original = p.join(legacy, name);
      if (await _isProfileFile(original)) {
        await File(original).copy(p.join(stage.path, name));
      }
    }
    final stagedKey = File(p.join(stage.path, _vaultKeyName));
    final hasKey =
        await stagedKey.exists() &&
        (await stagedKey.readAsString()).trim().isNotEmpty;
    await Isolate.run(() => _snapshotDatabase(source, snapshot, hasKey));

    if (!await _canPublishTo(target)) return false;
    if (await _type(target.path) == FileSystemEntityType.directory) {
      // path_provider creates the empty destination. Windows can't rename a
      // directory over it. Non-recursive delete refuses newly added contents.
      await target.delete();
    }
    await stage.rename(target.path);
    return true;
  } finally {
    if (await stage.exists()) await stage.delete(recursive: true);
  }
}

Future<FileSystemEntityType> _type(String path) =>
    FileSystemEntity.type(path, followLinks: false);

Future<bool> _canPublishTo(Directory target) async {
  final type = await _type(target.path);
  if (type == FileSystemEntityType.notFound) return true;
  if (type == FileSystemEntityType.directory) {
    return await target.list(followLinks: false).isEmpty;
  }
  throw FileSystemException('Expected a profile directory', target.path);
}

Future<bool> _isProfileFile(String path) async {
  final type = await _type(path);
  if (type == FileSystemEntityType.notFound) return false;
  if (type == FileSystemEntityType.file) return true;
  throw FileSystemException('Expected a regular profile file', path);
}

void _snapshotDatabase(String source, String snapshot, bool hasKey) {
  final original = sqlite3.open(source, mode: OpenMode.readOnly);
  try {
    original.execute('PRAGMA busy_timeout = 500');
    // Captures committed WAL changes without changing the source database.
    original.execute('VACUUM INTO ?', [snapshot]);
  } finally {
    original.close();
  }

  final staged = sqlite3.open(snapshot, mode: OpenMode.readOnly);
  try {
    if (staged.select('PRAGMA quick_check').single.values.single != 'ok' ||
        staged.select('PRAGMA user_version').single.values.single !=
            sqliteSchemaVersion ||
        staged
            .select('SELECT base_dir FROM app_settings WHERE id = 0')
            .isEmpty) {
      throw const FormatException('Invalid legacy DevStack database');
    }
    if (!hasKey &&
        staged
            .select(
              '''
          SELECT 1 FROM database_records WHERE password GLOB ? LIMIT 1
        ''',
              ['${LocalSecretVault.prefix}*'],
            )
            .isNotEmpty) {
      throw const FormatException('Legacy DevStack vault key is missing');
    }
  } finally {
    staged.close();
  }
}
