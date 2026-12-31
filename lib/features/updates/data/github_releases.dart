import 'dart:io';
import 'dart:typed_data';

import 'package:url_launcher/url_launcher.dart';

import '../domain/release.dart';
import 'signed_manifest.dart';

final class GitHubReleases {
  const GitHubReleases({this.verifier = const SignedManifest()});
  final SignedManifest verifier;

  static const _base = 'https://github.com/ngotuananh101/dev-stack/releases';
  static Uri page(Release release) =>
      Uri.parse('$_base/tag/v${release.version}');

  Future<bool> open(Release release) =>
      launchUrl(page(release), mode: LaunchMode.externalApplication);

  Future<Release> latest() async {
    // Use AppHttpOverrides, including the user's current Ignore SSL setting.
    // A new client also avoids reusing TLS sessions after a preference change.
    final client = HttpClient();
    try {
      final files = await Future.wait([
        _read(client, 'json', 256 * 1024),
        _read(client, 'sig', 1024),
      ], eagerError: true).timeout(const Duration(seconds: 15));
      return await verifier.verify(files[0], files[1]);
    } finally {
      client.close(force: true);
    }
  }

  Future<List<int>> _read(
    HttpClient client,
    String extension,
    int limit,
  ) async {
    final uri = Uri.parse('$_base/latest/download/release-manifest.$extension');
    final request = await client.getUrl(uri);
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('Release metadata HTTP ${response.statusCode}');
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response) {
      if (bytes.length + chunk.length > limit) {
        throw const FormatException('Release metadata too large');
      }
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }
}
