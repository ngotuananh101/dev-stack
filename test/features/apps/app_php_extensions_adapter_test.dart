import 'dart:io';

import 'package:dev_stack/features/apps/data/app_php_extensions_adapter.dart';
import 'package:dev_stack/features/apps/data/php_settings_provider.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:dev_stack/features/apps/domain/php_extension.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// The PHP settings notifier with every real file/process read replaced.
class _RecordingPhpSettings extends PhpSettings {
  final List<String> calls = [];

  @override
  Future<List<PhpExtension>> getExtensions(
    AppModel app, [
    String? iniContent,
  ]) async {
    calls.add('get:${app.appId}');
    return const [
      PhpExtension(
        name: 'curl',
        fileName: 'php_curl.so',
        isEnabled: true,
        isFoundInIni: true,
        isZend: false,
      ),
    ];
  }

  @override
  Future<String?> toggleExtension(
    AppModel app,
    PhpExtension ext,
    bool enable, {
    Future<ProcessResult> Function(String, List<String>)? runProcess,
  }) async {
    calls.add('toggle:${app.appId}:${ext.name}:$enable');
    return 'curl enabled';
  }
}

/// Hands a real [Ref] owned by the test container to the adapter.
final Provider<Ref> _refProbe = Provider<Ref>((ref) => ref);

void main() {
  final app = AppModel(
    appId: 'php82',
    name: 'PHP 8.2',
    categories: const ['language'],
    groupName: 'php',
  );

  test('forwards reads and toggles to the one PHP settings notifier', () async {
    final settings = _RecordingPhpSettings();
    final scope = ProviderContainer.test(
      overrides: [phpSettingsProvider.overrideWith(() => settings)],
    );
    addTearDown(scope.dispose);
    final adapter = AppPhpExtensionsAdapter(scope.read(_refProbe));

    final extensions = await adapter.getExtensions(app);
    final note = await adapter.toggleExtension(app, extensions.single, false);

    expect(settings.calls, ['get:php82', 'toggle:php82:curl:false']);
    expect(extensions.single.name, 'curl');
    expect(note, 'curl enabled');
  });
}
