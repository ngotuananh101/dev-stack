import 'dart:convert';

// Signed with a separate test key using Node's crypto.sign, like the CLI.
const testKey = 'ebVWLo/mVPlAeLES6KmLp5AfhTrmlb7X4OORC60ElmQ=';
const signature =
    '7zS8yuMMP2b/gU1h8xAYz+uoJjqnSIs+8rxaBFZnGkvYJ7O2loOMbSok+vAhBXO7jOaB/wGhKXXvEXBOPEXPAg==\n';
Map<String, dynamic> fixture() => {
  'schemaVersion': 1,
  'tag': 'v1.4.2',
  'version': '1.4.2',
  'buildNumber': 7,
  'channel': 'stable',
  'releaseNotes': 'Test release notes.',
  'assets': <Map<String, dynamic>>[
    {
      'name': 'dev-stack-linux-x64.AppImage',
      'platform': 'linux',
      'format': 'appimage',
      'size': 123,
      'sha256': 'a' * 64,
    },
    {
      'name': 'dev-stack-windows-x64.zip',
      'platform': 'windows',
      'format': 'zip',
      'size': 456,
      'sha256': 'b' * 64,
    },
  ],
};
final signedBytes = utf8.encode(
  '${const JsonEncoder.withIndent('  ').convert(fixture())}\n',
);
