import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/app_model.dart';
import '../domain/app_php_extensions.dart';
import '../domain/php_extension.dart';
import 'php_settings_provider.dart';

/// Adapts the PHP settings notifier to the typed extension port.
///
/// The notifier is resolved at call time, so an invalidation elsewhere never
/// leaves a stale notifier behind. Every php.ini, bundle and package-manager
/// rule stays in the notifier; this adapter only forwards.
final class AppPhpExtensionsAdapter implements AppPhpExtensions {
  const AppPhpExtensionsAdapter(this._ref);

  final Ref _ref;

  @override
  Future<List<PhpExtension>> getExtensions(AppModel app) =>
      _ref.read(phpSettingsProvider.notifier).getExtensions(app);

  @override
  Future<String?> toggleExtension(
    AppModel app,
    PhpExtension extension,
    bool enable,
  ) => _ref
      .read(phpSettingsProvider.notifier)
      .toggleExtension(app, extension, enable);
}
