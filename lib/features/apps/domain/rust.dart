import '../../../shared/utils/batch_models.dart';

enum RustAction {
  install,
  use,
  update,
  remove,
  addComponent,
  removeComponent,
  addTarget,
  removeTarget,
  installPackage,
  removePackage;

  void validate(String name) {
    final pattern = switch (this) {
      install ||
      use ||
      update ||
      remove => r'^(stable|beta|nightly|[0-9]+\.[0-9]+\.[0-9]+)$',
      installPackage || removePackage => r'^[A-Za-z0-9_][A-Za-z0-9_-]{0,63}$',
      _ => r'^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$',
    };
    if (!RegExp(pattern).hasMatch(name)) {
      throw ArgumentError('Invalid $name for $this');
    }
  }
}

typedef RustChannels = ({List<String> names, String current});

class RustState {
  const RustState({
    required this.current,
    required this.toolchains,
    required this.components,
    required this.targets,
    required this.packages,
  });
  final String current;
  final List<String> toolchains;
  final Map<String, bool> components;
  final Map<String, bool> targets;
  final Map<String, String> packages;
}

abstract interface class RustTools {
  String get location;
  String get compiler;
  String get cargo;
  String get hostTarget;
  Future<String?> conflict();
  Future<void> bootstrap(CancelToken token);
  Future<void> cleanup();
  Future<void> setPath(bool enabled);
  Future<String> verify(String channel);
  Future<RustChannels> channels();
  Future<RustState> inspect(RustChannels channels);
  Future<void> apply(
    RustAction action,
    String name,
    String channel, {
    CancelToken? token,
  });
}
