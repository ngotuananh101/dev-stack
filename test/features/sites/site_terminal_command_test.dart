import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:dev_stack/features/sites/presentation/widgets/site_table.dart';

void main() {
  group('Site Terminal Launch Spec', () {
    test(
      'builds Windows powershell command with formatted header and PATH',
      () {
        final spec = SiteTable.buildTerminalLaunchSpec(
          isLinux: false,
          sitePath: r'C:\Ponta\www\test_site',
          phpDir: r'C:\Ponta\apps\php83',
          domain: 'test.local',
        );
        expect(spec.executable, equals('start'));
        expect(spec.arguments, contains('powershell'));
        expect(
          spec.arguments.last,
          contains(r'$env:PATH = "C:\Ponta\apps\php83;" + $env:PATH'),
        );
        expect(spec.runInShell, isTrue);
      },
    );

    test(
      'opens the site in Ptyxis when the default launcher is missing',
      () async {
        const root = '/tmp/Dev Stack/site';
        final opened = <String>[];
        await SiteTable.launchLinuxTerminal(
          sitePath: root,
          phpDir: '/opt/Dev Stack/php',
          domain: 'test.local',
          start: (executable, arguments, workingDirectory) async {
            if (executable != 'ptyxis') {
              throw ProcessException(executable, arguments, 'Not found', 2);
            }
            opened.add(workingDirectory);
            expect(arguments, [
              '--new-window',
              '--working-directory=$root',
              '--',
              'bash',
              '-c',
              contains(r'export PATH="$3:$PATH"'),
              'dev-stack-site-terminal',
              'DevStack Terminal for test.local',
              root,
              '/opt/Dev Stack/php',
            ]);
          },
        );
        expect(opened, [root]);
      },
    );

    test('reports when no supported Linux terminal can start', () async {
      await expectLater(
        SiteTable.launchLinuxTerminal(
          sitePath: '/tmp/site',
          start: (executable, arguments, workingDirectory) async {
            throw ProcessException(executable, arguments, 'Not found', 2);
          },
        ),
        throwsA(isA<ProcessException>()),
      );
    });

    test('builds Linux bash launcher command with PATH and banner', () {
      final spec = SiteTable.buildTerminalLaunchSpec(
        isLinux: true,
        sitePath: '/home/user/.ponta/www/test_site',
        phpDir: '/home/user/.ponta/apps/php83',
        domain: 'test.local',
      );
      expect(spec.executable, equals('x-terminal-emulator'));
      expect(spec.arguments, contains('-e'));
      expect(spec.arguments.sublist(4), [
        'dev-stack-site-terminal',
        'DevStack Terminal for test.local',
        '/home/user/.ponta/www/test_site',
        '/home/user/.ponta/apps/php83',
      ]);
      expect(spec.runInShell, isFalse);
    });
  });
}
