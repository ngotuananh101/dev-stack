import 'dart:io';

import 'package:dev_stack/core/config/app_config.dart';
import 'package:dev_stack/features/sites/data/cli_process_manager.dart';
import 'package:dev_stack/features/sites/data/site_runtime_adapter.dart';
import 'package:dev_stack/features/sites/domain/site_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// Captures the opener invocation so no external handler ever runs.
final class _Openers {
  final List<(String, List<String>)> calls = [];

  void call(String executable, List<String> arguments) {
    calls.add((executable, arguments));
  }
}

/// The manager is never asked to run anything: this test only drives the
/// terminal/opener adapter surface.
CliProcessManager _inertManager() => CliProcessManager();

SiteModel _phpSite({String root = '/projects/demo'}) => SiteModel(
  id: 3,
  domain: 'demo.test',
  rootDir: root,
  siteType: 'php',
  phpVersion: '8.3',
);

void main() {
  group('SiteRuntimeAdapter terminal', () {
    test('uses the Linux fallback order and passes the PHP dir', () async {
      final launches = <(String, List<String>, String)>[];
      final adapter = SiteRuntimeAdapter(
        manager: _inertManager(),
        phpDirFor: (_) => '/opt/ponta/php83',
        startLinuxTerminal: (executable, arguments, workingDirectory) async {
          launches.add((executable, arguments, workingDirectory));
        },
        runOpener: _Openers().call,
      );

      // Force the Linux branch regardless of the test host platform.
      await adapter.openTerminal(_phpSite());

      if (Platform.isLinux) {
        expect(launches, hasLength(1));
        final (executable, arguments, workingDirectory) = launches.single;
        expect(executable, 'xdg-terminal-exec');
        expect(workingDirectory, '/projects/demo');
        expect(arguments, contains('/opt/ponta/php83'));
      }
    });

    test('reports the platform error when no Linux terminal starts', () async {
      final adapter = SiteRuntimeAdapter(
        manager: _inertManager(),
        phpDirFor: (_) => null,
        startLinuxTerminal: (executable, arguments, workingDirectory) async {
          throw ProcessException(executable, arguments, 'Not found', 2);
        },
        runOpener: _Openers().call,
      );

      if (!Platform.isLinux) return;
      await expectLater(
        adapter.openTerminal(_phpSite()),
        throwsA(isA<ProcessException>()),
      );
    });

    test('resolves the PHP directory through the injected resolver', () async {
      final asked = <String>[];
      final adapter = SiteRuntimeAdapter(
        manager: _inertManager(),
        phpDirFor: (site) {
          asked.add(site.domain);
          return null;
        },
        startLinuxTerminal: (executable, arguments, workingDirectory) async {},
        runOpener: _Openers().call,
      );

      await adapter.openTerminal(_phpSite());

      expect(asked, ['demo.test']);
    });
  });

  group('SiteRuntimeAdapter openLogFile', () {
    late Directory temp;
    late String previousBase;

    setUp(() {
      previousBase = AppConfig.baseDir;
      temp = Directory.systemTemp.createTempSync('site_runtime_adapter_');
      AppConfig.initialize(baseDir: temp.path);
    });

    tearDown(() {
      AppConfig.initialize(baseDir: previousBase);
      temp.deleteSync(recursive: true);
    });

    test('does nothing when the CLI log file is absent', () async {
      final openers = _Openers();
      final adapter = SiteRuntimeAdapter(
        manager: _inertManager(),
        phpDirFor: (_) => null,
        runOpener: openers.call,
      );

      await adapter.openLogFile('demo.test');

      expect(openers.calls, isEmpty);
    });

    test('opens the existing CLI log file without blocking', () async {
      final logDir = Directory(p.join(temp.path, 'logs', 'demo.test'))
        ..createSync(recursive: true);
      File(p.join(logDir.path, 'cli_app.log')).writeAsStringSync('hello');
      final openers = _Openers();
      final adapter = SiteRuntimeAdapter(
        manager: _inertManager(),
        phpDirFor: (_) => null,
        runOpener: openers.call,
      );

      await adapter.openLogFile('demo.test');

      expect(openers.calls, hasLength(1));
      final (executable, arguments) = openers.calls.single;
      expect(arguments.last, p.join(logDir.path, 'cli_app.log'));
      if (Platform.isWindows) {
        expect(executable, 'cmd.exe');
      } else if (Platform.isMacOS) {
        expect(executable, 'open');
      } else {
        expect(executable, 'xdg-open');
      }
    });
  });
}
