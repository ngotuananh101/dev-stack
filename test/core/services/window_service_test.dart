import 'package:dev_stack/core/services/window_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const services = [
    WindowServiceEntry(
      appId: 'running',
      name: 'Running',
      isInstalled: true,
      isService: true,
    ),
    WindowServiceEntry(
      appId: 'stopped',
      name: 'Stopped',
      isInstalled: true,
      isService: true,
    ),
    WindowServiceEntry(
      appId: 'not-installed',
      name: 'Not installed',
      isInstalled: false,
      isService: true,
    ),
    WindowServiceEntry(
      appId: 'not-a-service',
      name: 'Not a service',
      isInstalled: true,
      isService: false,
    ),
  ];

  test('lists only installed services that are running', () {
    final entries = runningServiceEntries(
      services,
      (appId) => appId == 'running' || appId == 'not-installed',
    );

    expect(entries.map((entry) => entry.appId), ['running']);
  });

  test('reads the runtime at build time, not when the list was published', () {
    // The menu update is debounced: the source list is the one the update was
    // published with, but which services are running is answered now.
    var running = <String>{};
    final entries = runningServiceEntries(services, running.contains);
    expect(entries, isEmpty);

    running = {'stopped'};
    expect(
      runningServiceEntries(services, running.contains).map((e) => e.appId),
      ['stopped'],
    );
  });

  test('does not consult the runtime for apps it would not list', () {
    final asked = <String>[];
    runningServiceEntries(services, (appId) {
      asked.add(appId);
      return true;
    });

    expect(asked, ['running', 'stopped']);
  });
}
