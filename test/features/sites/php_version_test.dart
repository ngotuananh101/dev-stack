import 'package:dev_stack/features/sites/domain/site_validators.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('phpVersionFromAppId', () {
    test('formats a 2-digit version as X.Y', () {
      expect(phpVersionFromAppId('php82'), '8.2');
      expect(phpVersionFromAppId('php81'), '8.1');
      expect(phpVersionFromAppId('php74'), '7.4');
    });

    test('passes through an already-formatted X.Y version', () {
      expect(phpVersionFromAppId('php8.2'), '8.2');
    });

    test('handles versions with more than two digits', () {
      expect(phpVersionFromAppId('php821'), '8.2.1');
    });

    test('falls back to null when no digits are present', () {
      expect(phpVersionFromAppId('php'), isNull);
      expect(phpVersionFromAppId(''), isNull);
    });
  });
}
