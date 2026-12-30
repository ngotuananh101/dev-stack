import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dev_stack/core/services/background_process.dart';
import 'package:dev_stack/features/apps/application/rust_workflow.dart';
import 'package:dev_stack/features/apps/data/rust_host.dart';
import 'package:dev_stack/features/apps/data/rust_path.dart';
import 'package:dev_stack/features/apps/data/rust_runtime.dart';
import 'package:dev_stack/features/apps/domain/app_installation.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:dev_stack/features/apps/domain/rust.dart';
import 'package:dev_stack/shared/utils/batch_models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class Store extends Fake implements AppInstallationStore {
  String? version;
  bool fail = false;
  @override
  Future<void> ready() async {}
  @override
  Future<void> save(AppModel app) async {
    if (fail) throw StateError('database busy');
    version = app.installedVersion;
  }

  @override
  Future<void> delete(String appId) async => version = null;
}

AppModel rustApp() =>
    AppModel(appId: 'rust', name: 'Rust', categories: ['runtime']);

void main() {
  for (final windows in [true, false]) {
    for (final staged in [true, false]) {
      final file = '${staged ? 'new-' : ''}apps${windows ? '' : '-linux'}.json';
      test('$file includes a pinned Rust bootstrap, separate from RustFS', () {
        final entries =
            jsonDecode(File('assets/data/$file').readAsStringSync())['apps']
                as List;
        final rust = entries.singleWhere((a) => a['id'] == 'rust');
        expect(rust['category'], 'runtime');
        expect(rust['cli_file'], windows ? 'cargo.exe' : 'cargo');
        final host = RustHost.forAbi(windows ? 'windows_x64' : 'linux_x64');
        expect(rust['versions']['stable'], host.url);
        expect(rust['sha256']['stable'], host.checksum);
      });
    }
  }
  test('selects native installers and fails closed on unknown hosts', () {
    expect(
      RustHost.forAbi('windows_arm64').url,
      endsWith('/aarch64-pc-windows-msvc/rustup-init.exe'),
    );
    expect(
      RustHost.forAbi('linux_arm64').url,
      endsWith('/aarch64-unknown-linux-gnu/rustup-init'),
    );
    expect(() => RustHost.forAbi('macos_x64'), throwsUnsupportedError);
  });

  late Directory home;
  late String root;
  late Store store;
  late RustWorkflow workflow;
  late RustRuntime runtime;
  late AppModel app;
  late File profile;
  final commands = <String>[];
  final binary = utf8.encode('fixture');
  bool corrupt = false, failLink = false;
  String? prerequisite;
  var defaultName = 'stable';
  final env = <String, String>{};
  setUp(() async {
    home = await Directory.systemTemp.createTemp('rust test ');
    root = p.join(home.path, 'apps', 'rust');
    profile = File(p.join(home.path, '.profile'))
      ..writeAsStringSync('# original\n');
    store = Store();
    app = rustApp();
    commands.clear();
    defaultName = 'stable';
    corrupt = failLink = false;
    prerequisite = null;
    env
      ..clear()
      ..addAll({
        'HOME': home.path,
        'PATH': '',
        'CARGO_HOME': '/external',
        'RUSTUP_TOOLCHAIN': 'other',
        'CARGO_INSTALL_ROOT': '/external',
      });
    runtime = RustRuntime(
      root: root,
      environment: env,
      host: RustHost(
        'x86_64-unknown-linux-gnu',
        sha256.convert(binary).toString(),
      ),
      download: (_, token) async => corrupt ? [1] : binary,
      run: (exe, args, cwd, environment, {CancelToken? token}) async {
        expect(environment['CARGO_HOME'], p.join(root, 'cargo'));
        expect(environment['RUSTUP_HOME'], p.join(root, 'sdk', 'rustup'));
        expect(environment['RUSTUP_TOOLCHAIN'], isNull);
        expect(environment['CARGO_INSTALL_ROOT'], isNull);
        expect(p.isWithin(root, cwd), isTrue);
        final cmd = '${p.basename(exe)} ${args.join(' ')}';
        commands.add(cmd);
        String output = '';
        if (cmd == 'rustup toolchain list') {
          output =
              'stable-x86_64-unknown-linux-gnu ${defaultName == 'stable' ? '(active, default)' : ''}\nnightly-x86_64-unknown-linux-gnu ${defaultName == 'nightly' ? '(default)' : ''}\n';
        }
        if (cmd.startsWith('rustup default ')) defaultName = args.last;
        if (cmd.startsWith('rustup component list')) output = 'cargo-x86_64-unknown-linux-gnu (installed)\nrust-src\nrustfmt-x86_64-unknown-linux-gnu (installed)\n';
        if (cmd.startsWith('rustup target list')) {
          output =
              'x86_64-unknown-linux-gnu (installed)\nwasm32-unknown-unknown\n';
        }
        if (cmd.contains('install --list')) {
          output = 'ripgrep v14.1.0:\n    rg\n';
        }
        if (cmd.startsWith('rustc ') && cmd.endsWith('--version')) {
          output =
              'rustc ${defaultName == 'stable' ? '1.88.0' : '1.90.0-nightly'} (abc)';
        }
        if (cmd.startsWith('cargo ') && cmd.endsWith('--version')) {
          output = 'cargo 1.88.0';
        }
        if (failLink && cmd.contains('.rs')) throw StateError('linker missing');
        return output;
      },
    );
    workflow = RustWorkflow(
      runtime: runtime,
      store: store,
      prerequisite: () async => prerequisite,
      installPrerequisite: () async {
        commands.add('install deps');
        prerequisite = null;
      },
      publish: (_) {},
    );
  });
  tearDown(() => home.delete(recursive: true));
  Future<void> install() => workflow.install(app, CancelToken());

  for (final arch in ['x64', 'arm64']) {
    test('Windows $arch needs MSVC and matching SDK libraries', () async {
      final vswhere = File(
        p.join(
          home.path,
          'Microsoft Visual Studio',
          'Installer',
          'vswhere.exe',
        ),
      );
      await vswhere.create(recursive: true);
      final previous = BackgroundProcess.debugRun;
      addTearDown(() => BackgroundProcess.debugRun = previous);
      BackgroundProcess.debugRun = (exe, args) async {
        expect(exe, vswhere.path);
        expect(
          args,
          contains(
            'Microsoft.VisualStudio.Component.VC.Tools.${arch == 'arm64' ? 'ARM64' : 'x86.x64'}',
          ),
        );
        return ProcessResult(1, 0, 'Visual Studio', '');
      };
      final prerequisites = RustPrerequisites(
        RustHost.forAbi('windows_$arch'),
        environment: {'ProgramFiles(x86)': home.path},
      );
      final lib = p.join(
        home.path,
        'Windows Kits',
        '10',
        'Lib',
        '10.0.22621.0',
      );
      await File(p.join(lib, 'um', arch, 'kernel32.lib'))
          .create(recursive: true);
      await File(
        p.join(lib, 'ucrt', arch == 'x64' ? 'arm64' : 'x64', 'ucrt.lib'),
      ).create(recursive: true);
      expect(
        await prerequisites.check(),
        contains('Microsoft.VisualStudio.Workload.VCTools'),
      );
      await File(p.join(lib, 'ucrt', arch, 'ucrt.lib')).create(recursive: true);
      expect(await prerequisites.check(), isNull);
    });
  }

  test('runner waits for the cancelled process to exit', () async {
    final tools = RustRuntime(root: root, host: runtime.host, environment: env);
    final token = CancelToken();
    final pidFile = File(p.join(home.path, 'started'));
    final running = tools.run(
      '/bin/sh',
      ['-c', r'printf "%s" "$$" > started; exec /bin/sleep 5'],
      home.path,
      {},
      token: token,
    );
    final result = expectLater(
      running,
      throwsA(isA<InstallationCancelledException>()),
    );
    final timer = Stopwatch()..start();
    while ((!pidFile.existsSync() || pidFile.lengthSync() == 0) &&
        timer.elapsed < const Duration(seconds: 3)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    token.cancel();
    await result.timeout(const Duration(seconds: 2));
    final pid = int.parse(pidFile.readAsStringSync());
    expect(Directory('/proc/$pid').existsSync(), isFalse);
  }, skip: !Platform.isLinux);

  test(
    'cancel reaches the running stable download before SDK cleanup',
    () async {
      final cancellation = CancelToken();
      final tools = RustRuntime(
        root: root,
        host: runtime.host,
        environment: env,
        download: runtime.download,
        run: (exe, args, cwd, environment, {CancelToken? token}) async {
          if (args.first == 'toolchain') {
            expect(token, same(cancellation));
            cancellation.cancel();
            await token!.whenCancelled;
            throw InstallationCancelledException();
          }
          return runtime.run(exe, args, cwd, environment);
        },
      );
      final flow = RustWorkflow(
        runtime: tools,
        store: store,
        prerequisite: () async => null,
        installPrerequisite: () async {},
        publish: (_) {},
      );
      await expectLater(
        flow.install(app, cancellation),
        throwsA(isA<InstallationCancelledException>()),
      );
      expect(app.isInstalled, isFalse);
      expect(Directory(tools.location).existsSync(), isFalse);
      expect(store.version, isNull);
    },
  );

  test('hash mismatch never launches bootstrap and retry installs and verifies stable', () async {
    corrupt = true;
    await expectLater(install(), throwsStateError);
    expect(commands, isEmpty);
    expect(app.isInstalled, isFalse);
    corrupt = false;
    await install();
    expect(
      commands,
      contains(
        'rustup toolchain install stable --profile default --no-self-update',
      ),
    );
    expect(commands, contains('cargo +stable --version'));
    expect(
      commands.any((c) => c.startsWith('rustc +stable ') && c.contains('.rs')),
      isTrue,
    );
    expect(store.version, '1.88.0');
    expect(app.isInstalled, isTrue);
    expect(app.isAddedToPath, isFalse);
    expect(await workflow.conflict(), isNotNull);
    await expectLater(workflow.togglePath(app), throwsStateError);
    expect(profile.readAsStringSync(), '# original\n');
  });
  test('publish prerequisite progress, cancellation and completion to the install dialog', () async {
    prerequisite = 'install build tools';
    final token = CancelToken();
    await expectLater(
      workflow.install(
        app,
        token,
        ask: (_) async {
          expect(app.status, 'installing');
          expect(app.installLogs, isNotEmpty);
          token.cancel();
          return true;
        },
      ),
      throwsA(isA<InstallationCancelledException>()),
    );
    expect(app.status, 'not_installed');
    expect(app.installStatus, isNull);
    expect(commands, isEmpty);
    await workflow.install(app, CancelToken(), ask: (_) async => true);
    expect(app.installLogs.join(' '), contains('build tools'));
    expect(app.installLogs.join(' '), contains('rustup'));
    expect(app.installProgress, 1.0);
  });
  test(
    'no implicit OS package install; a declined prompt stops before download',
    () async {
      prerequisite = 'apt-get install build-essential';
      await workflow.install(app, CancelToken(), ask: (_) async => false);
      expect(commands, isEmpty);
      expect(app.isInstalled, isFalse);
      await workflow.install(app, CancelToken(), ask: (_) async => true);
      expect(commands.first, 'install deps');
      expect(app.isInstalled, isTrue);
    },
  );
  test(
    'cancel and linker failure leave no installed record or partial SDK',
    () async {
      await expectLater(
        workflow.install(app, CancelToken()..cancel()),
        throwsA(isA<InstallationCancelledException>()),
      );
      expect(commands, isEmpty);
      failLink = true;
      await expectLater(install(), throwsStateError);
      expect(store.version, isNull);
      expect(Directory(p.join(root, 'sdk')).existsSync(), isFalse);
      expect(app.isInstalled, isFalse);
    },
  );
  test('refuses to claim existing unmarked installation', () async {
    final foreign = File(p.join(root, 'sdk', 'keep'))
      ..createSync(recursive: true);
    await expectLater(install(), throwsStateError);
    expect(foreign.existsSync(), isTrue);
    expect(commands, isEmpty);
  });
  test(
    'PATH is reversible and uninstall preserves user Cargo data and binaries',
    () async {
      env.remove('CARGO_HOME');
      env.remove('RUSTUP_TOOLCHAIN');
      await install();
      final files =
          ['credentials.toml', 'config.toml', 'bin/rg', '.crates2.json']
              .map(
                (s) =>
                    File(p.join(root, 'cargo', s))..createSync(recursive: true),
              )
              .toList();
      await workflow.togglePath(app);
      final text = profile.readAsStringSync();
      expect(text, contains('CARGO_HOME='));
      expect(text, contains('RUSTUP_HOME='));
      expect(text, contains(p.join(root, 'cargo', 'bin')));
      expect(text, isNot(contains('RUSTUP_TOOLCHAIN')));
      await workflow.togglePath(app);
      expect(profile.readAsStringSync(), '# original\n');
      store.fail = true;
      await expectLater(workflow.togglePath(app), throwsStateError);
      expect(profile.readAsStringSync(), '# original\n');
      expect(app.isAddedToPath, isFalse);
      store.fail = false;
      await workflow.togglePath(app);
      await workflow.uninstall(app);
      expect(profile.readAsStringSync(), '# original\n');
      expect(store.version, isNull);
      expect(Directory(p.join(root, 'sdk')).existsSync(), isFalse);
      expect(files.every((f) => f.existsSync()), isTrue);
      await install();
      expect(files.every((f) => f.existsSync()), isTrue);
    },
  );
  test('profile conflict is not overwritten or erased', () async {
    final path = RustPath(
      root: root,
      environment: {'HOME': home.path},
      windows: false,
    );
    profile.writeAsStringSync('export RUSTUP_HOME=/other\n');
    await expectLater(path.setEnabled(true), throwsStateError);
    await path.setEnabled(false);
    expect(profile.readAsStringSync(), 'export RUSTUP_HOME=/other\n');
  });
  test('lists default not directory override, components, targets and Cargo packages', () async {
    await install();
    final state = await workflow.inspect(app);
    expect(state.current, 'stable');
    expect(state.toolchains, ['stable', 'nightly']);
    expect(state.components['rustfmt'], isTrue);
    expect(state.components['rust-src'], isFalse);
    expect(state.targets['wasm32-unknown-unknown'], isFalse);
    expect(state.packages, {'ripgrep': '14.1.0'});
    expect(commands, contains('rustup component list --toolchain stable'));
  });
  test('manages named and pinned channels, updates actual compiler version and scopes mutations', () async {
    await install();
    Future<void> change(RustAction op, String name) =>
        workflow.change(app, op, name);
    await change(RustAction.install, '1.85.0');
    await change(RustAction.install, 'beta');
    await change(RustAction.use, 'nightly');
    expect(store.version, '1.90.0-nightly');
    await change(RustAction.update, 'nightly');
    await change(RustAction.remove, 'stable');
    await change(RustAction.addComponent, 'rust-src');
    await change(RustAction.removeComponent, 'rustfmt');
    await change(RustAction.addTarget, 'wasm32-unknown-unknown');
    await change(RustAction.removeTarget, 'wasm32-unknown-unknown');
    await change(RustAction.installPackage, 'ripgrep');
    await change(RustAction.removePackage, 'ripgrep');
    expect(
      commands,
      containsAll([
        'rustup toolchain install 1.85.0 --profile default --no-self-update',
        'rustup toolchain install beta --profile default --no-self-update',
        'rustup update nightly --no-self-update',
        'rustup toolchain uninstall stable',
        'rustup component add rust-src --toolchain nightly',
        'rustup component remove rustfmt --toolchain nightly',
        'rustup target add wasm32-unknown-unknown --toolchain nightly',
        'rustup target remove wasm32-unknown-unknown --toolchain nightly',
        'cargo +nightly install ripgrep --root ${p.join(root, 'cargo')}',
        'cargo +nightly uninstall ripgrep --root ${p.join(root, 'cargo')}',
      ]),
    );
  });
  test('rejects option/path injection, default toolchain removal and core component loss', () async {
    await install();
    commands.clear();
    for (final op in RustAction.values) {
      for (final name in ['--help', '../bad', 'x;whoami', 'a b']) {
        await expectLater(workflow.change(app, op, name), throwsArgumentError);
      }
    }
    expect(commands, isEmpty);
    await expectLater(
      workflow.change(app, RustAction.remove, 'stable'),
      throwsStateError,
    );
    await expectLater(
      workflow.change(app, RustAction.removeComponent, 'cargo'),
      throwsStateError,
    );
    expect(
      commands.any(
        (c) => c.contains('uninstall') || c.contains('component remove'),
      ),
      isFalse,
    );
  });
}
