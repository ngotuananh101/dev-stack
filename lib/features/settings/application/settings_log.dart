/// The log sinks the Settings workflows report through.
///
/// Plain Dart so the application layer never imports the core log service;
/// composition binds it to that service.
library;

final class SettingsLog {
  const SettingsLog({required this.info, required this.error});

  final void Function(String message) info;
  final void Function(String message) error;
}
