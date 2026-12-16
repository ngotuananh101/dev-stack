import 'package:dev_stack/features/sites/domain/site_validators.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('validateSiteDomain', () {
    test('accepts a well-formed domain', () {
      expect(validateSiteDomain('example.test'), 'example.test');
      expect(validateSiteDomain('my-site.local'), 'my-site.local');
      expect(validateSiteDomain('a.b.c'), 'a.b.c');
    });

    test('rejects empty and overlong', () {
      expect(() => validateSiteDomain(''), throwsArgumentError);
      expect(() => validateSiteDomain('a' * 260), throwsArgumentError);
    });

    test('rejects path-traversal and separator characters', () {
      expect(() => validateSiteDomain('../etc'), throwsArgumentError);
      expect(() => validateSiteDomain('a/b'), throwsArgumentError);
      expect(() => validateSiteDomain('a\\b'), throwsArgumentError);
    });

    test('rejects domains with dots-only or leading/trailing dash', () {
      expect(() => validateSiteDomain('..'), throwsArgumentError);
      expect(() => validateSiteDomain('-bad'), throwsArgumentError);
      expect(() => validateSiteDomain('bad-'), throwsArgumentError);
    });
  });
}
