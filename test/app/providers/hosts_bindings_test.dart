import 'dart:io';

import 'package:dev_stack/app/providers/hosts_bindings.dart';
import 'package:dev_stack/features/hosts/application/hosts_managed_block.dart';
import 'package:dev_stack/features/hosts/data/hosts_file_adapter.dart';
import 'package:dev_stack/features/hosts/domain/hosts_document.dart';
import 'package:dev_stack/features/hosts/presentation/providers/hosts_controller.dart';
import 'package:dev_stack/features/hosts/presentation/providers/hosts_dependencies.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory temp;

  setUp(
    () => temp = Directory.systemTemp.createTempSync('hosts_binding_test_'),
  );
  tearDown(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  test('binds the document port and managed block over one adapter', () {
    final scope = ProviderContainer.test(overrides: hostsOverrides());
    addTearDown(scope.dispose);

    final port = scope.read(hostsDocumentPortProvider);
    expect(port, isA<HostsFileAdapter>());
    expect(scope.read(hostsControllerProvider).path, port.path);
    expect(scope.read(hostsManagedBlockProvider), isA<HostsManagedBlock>());
  });

  test(
    'the managed block reads leniently and writes the temp target',
    () async {
      final file = File(p.join(temp.path, 'hosts'))
        ..writeAsStringSync('# header\n127.0.0.1 localhost\n');
      final scope = ProviderContainer.test(
        overrides: hostsOverrides(
          adapter: HostsFileAdapter(
            hostsPathOverride: file.path,
            isLinuxOverride: true,
          ),
        ),
      );
      addTearDown(scope.dispose);

      final ok = await scope.read(hostsManagedBlockProvider).update([
        '127.0.0.1 app.test',
      ]);

      expect(ok, isTrue);
      final written = file.readAsStringSync();
      expect(written, contains('# header'));
      expect(written, contains('127.0.0.1 localhost'));
      expect(written, contains('127.0.0.1 app.test'));
      expect(written, contains('# [PONTA-START]'));
    },
  );

  test(
    'a missing file still updates a temp target from an empty block',
    () async {
      final file = File(p.join(temp.path, 'hosts'));
      final scope = ProviderContainer.test(
        overrides: hostsOverrides(
          adapter: HostsFileAdapter(
            hostsPathOverride: file.path,
            isLinuxOverride: true,
          ),
        ),
      );
      addTearDown(scope.dispose);

      expect(
        await scope.read(hostsManagedBlockProvider).update([
          '127.0.0.1 app.test',
        ]),
        isTrue,
      );
      expect(file.readAsStringSync(), contains('127.0.0.1 app.test'));
    },
  );

  test('the controller load surfaces the same error the page shows', () async {
    final file = File(p.join(temp.path, 'missing'));
    final scope = ProviderContainer.test(
      overrides: hostsOverrides(
        adapter: HostsFileAdapter(
          hostsPathOverride: file.path,
          isLinuxOverride: true,
        ),
      ),
    );
    addTearDown(scope.dispose);

    final result = await scope.read(hostsControllerProvider).load();

    expect(result, isA<HostsLoadFailed>());
    expect(
      (result as HostsLoadFailed).message,
      contains('File does not exist: ${file.path}'),
    );
  });
}
