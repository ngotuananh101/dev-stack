import 'dart:io';

import 'package:dev_stack/features/settings/data/file_base_directory_migrator.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('FileBaseDirectoryMigrator.replacePathPrefix', () {
    test('replaces the old prefix when followed by a separator or end', () {
      expect(
        FileBaseDirectoryMigrator.replacePathPrefix(
          r'C:\Dev\apps\mysql',
          r'C:\Dev',
          r'C:\DevStack',
        ),
        r'C:\DevStack\apps\mysql',
      );
      expect(
        FileBaseDirectoryMigrator.replacePathPrefix(
          r'C:/Dev/apps/mysql',
          r'C:/Dev',
          r'C:/DevStack',
        ),
        r'C:/DevStack/apps/mysql',
      );
    });

    test('replaces when the path equals the prefix exactly', () {
      expect(
        FileBaseDirectoryMigrator.replacePathPrefix(
          r'C:\Dev',
          r'C:\Dev',
          r'C:\DevStack',
        ),
        r'C:\DevStack',
      );
    });

    test('does NOT double-replace when newDir starts with oldDir', () {
      // A path that already contains the NEW dir must not have its prefix
      // re-matched and turned into C:\DevStackStack.
      expect(
        FileBaseDirectoryMigrator.replacePathPrefix(
          r'C:\DevStack\apps',
          r'C:\Dev',
          r'C:\DevStack',
        ),
        r'C:\DevStack\apps',
      );
    });

    test('does NOT touch a sibling path that merely starts with oldDir', () {
      // C:\DevTools is NOT C:\Dev + separator, so it must be left alone.
      expect(
        FileBaseDirectoryMigrator.replacePathPrefix(
          r'C:\DevTools\bin',
          r'C:\Dev',
          r'C:\DevStack',
        ),
        r'C:\DevTools\bin',
      );
    });

    test('replaces multiple occurrences in one string', () {
      expect(
        FileBaseDirectoryMigrator.replacePathPrefix(
          r'root "C:\Dev\site"; alias "C:\Dev\site2";',
          r'C:\Dev',
          r'C:\DevStack',
        ),
        r'root "C:\DevStack\site"; alias "C:\DevStack\site2";',
      );
    });
  });

  group('base-directory migration skips binaries', () {
    test('recognises extensionless executables by name', () {
      expect(FileBaseDirectoryMigrator.looksLikeBinaryName('php'), isTrue);
      expect(FileBaseDirectoryMigrator.looksLikeBinaryName('mysqld'), isTrue);
      expect(FileBaseDirectoryMigrator.looksLikeBinaryName('PHP-FPM'), isTrue);
      expect(
        FileBaseDirectoryMigrator.looksLikeBinaryName('php-cgi-ponta-shim'),
        isFalse,
      );
      expect(
        FileBaseDirectoryMigrator.looksLikeBinaryName('mysql-start'),
        isFalse,
      );
    });

    test('sniffs a NUL byte in the first KB of a file', () async {
      final dir = await Directory.systemTemp.createTemp('settings_bin_test_');
      addTearDown(() => dir.delete(recursive: true));

      final text = File('${dir.path}/shim')
        ..writeAsStringSync('#!/bin/sh\nexec /old/dir/bin/php "\$@"\n');
      final binary = File('${dir.path}/elf')
        ..writeAsBytesSync([0x7f, 0x45, 0x4c, 0x46, 0x00, 0x01]);

      expect(
        await FileBaseDirectoryMigrator.looksLikeBinaryFile(text),
        isFalse,
        reason: 'plain shell shims must still be rewritten',
      );
      expect(
        await FileBaseDirectoryMigrator.looksLikeBinaryFile(binary),
        isTrue,
      );
    });
  });
}
