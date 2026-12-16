import 'package:dev_stack/features/sites/domain/site_validators.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('validateSiteRootDir', () {
    test('accepts plain Windows paths', () {
      expect(
        validateSiteRootDir(r'C:\Projects\my-site'),
        r'C:\Projects\my-site',
      );
      expect(validateSiteRootDir('D:/web/site'), 'D:/web/site');
    });

    test('rejects a double-quote that would break out of the directive', () {
      expect(
        () => validateSiteRootDir(
          r'C:\x" \n location /secrets { alias /; \n #',
        ),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('rejects newlines and control characters', () {
      expect(
        () => validateSiteRootDir('C:\\x\nbad'),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => validateSiteRootDir('C:\\x\rbad'),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('rejects empty path', () {
      expect(() => validateSiteRootDir(''), throwsA(isA<ArgumentError>()));
    });

    test('rejects overlong path', () {
      expect(
        () => validateSiteRootDir('C:\\${'a' * 300}'),
        throwsA(isA<ArgumentError>()),
      );
    });
  });
}
