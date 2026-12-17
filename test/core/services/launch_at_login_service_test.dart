import 'package:dev_stack/core/services/launch_at_login_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:launch_at_startup/launch_at_startup.dart';

class _TestRegistration extends Fake implements LaunchAtLogin {
  _TestRegistration({this.registered = false});

  bool registered;
  bool disposed = false;
  String? program;
  List<String>? launchArguments;

  @override
  bool setProgram(String executablePath, List<String> arguments) {
    program = executablePath;
    launchArguments = arguments;
    return true;
  }

  @override
  bool enable() {
    registered = true;
    return true;
  }

  @override
  bool disable() {
    registered = false;
    return true;
  }

  @override
  void dispose() => disposed = true;
}

void main() {
  const registrationId = 'dev_stack';
  const executable = '/opt/Dev Stack.AppImage';

  test('a first settings read never rewrites the OS registration', () {
    // After the storage cutover the fresh default is false; syncing it would
    // remove a registration the user enabled in an earlier version.
    expect(shouldSyncLaunchAtLogin(null, false), isFalse);
    expect(shouldSyncLaunchAtLogin(null, true), isFalse);
  });

  test('a user toggle still synchronizes the OS registration', () {
    expect(shouldSyncLaunchAtLogin(false, true), isTrue);
    expect(shouldSyncLaunchAtLogin(true, false), isTrue);
    expect(shouldSyncLaunchAtLogin(true, true), isFalse);
  });

  test('enables minimized startup under the existing registration name', () {
    final registration = _TestRegistration();
    syncLaunchAtLogin(
      enabled: true,
      registrationId: registrationId,
      executablePath: executable,
      create: (id, displayName) {
        expect(id, registrationId);
        expect(displayName, 'DevStack');
        return registration;
      },
    );

    expect(registration.registered, isTrue);
    expect(registration.program, executable);
    expect(registration.launchArguments, ['--minimized']);
    expect(registration.disposed, isTrue);
  });

  test('removes an existing registration when auto-start is disabled', () {
    final registration = _TestRegistration(registered: true);
    syncLaunchAtLogin(
      enabled: false,
      registrationId: registrationId,
      executablePath: executable,
      create: (_, _) => registration,
    );

    expect(registration.registered, isFalse);
    expect(registration.disposed, isTrue);
  });

  test('reports failure when no registration handle can be created', () {
    expect(
      () => syncLaunchAtLogin(
        enabled: true,
        registrationId: registrationId,
        executablePath: executable,
        create: (_, _) => null,
      ),
      throwsStateError,
    );
  });
}
