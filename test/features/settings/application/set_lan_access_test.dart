import 'package:dev_stack/features/settings/application/set_lan_access.dart';
import 'package:flutter_test/flutter_test.dart';

/// Records the stage order and lets each stage be made to throw.
void main() {
  late List<String> calls;
  late bool active;

  SetLanAccess workflow({Object? failAt}) => SetLanAccess(
    persist: (enabled) async {
      calls.add('persist:$enabled');
      if (failAt == 'persist') throw StateError('persist');
    },
    rewriteGlobalConfigs: () async {
      calls.add('global');
      if (failAt == 'global') throw StateError('global');
    },
    rewriteSiteConfigs: () async {
      calls.add('sites');
      if (failAt == 'sites') throw StateError('sites');
    },
    restartRunningWebservers: () async {
      calls.add('restart');
      if (failAt == 'restart') throw StateError('restart');
    },
  );

  setUp(() {
    calls = <String>[];
    active = true;
  });

  test(
    'persists, rewrites global, rewrites sites, then restarts once',
    () async {
      await workflow()(true, isActive: () => active);
      expect(calls, ['persist:true', 'global', 'sites', 'restart']);
    },
  );

  test('a disposed page skips every following stage', () async {
    active = false;
    await workflow()(true, isActive: () => active);
    expect(calls, ['persist:true']);
  });

  for (final boundary in ['global', 'sites']) {
    test(
      'disposal after the $boundary stage skips the remaining ones',
      () async {
        var checked = 0;
        final setLan = SetLanAccess(
          persist: (_) async => calls.add('persist'),
          rewriteGlobalConfigs: () async {
            calls.add('global');
            if (boundary == 'global') active = false;
          },
          rewriteSiteConfigs: () async {
            calls.add('sites');
            if (boundary == 'sites') active = false;
          },
          restartRunningWebservers: () async => calls.add('restart'),
        );
        await setLan(
          true,
          isActive: () {
            checked++;
            return active;
          },
        );
        // One check per completed stage.
        expect(checked, boundary == 'global' ? 2 : 3);
        expect(
          calls,
          boundary == 'global'
              ? ['persist', 'global']
              : ['persist', 'global', 'sites'],
        );
      },
    );
  }

  for (final stage in ['persist', 'global', 'sites', 'restart']) {
    test(
      'a throwing $stage stage aborts without restarting later ones',
      () async {
        await expectLater(
          workflow(failAt: stage)(true, isActive: () => true),
          throwsStateError,
        );
        expect(calls.contains('restart'), stage == 'restart');
      },
    );
  }
}
