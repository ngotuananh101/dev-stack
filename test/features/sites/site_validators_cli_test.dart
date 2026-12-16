import 'package:dev_stack/features/sites/domain/site_validators.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('validateSiteCliPort / validateSiteCliCommand', () {
    test('validateCliPort throws on null or out of range ports', () {
      expect(() => validateSiteCliPort(null), throwsArgumentError);
      expect(() => validateSiteCliPort(0), throwsArgumentError);
      expect(() => validateSiteCliPort(65536), throwsArgumentError);
      expect(() => validateSiteCliPort(-1), throwsArgumentError);
      expect(validateSiteCliPort(3000), 3000);
      expect(validateSiteCliPort(8080), 8080);
    });

    test('validateCliCommand throws on empty or invalid commands', () {
      expect(() => validateSiteCliCommand(''), throwsArgumentError);
      expect(() => validateSiteCliCommand('   '), throwsArgumentError);
      expect(validateSiteCliCommand('npm run dev'), 'npm run dev');
    });

    test('validateCliCommand trims surrounding whitespace', () {
      expect(validateSiteCliCommand('  npm start  '), 'npm start');
    });
  });
}
