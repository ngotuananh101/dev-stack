import 'app_model.dart';
import 'php_extension.dart';

/// Reads and toggles the PHP extensions presented in the settings modal.
///
/// The data adapter owns the php.ini/bundle inspection, the package-manager
/// command and the PHP-FPM reload; the port only exposes the two operations the
/// modal performs. A toggle returns the optional note the modal shows as a
/// toast, exactly as the legacy notifier did.
abstract interface class AppPhpExtensions {
  /// Lists the extensions for [app]; throws [UnsupportedError] when the
  /// platform cannot provide the list, which the modal renders with
  /// `UnsupportedError.message`.
  Future<List<PhpExtension>> getExtensions(AppModel app);

  /// Enables or disables [extension] on [app], returning an optional note.
  Future<String?> toggleExtension(
    AppModel app,
    PhpExtension extension,
    bool enable,
  );
}
