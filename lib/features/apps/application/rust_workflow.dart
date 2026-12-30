import '../../../shared/utils/batch_models.dart';
import '../domain/app_installation.dart';
import '../domain/app_model.dart';
import '../domain/rust.dart';

/// A single SDK owns several toolchains. Never send it through archive swaps
/// or generic directory deletion: the sibling Cargo home is user data.
class RustWorkflow {
  RustWorkflow({
    required this.runtime,
    required this.store,
    required this.prerequisite,
    required this.installPrerequisite,
    required this.publish,
  });
  final RustTools runtime;
  final AppInstallationStore store;
  final Future<String?> Function() prerequisite;
  final Future<void> Function() installPrerequisite;
  final void Function(AppModel) publish;
  bool _busy = false;

  Future<T> _exclusive<T>(AppModel app, Future<T> Function() run) async {
    if (app.appId != 'rust') throw ArgumentError('Expected Rust');
    if (_busy) throw StateError('Another Rust operation is in progress.');
    _busy = true;
    try {
      await store.ready();
      if (app.isInstalled && app.location != runtime.location) {
        throw StateError('Rust is outside the current managed directory.');
      }
      return await run();
    } finally {
      _busy = false;
    }
  }

  bool isRequired(RustAction action, String name) =>
      (action == RustAction.removeComponent &&
          const {'rustc', 'rust-std', 'cargo'}.contains(name)) ||
      (action == RustAction.removeTarget && name == runtime.hostTarget);

  Future<String?> conflict() => runtime.conflict();

  Future<void> install(
    AppModel app,
    CancelToken token, {
    Future<bool> Function(String command)? ask,
  }) => _exclusive(app, () async {
    if (app.isInstalled) throw StateError('Rust is already installed.');
    void check() {
      if (token.isCancelled) throw InstallationCancelledException();
    }

    void stage(String message) {
      app
        ..installStatus = message
        ..addLog(message);
      publish(app);
    }

    check();
    var bootstrapped = false;
    app
      ..status = 'installing'
      ..installLogs = []
      ..installProgress = null;
    try {
      stage('Checking native build tools…');
      final command = await prerequisite();
      if (command != null) {
        check();
        if (ask == null) throw StateError('Requires: $command');
        if (!await ask(command)) {
          _clear(app);
          return;
        }
        check();
        stage('Installing build tools…');
        await installPrerequisite();
      }
      check();
      stage('Downloading and verifying rustup…');
      await runtime.bootstrap(token);
      bootstrapped = true;
      check();
      stage('Installing Rust Stable, Cargo, rustfmt and Clippy…');
      await runtime.apply(RustAction.install, 'stable', 'stable', token: token);
      check();
      await runtime.apply(RustAction.use, 'stable', 'stable', token: token);
      check();
      stage('Checking the compiler, Cargo and native linker…');
      final version = await runtime.verify('stable');
      check();
      app
        ..isInstalled = true
        ..status = 'installed'
        ..installedAt = DateTime.now()
        ..installedVersion = version
        ..location = runtime.location
        ..execFilePath = runtime.compiler
        ..cliFilePath = runtime.cargo
        ..isAddedToPath = false;
      await store.save(app);
      app
        ..installProgress = 1.0
        ..installStatus = null
        ..addLog('Rust $version installed.');
    } catch (_) {
      _clear(app);
      if (bootstrapped) await runtime.cleanup();
      rethrow;
    } finally {
      publish(app);
    }
  });

  void _clear(AppModel app) {
    app
      ..installProgress = null
      ..installStatus = null
      ..installLogs = []
      ..isInstalled = false
      ..status = 'not_installed'
      ..installedAt = null
      ..installedVersion = null
      ..location = null
      ..execFilePath = null
      ..cliFilePath = null
      ..isAddedToPath = false;
  }

  Future<void> uninstall(AppModel app) => _exclusive(app, () async {
    if (!app.isInstalled) return;
    if (app.isAddedToPath) await _path(app, false);
    await runtime.cleanup();
    await store.delete(app.appId);
    _clear(app);
    publish(app);
  });

  Future<void> togglePath(AppModel app) => _exclusive(app, () async {
    if (!app.isInstalled) throw StateError('Install Rust first.');
    await _path(app, !app.isAddedToPath);
  });

  Future<void> _path(AppModel app, bool enabled) async {
    await runtime.setPath(enabled);
    app.isAddedToPath = enabled;
    try {
      await store.save(app);
    } catch (_) {
      app.isAddedToPath = !enabled;
      await runtime.setPath(!enabled);
      rethrow;
    }
    publish(app);
  }

  Future<RustState> inspect(AppModel app) => _exclusive(app, () async {
    if (!app.isInstalled) throw StateError('Install Rust first.');
    final channels = await runtime.channels();
    return runtime.inspect(channels);
  });

  Future<void> change(AppModel app, RustAction action, String name) =>
      _exclusive(app, () async {
        if (!app.isInstalled) throw StateError('Install Rust first.');
        action.validate(name);
        final channels = await runtime.channels();
        final current = channels.current;
        if (action == RustAction.remove && name == current) {
          throw StateError('Choose a different default before removal.');
        }
        if (isRequired(action, name)) {
          throw StateError('Cannot remove a required host component.');
        }
        if (const {
              RustAction.use,
              RustAction.remove,
              RustAction.update,
            }.contains(action) &&
            !channels.names.contains(name)) {
          throw StateError('This toolchain is not installed.');
        }
        await runtime.apply(action, name, current);
        if (action == RustAction.use ||
            (name == current &&
                (action == RustAction.update ||
                    action == RustAction.install))) {
          final prior = app.installedVersion;
          try {
            app.installedVersion = await runtime.verify(name);
            await store.save(app);
          } catch (_) {
            app.installedVersion = prior;
            if (action == RustAction.use) {
              await runtime.apply(RustAction.use, current, name);
            }
            rethrow;
          }
          publish(app);
        }
      });
}
