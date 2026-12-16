import 'package:dev_stack/features/sites/domain/site_validators.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('validateSiteProxyTarget', () {
    test('accepts plain http(s) URLs', () {
      expect(
        validateSiteProxyTarget('http://localhost:3000'),
        'http://localhost:3000',
      );
      expect(
        validateSiteProxyTarget('https://api.example.com'),
        'https://api.example.com',
      );
      expect(
        validateSiteProxyTarget('http://127.0.0.1:8080'),
        'http://127.0.0.1:8080',
      );
    });

    test('rejects non-http schemes', () {
      expect(
        () => validateSiteProxyTarget('file:///etc/passwd'),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => validateSiteProxyTarget('javascript:alert(1)'),
        throwsA(isA<ArgumentError>()),
      );
    });

    test(
      'rejects characters that break nginx, Apache, or Caddy directives',
      () {
        expect(
          () => validateSiteProxyTarget(
            'http://evil.com/;\n} location /secret {',
          ),
          throwsA(isA<ArgumentError>()),
        );
        expect(
          () => validateSiteProxyTarget('http://evil.com/;bad'),
          throwsA(isA<ArgumentError>()),
        );
        expect(
          () => validateSiteProxyTarget('http://evil.com\nbad'),
          throwsA(isA<ArgumentError>()),
        );
      },
    );

    test('rejects empty or schemeless values', () {
      expect(
        () => validateSiteProxyTarget(''),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => validateSiteProxyTarget('localhost:3000'),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('rejects values with curly braces that could close a block', () {
      expect(
        () => validateSiteProxyTarget('http://evil.com/}'),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => validateSiteProxyTarget('http://evil.com/{'),
        throwsA(isA<ArgumentError>()),
      );
    });
  });
}
