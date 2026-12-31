typedef ReleaseAsset = ({
  String name,
  String platform,
  int size,
  String sha256,
});

/// Schema 1 of scripts/sign-release-manifest.js. No URL comes from the payload.
final class Release {
  Release._(this.version, this.channel, this.notes, this.assets);

  final String version;
  final String channel;
  final String notes;
  final List<ReleaseAsset> assets;

  static const _packages = {
    'dev-stack-windows-x64-installer.exe': ('windows', 'installer'),
    'dev-stack-windows-x64.zip': ('windows', 'zip'),
    'dev-stack-linux-x64.AppImage': ('linux', 'appimage'),
    'dev-stack-linux-x64.deb': ('linux', 'deb'),
    'dev-stack-linux-x64.rpm': ('linux', 'rpm'),
    'dev-stack-linux-x64.tar.gz': ('linux', 'tar.gz'),
    'dev-stack-linux-x64.zip': ('linux', 'zip'),
  };
  static final _hash = RegExp(r'^[0-9a-f]{64}$');

  factory Release.parse(Object? json) {
    if (json
        case {
          'schemaVersion': int schema,
          'tag': String tag,
          'version': String version,
          'buildNumber': int? build,
          'channel': String channel,
          'releaseNotes': String notes,
          'assets': List entries,
        }
        when (json as Map).length == 7 &&
            schema == 1 &&
            tag == 'v$version' &&
            (build == null || build >= 0) &&
            const {'stable', 'beta', 'rc'}.contains(channel) &&
            entries.isNotEmpty) {
      _parts(version);
      final names = <String>{};
      final assets = <ReleaseAsset>[];
      for (final entry in entries) {
        if (entry
            case {
              'name': String name,
              'platform': String platform,
              'format': String format,
              'size': int size,
              'sha256': String sha256,
            }
            when entry.length == 5 &&
                _packages[name] == (platform, format) &&
                size >= 0 &&
                _hash.hasMatch(sha256) &&
                names.add(name)) {
          assets.add((
            name: name,
            platform: platform,
            size: size,
            sha256: sha256,
          ));
        } else {
          throw const FormatException('Invalid release asset');
        }
      }
      return Release._(version, channel, notes, List.unmodifiable(assets));
    }
    throw const FormatException('Invalid release manifest');
  }

  static List<int> _parts(String version) {
    if (!RegExp(r'^\d+\.\d+\.\d+$').hasMatch(version)) {
      throw const FormatException('Invalid release version');
    }
    return version.split('.').map(int.parse).toList();
  }

  // Builds with the same version share a single release tag.
  bool isNewerThan(String installed) {
    final local = _parts(installed);
    final remote = _parts(version);
    for (var i = 0; i < local.length; i++) {
      if (remote[i] != local[i]) return remote[i] > local[i];
    }
    return false;
  }
}

final class InvalidSignature implements Exception {
  const InvalidSignature();
}
