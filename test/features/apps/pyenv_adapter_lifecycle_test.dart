import 'dart:io';

import 'package:dev_stack/app/providers/apps_bindings.dart';
import 'package:dev_stack/features/apps/data/apps_provider.dart';
import 'package:dev_stack/features/apps/data/pyenv_provider.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:dev_stack/features/apps/presentation/providers/apps_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// An Apps owner that publishes one already-loaded app list.
final class _StaticApps extends Apps {
  _StaticApps(this._apps);

  final List<AppModel> _apps;

  @override
  Future<List<AppModel>> build() async => _apps;
}

/// A pyenv notifier whose build and list operations touch `ref` after an
/// async gap, as the real notifier does when it awaits `pyenv` shell calls and
/// then resolves the installed app through `ref`.
final class _DelayedPyenv extends Pyenv {
  @override
  Future<PyenvState> build() async {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await ref.read(appsProvider.future);
    return PyenvState(installedVersions: const ['3.12.4'], activeVersion: null);
  }

  @override
  Future<List<String>> getInstallableVersions() async {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await ref.read(appsProvider.future);
    return const ['3.13.1'];
  }
}

void main() {
  test(
    'listing installable versions and reading state keep pyenvProvider alive',
    () async {
      final container = ProviderContainer.test(
        overrides: [
          ...appsOverrides(),
          appsProvider.overrideWith(() => _StaticApps(const [])),
          pyenvProvider.overrideWith(_DelayedPyenv.new),
        ],
      );

      // Mirrors the modal: initState starts the installable-versions request,
      // then the first build watches appPyenvStateProvider.
      final controller = container.read(appCatalogControllerProvider);
      final installableFuture = controller.getInstallablePyenvVersions();
      final subscription = container.listen(appPyenvStateProvider, (_, _) {});
      addTearDown(subscription.close);
      final stateFuture = container.read(appPyenvStateProvider.future);

      final installable = await installableFuture;
      final state = await stateFuture;
      await container.pump();

      expect(installable, ['3.13.1']);
      expect(state.installedVersions, ['3.12.4']);
      expect(container.read(pyenvProvider.exists), isTrue);
    },
  );

  test(
    'the real adapter runs pyenv shell commands with the app environment',
    () async {
      final dir = Directory.systemTemp.createTempSync('pyenv_adapter_test_');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });

      final log = File('${dir.path}/calls.log');
      final script = File('${dir.path}/libexec/pyenv');
      script.parent.createSync(recursive: true);
      script.writeAsStringSync('''
#!/bin/sh
printf '%s|%s|%s\\n' "\$PYENV_ROOT" "\$1" "\$2" >> "${log.path}"
case "\$1:\$2" in
  versions:)
    printf '* system\\n  3.12.4\\n'
    ;;
  install:-l)
    printf 'Available versions:\\n  3.11.9\\n  3.12.4\\n  3.13.1\\n'
    ;;
esac
''');
      Process.runSync('chmod', ['+x', script.path]);

      final pyenvApp = AppModel(
        appId: 'pyenv',
        name: 'pyenv',
        categories: const ['runtime'],
        location: dir.path,
        cliFilePath: script.path,
        isInstalled: true,
      );

      final container = ProviderContainer.test(
        overrides: [
          ...appsOverrides(),
          appsProvider.overrideWith(() => _StaticApps([pyenvApp])),
        ],
      );
      final subscription = container.listen(appPyenvStateProvider, (_, _) {});
      addTearDown(subscription.close);

      final controller = container.read(appCatalogControllerProvider);
      final installable = await controller.getInstallablePyenvVersions();
      final state = await container.read(appPyenvStateProvider.future);

      expect(installable, ['3.13.1', '3.12.4', '3.11.9']);
      expect(state.installedVersions, ['3.12.4']);
      expect(state.activeVersion, isNull);
      expect(log.readAsLinesSync(), everyElement(startsWith('${dir.path}|')));
    },
    skip: !Platform.isLinux,
  );
}
