import '../domain/release.dart';

enum UpdateStatus { available, current, unsupported, invalid, offline }

final class UpdateResult {
  const UpdateResult(this.status, [this.available]);
  final UpdateStatus status;
  final Release? available;
}

final class CheckForUpdates {
  const CheckForUpdates(
    this.installed,
    this.platform,
    this.readVerifiedRelease,
  );

  final String installed;
  final String platform;
  final Future<Release> Function() readVerifiedRelease;

  Future<UpdateResult> call() async {
    try {
      final latest = await readVerifiedRelease();
      if (latest.channel != 'stable' ||
          !latest.assets.any((asset) => asset.platform == platform)) {
        return const UpdateResult(UpdateStatus.unsupported);
      }
      return latest.isNewerThan(installed)
          ? UpdateResult(UpdateStatus.available, latest)
          : const UpdateResult(UpdateStatus.current);
    } on InvalidSignature {
      return const UpdateResult(UpdateStatus.invalid);
    } on FormatException {
      return const UpdateResult(UpdateStatus.invalid);
    } on Exception {
      return const UpdateResult(UpdateStatus.offline);
    }
  }
}
