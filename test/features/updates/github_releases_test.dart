import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dev_stack/core/security/app_http_overrides.dart';
import 'package:dev_stack/features/updates/data/github_releases.dart';
import 'package:dev_stack/features/updates/data/signed_manifest.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fixture.dart';

class _Client extends Fake implements HttpClient {
  final requests = <Uri>[];
  bool closed = false;
  int status = 200;
  List<int> manifest = signedBytes;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    requests.add(url);
    final data = url.path.endsWith('.sig') ? ascii.encode(signature) : manifest;
    return _Request(_Response(status, data));
  }

  @override
  void close({bool force = false}) => closed = true;
}

class _Request extends Fake implements HttpClientRequest {
  _Request(this.response);
  final HttpClientResponse response;
  @override
  Future<HttpClientResponse> close() async => response;
}

class _Response extends Stream<List<int>> implements HttpClientResponse {
  _Response(this.statusCode, this.data);
  @override
  final int statusCode;
  final List<int> data;
  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream.value(data).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const releases = GitHubReleases(verifier: SignedManifest(publicKey: testKey));
  test('uses the current HTTP override on every check, fetches only metadata', () async {
    final original = AppHttpOverrides.allowInsecureSsl;
    addTearDown(() => AppHttpOverrides.setAllowInsecureSsl(original));
    final settings = <bool>[];
    final clients = <_Client>[];
    await HttpOverrides.runZoned(
      () async {
        for (final enabled in [false, true, false]) {
          AppHttpOverrides.setAllowInsecureSsl(enabled);
          final release = await releases.latest();
          expect(release.version, '1.4.2');
          expect(
            GitHubReleases.page(release).toString(),
            'https://github.com/ngotuananh101/dev-stack/releases/tag/v1.4.2',
          );
        }
      },
      createHttpClient: (context) {
        expect(context, isNull);
        settings.add(AppHttpOverrides.allowInsecureSsl);
        clients.add(_Client());
        return clients.last;
      },
    );
    expect(settings, [false, true, false]);
    for (final client in clients) {
      expect(client.closed, isTrue);
      expect(
        client.requests.map((uri) => uri.toString()),
        unorderedEquals([
          for (final ext in ['json', 'sig'])
            'https://github.com/ngotuananh101/dev-stack/releases/latest/download/release-manifest.$ext',
        ]),
      );
    }
  });
  test(
    'rejects HTTP errors and oversized responses and closes the client',
    () async {
      for (final client in [
        _Client()..status = 404,
        _Client()..manifest = List.filled(1024 * 1024, 0),
      ]) {
        await HttpOverrides.runZoned(() async {
          await expectLater(
            releases.latest(),
            throwsA(
              client.status == 404
                  ? isA<HttpException>()
                  : isA<FormatException>(),
            ),
          );
        }, createHttpClient: (_) => client);
        expect(client.closed, isTrue);
      }
    },
  );
}
