import 'package:dev_stack/core/services/directory_picker.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

class _TestPicker extends FilePickerPlatform {
  _TestPicker(this.uri);

  final Uri? uri;
  String? title;
  String? startDirectory;

  @override
  Future<Uri?> pickDirectory({
    String? dialogTitle,
    String? initialDirectory,
    AndroidOptions androidOptions = const AndroidOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    title = dialogTitle;
    startDirectory = initialDirectory;
    return uri;
  }
}

void main() {
  setUp(() {
    final originalPicker = FilePickerPlatform.instance;
    addTearDown(() {
      FilePickerPlatform.instance = originalPicker;
      debugDefaultTargetPlatformOverride = null;
    });
  });

  test('returns a local path and preserves picker options', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    final picker = _TestPicker(Uri.directory('/home/user/Dev Stack#1'));
    FilePickerPlatform.instance = picker;

    expect(
      await pickLocalDirectory(
        dialogTitle: 'Select Base Directory',
        initialDirectory: '/home/user',
      ),
      '/home/user/Dev Stack#1',
    );
    expect(picker.title, 'Select Base Directory');
    expect(picker.startDirectory, '/home/user');
  });

  test('converts a Windows directory URI to a native path', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    FilePickerPlatform.instance = _TestPicker(
      Uri.directory(r'C:\Dev Stack', windows: true),
    );

    expect(await pickLocalDirectory(), r'C:\Dev Stack');
  });

  test('preserves the Windows drive root separator', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    FilePickerPlatform.instance = _TestPicker(
      Uri.directory(r'C:\', windows: true),
    );

    expect(await pickLocalDirectory(), r'C:\');
  });

  test('returns null when the picker is canceled', () async {
    FilePickerPlatform.instance = _TestPicker(null);

    expect(await pickLocalDirectory(), isNull);
  });
}
