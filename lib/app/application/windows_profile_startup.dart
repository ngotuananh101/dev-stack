final class WindowsProfileStartup<T extends Object> {
  WindowsProfileStartup({
    required this._supportDirectory,
    required this._migrate,
    required this._restart,
  });

  final Future<T> Function() _supportDirectory;
  final Future<bool> Function(T) _migrate;
  final Future<void> Function() _restart;
  bool _restartPending = false;

  /// Returns null when startup must end without opening the database.
  /// DatabaseBootstrap serializes callers and retries failures.
  Future<T?> prepare() async {
    if (!_restartPending) {
      final directory = await _supportDirectory();
      _restartPending = await _migrate(directory);
      if (!_restartPending) return directory;
    }
    await _restart();
    return null;
  }
}
