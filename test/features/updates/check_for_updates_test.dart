import 'dart:convert';

import 'package:dev_stack/features/updates/application/check_for_updates.dart';
import 'package:dev_stack/features/updates/data/signed_manifest.dart';
import 'package:dev_stack/features/updates/domain/release.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fixture.dart';

void main() {
  const verifier = SignedManifest(publicKey: testKey);
  test('accepts exact Node-signed bytes, including final newline', () async {
    final release = await verifier.verify(signedBytes, utf8.encode(signature));
    expect(release.version, '1.4.2');
    expect(release.notes, 'Test release notes.');
    expect(release.assets.last.sha256, 'b' * 64);
  });

  test(
    'rejects tampering, invalid signatures and signatures from another key',
    () async {
      for (final (key, bytes, text) in [
        (testKey, signedBytes.sublist(0, signedBytes.length - 1), signature),
        (testKey, signedBytes, 'not base64'),
        (testKey, signedBytes, base64Encode(List.filled(63, 0))),
        (testKey, signedBytes, 'A${signature.substring(1)}'),
        (testKey, [0xff], signature),
      ]) {
        await expectLater(
          SignedManifest(publicKey: key).verify(bytes, utf8.encode(text)),
          throwsA(isA<InvalidSignature>()),
        );
      }
      await expectLater(
        const SignedManifest().verify(signedBytes, utf8.encode(signature)),
        throwsA(isA<InvalidSignature>()),
      );
    },
  );

  test('rejects malformed schema, version and artifact metadata', () {
    for (final patch in <Map<String, dynamic>>[
      {'schemaVersion': 2},
      {'schemaVersion': 1.0},
      {'tag': 'v1.4.3'},
      {'version': '1.4', 'tag': 'v1.4'},
      {'version': '1.4.2-beta', 'tag': 'v1.4.2-beta'},
      {'extra': true},
      {'buildNumber': -1},
      {'buildNumber': '7'},
      {'channel': 'nightly'},
      {'releaseNotes': null},
      {'assets': []},
      {
        'assets': [null],
      },
      {
        'assets': [fixture()['assets'][0], fixture()['assets'][0]],
      },
    ]) {
      expect(
        () => Release.parse(fixture()..addAll(patch)),
        throwsFormatException,
        reason: '$patch',
      );
    }
    for (final field in fixture().keys) {
      expect(
        () => Release.parse(fixture()..remove(field)),
        throwsFormatException,
        reason: field,
      );
    }
    for (final patch in <Map<String, dynamic>>[
      {'name': '../bad'},
      {'platform': 'windows'},
      {'format': 'zip'},
      {'size': -1},
      {'size': 1.5},
      {'sha256': 'A' * 64},
      {'sha256': 'a' * 63},
      {'url': 'https://example.org'},
    ]) {
      final json = fixture();
      json['assets'][0].addAll(patch);
      expect(
        () => Release.parse(json),
        throwsFormatException,
        reason: '$patch',
      );
    }
  });

  test('compares numeric release tags, not build numbers or strings', () async {
    final latest = Release.parse(fixture()..['buildNumber'] = null);
    for (final current in ['0.99.99', '1.3.99', '1.4.1']) {
      final result = await CheckForUpdates(
        current,
        'linux',
        () async => latest,
      )();
      expect(result.available, same(latest));
    }
    for (final current in ['1.4.2', '1.4.10', '1.10.0', '2.0.0']) {
      expect(
        (await CheckForUpdates(
          current,
          'windows',
          () async => latest,
        )()).status,
        UpdateStatus.current,
      );
    }
    expect(
      (await CheckForUpdates('invalid', 'linux', () async => latest)()).status,
      UpdateStatus.invalid,
    );
  });

  test('only offers stable releases with a package for this OS', () async {
    for (final data in [
      fixture()..['channel'] = 'beta',
      fixture()..['channel'] = 'rc',
      fixture()..['assets'] = [fixture()['assets'].last],
    ]) {
      final check = CheckForUpdates(
        '1.4.1',
        'linux',
        () async => Release.parse(data),
      );
      expect((await check()).status, UpdateStatus.unsupported);
    }
  });

  test('distinguishes invalid data from network failures', () async {
    for (final (error, status) in [
      (const FormatException(), UpdateStatus.invalid),
      (const InvalidSignature(), UpdateStatus.invalid),
      (Exception('offline'), UpdateStatus.offline),
    ]) {
      final result = await CheckForUpdates(
        '1.4.1',
        'linux',
        () async => throw error,
      )();
      expect(result.status, status);
      expect(result.available, isNull);
    }
  });
}
