import 'package:flutter_test/flutter_test.dart';

import '../../tool/check_architecture.dart';

void main() {
  test('Redis UI can import its controller but not the CLI adapter', () {
    final edges = findForbiddenEdges({
      'lib/features/databases/presentation/widgets/redis_explorer.dart': "import '../providers/redis_controller.dart';\nimport '../../data/redis_cli.dart';",
    });
    expect(edges.map((edge) => edge.target), [
      'lib/features/databases/data/redis_cli.dart',
    ]);
    expect(newViolations(edges, edges, strictFeatures: {'databases'}), edges);
  });
  test(
    'Databases UI may use its runtime API but not private provider wiring',
    () {
      final edges = findForbiddenEdges({
        'lib/features/databases/presentation/databases_page.dart': "import 'providers/database_runtime.dart';\nimport 'providers/private.dart';",
      });
      expect(edges.map((edge) => edge.target), [
        'lib/features/databases/presentation/providers/private.dart',
      ]);
    },
  );
  test('Tunnels UI sees its controller and outcomes, not runtime or adapters', () {
    final edges = findForbiddenEdges({
      'lib/features/tunnels/presentation/tunnels_page.dart': '''
import 'providers/tunnels_controller.dart';
import '../domain/tunnel_update_result.dart';
import 'providers/tunnels_dependencies.dart';
import '../application/tunnel_runtime.dart';
import '../data/tunnel_downloader_service.dart';
import '../data/sqlite_tunnels_store.dart';
import '../../../core/database/app_database_provider.dart';
''',
    });
    expect(
      edges.map((edge) => edge.target),
      unorderedEquals([
        'lib/features/tunnels/presentation/providers/tunnels_dependencies.dart',
        'lib/features/tunnels/application/tunnel_runtime.dart',
        'lib/features/tunnels/data/tunnel_downloader_service.dart',
        'lib/features/tunnels/data/sqlite_tunnels_store.dart',
        'lib/core/database/app_database_provider.dart',
      ]),
    );
    expect(newViolations(edges, edges, strictFeatures: {'tunnels'}), edges);
  });

  group('Logs boundaries', () {
    test('allows UI controller and domain values, and composition wiring', () {
      expect(
        findForbiddenEdges({
          'lib/features/logs/presentation/logs_page.dart': '''
import 'providers/logs_controller.dart';
import 'package:dev_stack/features/logs/domain/log_sources.dart';
''',
          'lib/features/logs/presentation/providers/logs_controller.dart': '''
import 'logs_dependencies.dart';
''',
          'lib/app/providers/logs_bindings.dart': '''
import '../../features/logs/presentation/providers/logs_dependencies.dart';
import 'package:dev_stack/features/logs/data/local_log_files.dart';
import '../../core/config/app_config.dart';
''',
        }),
        isEmpty,
      );
    });

    test('rejects UI access to private wiring, Apps, and I/O', () {
      final edges = findForbiddenEdges({
        'lib/features/logs/presentation/logs_page.dart': '''
import 'providers/logs_dependencies.dart';
import '../../apps/data/apps_provider.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import '../data/local_log_files.dart';
import 'package:dev_stack/features/logs/application/log_flow.dart';
import 'dart:io';
import '../../../core/config/app_config.dart';
import 'package:dev_stack/app/providers/logs_bindings.dart';
''',
        'lib/features/logs/presentation/widgets/file_facade.dart': '''
export 'package:dev_stack/shared/utils/log_tail_reader.dart';
''',
      });
      expect(
        edges.map((edge) => edge.target),
        unorderedEquals([
          'lib/features/logs/presentation/providers/logs_dependencies.dart',
          'lib/features/apps/data/apps_provider.dart',
          'lib/features/apps/domain/app_model.dart',
          'lib/features/logs/data/local_log_files.dart',
          'lib/features/logs/application/log_flow.dart',
          'dart:io',
          'lib/core/config/app_config.dart',
          'lib/app/providers/logs_bindings.dart',
          'lib/shared/utils/log_tail_reader.dart',
        ]),
      );
      expect(newViolations(edges, edges, strictFeatures: {'logs'}), edges);
    });
  });

  group('System Diagnostics boundaries', () {
    test('allows the public dialog, its controller, and startup wiring', () {
      expect(
        findForbiddenEdges({
          'lib/features/settings/presentation/settings_page.dart': '''
import '../../system/presentation/widgets/system_info_modal.dart';
''',
          'lib/features/system/presentation/widgets/system_info_modal.dart': '''
import '../providers/system_info_controller.dart';
import '../system_info_report.dart';
''',
          'lib/features/system/presentation/providers/system_info_controller.dart':
              '''
import 'system_info_dependencies.dart';
''',
          'lib/app/providers/system_bindings.dart': '''
import '../../features/system/presentation/providers/system_info_dependencies.dart';
import '../../features/system/data/desktop_system_probe.dart';
import '../../core/database/app_database_provider.dart';
''',
        }),
        isEmpty,
      );
    });

    test('Settings cannot bypass the public dialog', () {
      final edges = findForbiddenEdges({
        'lib/features/settings/presentation/settings_page.dart': '''
import '../../system/presentation/providers/system_info_dependencies.dart';
import '../../system/presentation/providers/system_info_controller.dart';
import '../../system/presentation/system_info_report.dart';
import '../../system/data/desktop_system_probe.dart';
''',
        'lib/features/settings/presentation/widgets/system_info_modal.dart': '''
import '../../../system/data/system_info_provider.dart';
''',
      });
      expect(
        edges.map((edge) => edge.target),
        unorderedEquals([
          'lib/features/system/presentation/providers/system_info_dependencies.dart',
          'lib/features/system/presentation/providers/system_info_controller.dart',
          'lib/features/system/presentation/system_info_report.dart',
          'lib/features/system/data/desktop_system_probe.dart',
          'lib/features/system/data/system_info_provider.dart',
        ]),
      );
      expect(newViolations(edges, edges, strictFeatures: {'settings'}), edges);
    });

    test('Settings data and helpers cannot import System presentation', () {
      final edges = findForbiddenEdges({
        'lib/features/settings/data/settings_details.dart': '''
import '../../system/presentation/system_info_report.dart';
''',
        'lib/features/settings/helpers/settings_details.dart': '''
export '../../system/presentation/widgets/system_info_modal.dart';
''',
      });
      expect(
        edges.map((edge) => edge.target),
        unorderedEquals([
          'lib/features/system/presentation/system_info_report.dart',
          'lib/features/system/presentation/widgets/system_info_modal.dart',
        ]),
      );
    });

    test('System helpers cannot import database implementation', () {
      final edges = findForbiddenEdges({
        'lib/features/system/helpers/db_bridge.dart': '''
import 'package:dev_stack/core/database/app_database.dart';
import 'package:sqlite3/sqlite3.dart';
''',
      });
      expect(
        edges.map((edge) => edge.target),
        unorderedEquals([
          'lib/core/database/app_database.dart',
          'package:sqlite3/sqlite3.dart',
        ]),
      );
    });

    test('Diagnostics receives typed data instead of probing from UI', () {
      final edges = findForbiddenEdges({
        'lib/features/system/presentation/widgets/system_info_modal.dart': '''
import '../providers/system_info_dependencies.dart';
import '../../data/desktop_system_probe.dart';
import 'package:dev_stack/core/database/app_database_provider.dart';
import 'dart:io';
import 'dart:ffi';
import 'package:sqlite3/sqlite3.dart';
import 'package:package_info_plus/package_info_plus.dart';
''',
        'lib/features/system/presentation/providers/system_info_controller.dart':
            '''
export 'package:path_provider/path_provider.dart';
''',
        'lib/features/system/data/desktop_system_probe.dart': '''
import '../../../core/database/app_database.dart';
import 'package:sqlite3/sqlite3.dart';
''',
      });
      expect(
        edges.map((edge) => (edge.source.split('/').last, edge.target)),
        unorderedEquals([
          (
            'system_info_modal.dart',
            'lib/features/system/presentation/providers/system_info_dependencies.dart',
          ),
          (
            'system_info_modal.dart',
            'lib/features/system/data/desktop_system_probe.dart',
          ),
          (
            'system_info_modal.dart',
            'lib/core/database/app_database_provider.dart',
          ),
          ('system_info_modal.dart', 'dart:io'),
          ('system_info_modal.dart', 'dart:ffi'),
          ('system_info_modal.dart', 'package:sqlite3/sqlite3.dart'),
          (
            'system_info_modal.dart',
            'package:package_info_plus/package_info_plus.dart',
          ),
          (
            'system_info_controller.dart',
            'package:path_provider/path_provider.dart',
          ),
          ('desktop_system_probe.dart', 'lib/core/database/app_database.dart'),
          ('desktop_system_probe.dart', 'package:sqlite3/sqlite3.dart'),
        ]),
      );
      expect(newViolations(edges, edges, strictFeatures: {'system'}), edges);
    });
  });

  group('findForbiddenEdges', () {
    test('rejects Flutter and dart:io imports from domain', () {
      final edges = findForbiddenEdges({
        'lib/features/example/domain/value.dart': '''
import 'package:flutter/widgets.dart';
import 'dart:io';
''',
      });

      expect(edges, hasLength(2));
      expect(
        edges,
        containsAll(const [
          ArchitectureEdge(
            source: 'lib/features/example/domain/value.dart',
            target: 'package:flutter/widgets.dart',
            rule: 'inner-to-outer',
          ),
          ArchitectureEdge(
            source: 'lib/features/example/domain/value.dart',
            target: 'dart:io',
            rule: 'inner-to-outer',
          ),
        ]),
      );
    });

    test('rejects presentation exports and conditional data imports', () {
      final edges = findForbiddenEdges({
        'lib/features/example/presentation/page.dart': '''
export '../data/store.dart';
import 'stub.dart'
    if (dart.library.io) 'package:dev_stack/features/example/data/other.dart';
import 'package:dev_stack/features/example/data/store.dart';
// import '../data/line_comment.dart';
/* export '../data/block_comment.dart'; */
const directive = "import '../data/string_literal.dart';";
const other = 'export "../data/other_string_literal.dart";';
''',
      });

      expect(edges.map((edge) => edge.target).toSet(), {
        'lib/features/example/data/store.dart',
        'lib/features/example/data/other.dart',
      });
      expect(edges, hasLength(2));
      expect(
        edges.every((edge) => edge.rule == 'presentation-to-implementation'),
        isTrue,
      );
    });

    test('conditional comparison strings are not URI targets', () {
      final edges = findForbiddenEdges({
        'lib/features/example/domain/value.dart': '''
import 'stub.dart'
    if (dart.library.io == 'dart:io') 'package:dev_stack/features/example/data/io.dart'
    if (dart.library.js_interop == "dart:js_interop") 'package:dev_stack/features/example/data/web.dart';
''',
      });

      expect(edges.map((edge) => edge.target).toSet(), {
        'lib/features/example/data/io.dart',
        'lib/features/example/data/web.dart',
      });
      expect(edges, hasLength(2));
    });

    test('decodes escaped and adjacent URI literals like the Dart parser', () {
      final edges = findForbiddenEdges({
        'lib/features/example/domain/value.dart': r'''
import 'package:flutter/widgets.dart';
import 'pack\x61ge:flutter/material.dart';
import 'pack' 'age:flutter/cupertino.dart';
''',
      });

      expect(edges.map((edge) => edge.target).toSet(), {
        'package:flutter/widgets.dart',
        'package:flutter/material.dart',
        'package:flutter/cupertino.dart',
      });
      expect(edges.every((edge) => edge.rule == 'inner-to-outer'), isTrue);
    });

    test('allows presentation application/domain and composition imports', () {
      final edges = findForbiddenEdges({
        'lib/features/example/presentation/provider.dart': '''
import '../application/load_value.dart';
import 'package:dev_stack/features/other/domain/value.dart';
''',
        'lib/app/providers/app_bindings.dart': '''
import 'package:dev_stack/features/example/data/store.dart';
import 'package:dev_stack/app/application/sync.dart';
''',
      });

      expect(edges, isEmpty);
    });

    test(
      'exact lib/main.dart mirrors composition but other main.dart does not',
      () {
        final edges = findForbiddenEdges({
          'lib/main.dart': '''
import 'package:dev_stack/features/example/data/store.dart';
''',
          'lib/app/main.dart': '''
import 'package:dev_stack/features/example/data/store.dart';
''',
        });

        expect(edges, [
          const ArchitectureEdge(
            source: 'lib/app/main.dart',
            target: 'lib/features/example/data/store.dart',
            rule: 'inner-to-outer',
          ),
        ]);
      },
    );

    test('rejects inward imports into app and main from every layer', () {
      final edges = findForbiddenEdges({
        'lib/features/example/presentation/page.dart': '''
import 'package:dev_stack/app/application/sync.dart';
import 'package:dev_stack/main.dart';
''',
        'lib/features/example/data/store.dart': '''
import 'package:dev_stack/app/providers/app_bindings.dart';
''',
        'lib/core/services/bootstrap.dart': '''
import 'package:dev_stack/app/application/sync.dart';
''',
      });

      expect(
        edges,
        containsAll(const [
          ArchitectureEdge(
            source: 'lib/features/example/presentation/page.dart',
            target: 'lib/app/application/sync.dart',
            rule: 'presentation-to-implementation',
          ),
          ArchitectureEdge(
            source: 'lib/features/example/presentation/page.dart',
            target: 'lib/main.dart',
            rule: 'presentation-to-implementation',
          ),
          ArchitectureEdge(
            source: 'lib/features/example/data/store.dart',
            target: 'lib/app/providers/app_bindings.dart',
            rule: 'presentation-to-implementation',
          ),
          ArchitectureEdge(
            source: 'lib/core/services/bootstrap.dart',
            target: 'lib/app/application/sync.dart',
            rule: 'shared-to-feature',
          ),
        ]),
      );
      expect(edges, hasLength(4));
    });

    test('domain cannot import its own application layer', () {
      final edges = findForbiddenEdges({
        'lib/features/example/domain/value.dart': '''
import '../application/load_value.dart';
''',
      });

      expect(edges, [
        const ArchitectureEdge(
          source: 'lib/features/example/domain/value.dart',
          target: 'lib/features/example/application/load_value.dart',
          rule: 'inner-to-outer',
        ),
      ]);
    });

    test('pure packages are allowlisted and unknown packages fail closed', () {
      final edges = findForbiddenEdges({
        'lib/features/example/domain/value.dart': '''
import 'package:intl/intl.dart';
import 'package:path/path.dart';
import 'package:collection/collection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:unreviewed/utility.dart';
''',
      });

      expect(edges.map((edge) => edge.target).toSet(), {
        'package:flutter_riverpod/flutter_riverpod.dart',
        'package:unreviewed/utility.dart',
      });
      expect(edges, hasLength(2));
    });

    test('only exact reviewed local helpers are pure', () {
      final edges = findForbiddenEdges({
        'lib/features/example/domain/value.dart': '''
import 'package:dev_stack/core/config/webserver_bind_policy.dart';
import 'package:dev_stack/core/config/nginx_config_builder.dart';
import 'package:dev_stack/core/services/background_process.dart';
''',
      });

      expect(edges, [
        const ArchitectureEdge(
          source: 'lib/features/example/domain/value.dart',
          target: 'lib/core/services/background_process.dart',
          rule: 'inner-to-outer',
        ),
      ]);
    });

    test('the neutral batch helpers are the only reviewed batch imports', () {
      final edges = findForbiddenEdges({
        // Permitted: the application workflow and its runner use the reviewed
        // neutral batch contract and the bounded runner.
        'lib/features/example/application/workflow.dart': '''
import 'package:dev_stack/shared/utils/batch_models.dart';
import 'package:dev_stack/shared/utils/bounded_runner.dart';
''',
        // Rejected: the neutral helpers may not reach into a feature.
        'lib/shared/utils/batch_models.dart': '''
import 'package:dev_stack/features/example/domain/input.dart';
''',
        'lib/shared/utils/bounded_runner.dart': '''
import 'package:dev_stack/features/example/domain/batch_models.dart';
''',
      });

      expect(
        edges,
        containsAll(const [
          ArchitectureEdge(
            source: 'lib/shared/utils/batch_models.dart',
            target: 'lib/features/example/domain/input.dart',
            rule: 'shared-to-feature',
          ),
          ArchitectureEdge(
            source: 'lib/shared/utils/bounded_runner.dart',
            target: 'lib/features/example/domain/batch_models.dart',
            rule: 'shared-to-feature',
          ),
        ]),
      );
      expect(edges, hasLength(2));
    });

    test('a self-declared pure marker cannot bypass an unreviewed file', () {
      final edges = findForbiddenEdges({
        'lib/features/example/domain/value.dart': '''
import 'package:dev_stack/features/example/presentation/marked_widget.dart';
''',
        'lib/features/example/presentation/marked_widget.dart': '''
// architecture:pure-utility
import 'package:flutter/widgets.dart';

class MarkedWidget extends StatelessWidget {
  const MarkedWidget({super.key});

  @override
  Widget build(BuildContext context) => const SizedBox();
}
''',
      });

      expect(edges, [
        const ArchitectureEdge(
          source: 'lib/features/example/domain/value.dart',
          target: 'lib/features/example/presentation/marked_widget.dart',
          rule: 'inner-to-outer',
        ),
      ]);
    });

    test('reviewed pure helpers must stay free of Flutter and I/O', () {
      final edges = findForbiddenEdges({
        'lib/core/config/webserver_bind_policy.dart': '''
import 'package:flutter/widgets.dart';
import 'dart:io';
import 'nginx_config_builder.dart';
''',
        'lib/core/config/nginx_config_builder.dart': '''
import 'webserver_bind_policy.dart';
''',
      });

      // Importing another reviewed pure helper is allowed; Flutter and I/O are
      // not.
      expect(edges, hasLength(2));
      expect(
        edges.map((edge) => edge.target).toSet(),
        containsAll(['package:flutter/widgets.dart', 'dart:io']),
      );
      expect(edges.every((edge) => edge.rule == 'inner-to-outer'), isTrue);
    });

    test('app application follows application rules, not composition', () {
      final edges = findForbiddenEdges({
        'lib/app/application/sync.dart': '''
import 'package:dev_stack/features/example/data/store.dart';
''',
      });

      expect(edges, [
        const ArchitectureEdge(
          source: 'lib/app/application/sync.dart',
          target: 'lib/features/example/data/store.dart',
          rule: 'inner-to-outer',
        ),
      ]);
    });

    test('allows public dialogs and neutral pagination across features', () {
      final edges = findForbiddenEdges({
        'lib/features/sites/presentation/widgets/site_tunnel_dialog.dart': '''
import 'package:dev_stack/features/tunnels/presentation/widgets/create_tunnel_modal.dart';
import 'package:dev_stack/features/tunnels/presentation/widgets/tunnel_qr_modal.dart';
''',
        'lib/features/databases/presentation/databases_page.dart': '''
import '../../../shared/widgets/compact_pagination.dart';
''',
      });

      expect(edges, isEmpty);
    });

    test('rejects private cross-feature widgets, even through a re-export', () {
      final edges = findForbiddenEdges({
        'lib/features/databases/presentation/databases_page.dart': '''
import '../../apps/presentation/widgets/compact_pagination.dart';
''',
        'lib/features/sites/presentation/widgets/site_tunnel_dialog.dart': '''
export 'package:dev_stack/features/tunnels/presentation/widgets/tunnel_table.dart';
''',
        'lib/features/sites/data/dialog_bridge.dart': '''
import 'package:dev_stack/features/tunnels/presentation/widgets/tunnel_qr_modal.dart';
''',
      });

      expect(
        edges.map((edge) => edge.target),
        unorderedEquals([
          'lib/features/apps/presentation/widgets/compact_pagination.dart',
          'lib/features/tunnels/presentation/widgets/tunnel_table.dart',
          'lib/features/tunnels/presentation/widgets/tunnel_qr_modal.dart',
        ]),
      );
      expect(
        edges.every((edge) => edge.rule == 'cross-feature-private'),
        isTrue,
      );
    });

    test('keeps runtime adapters free of Riverpod and owner lookups', () {
      final edges = findForbiddenEdges({
        'lib/core/services/path_service.dart': '''
import 'package:riverpod_annotation/riverpod_annotation.dart';
''',
        'lib/core/services/ssl_service.dart': '''
import 'package:flutter_riverpod/flutter_riverpod.dart';
''',
        'lib/features/apps/data/app_installer_service.dart': '''
import 'package:riverpod/riverpod.dart';
import 'apps_provider.dart';
import '../../../core/services/path_service.dart';
import '../../../core/services/ssl_service.dart';
''',
        'lib/features/settings/presentation/providers/settings_controller.dart':
            '''
import '../../../../core/services/ssl_service.dart';
import '../../../../core/services/ssl_bindings.dart';
import '../../../../core/services/ssl_preference.dart';
''',
        'lib/app/providers/apps_bindings.dart': '''
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../features/apps/data/apps_provider.dart';
''',
      });

      expect(
        edges.map((edge) => edge.target),
        unorderedEquals([
          'package:riverpod_annotation/riverpod_annotation.dart',
          'package:flutter_riverpod/flutter_riverpod.dart',
          'package:riverpod/riverpod.dart',
          'lib/features/apps/data/apps_provider.dart',
          'lib/core/services/ssl_service.dart',
          'lib/core/services/ssl_bindings.dart',
        ]),
      );
      expect(edges.every((edge) => edge.rule == 'provider-boundary'), isTrue);
    });

    test('rejects cross-feature data and core feature imports', () {
      final edges = findForbiddenEdges({
        'lib/features/example/data/store.dart': '''
import 'package:dev_stack/features/other/data/other_store.dart';
''',
        'lib/core/services/bootstrap.dart': '''
import 'package:dev_stack/features/example/data/store.dart';
''',
      });

      expect(
        edges,
        containsAll(const [
          ArchitectureEdge(
            source: 'lib/features/example/data/store.dart',
            target: 'lib/features/other/data/other_store.dart',
            rule: 'cross-feature-private',
          ),
          ArchitectureEdge(
            source: 'lib/core/services/bootstrap.dart',
            target: 'lib/features/example/data/store.dart',
            rule: 'shared-to-feature',
          ),
        ]),
      );
      expect(edges, hasLength(2));
    });

    test('permits dependency slots only in wiring and the entry point', () {
      const slot =
          'lib/features/cron/presentation/providers/cron_dependencies.dart';
      final edges = findForbiddenEdges({
        // Permitted: the feature's own wiring, app composition, and the
        // entry point.
        'lib/features/cron/presentation/providers/cron_controller.dart': '''
import 'cron_dependencies.dart';
''',
        'lib/app/providers/cron_bindings.dart': '''
import 'package:dev_stack/features/cron/presentation/providers/cron_dependencies.dart';
''',
        'lib/main.dart': '''
import 'features/cron/presentation/providers/cron_dependencies.dart';
''',
        'lib/app/providers/desktop_bindings.dart': '''
import 'package:dev_stack/features/cron/presentation/providers/cron_dependencies.dart';
''',
        // Rejected: the window adapter is core, so composition reads the
        // slots on its behalf; it no longer has a lifecycle exemption.
        'lib/core/services/window_service.dart': '''
import 'package:dev_stack/features/cron/presentation/providers/cron_dependencies.dart';
''',
        // Rejected: pages and widgets go through the controller module.
        'lib/features/cron/presentation/cron_page.dart': '''
import 'package:dev_stack/features/cron/presentation/providers/cron_dependencies.dart';
''',
        'lib/features/cron/presentation/widgets/cron_form_modal.dart': '''
import 'package:dev_stack/features/cron/presentation/providers/cron_dependencies.dart';
''',
        // Rejected: a widget may not reach the slots through either a
        // relative or a package import.
        'lib/features/cron/presentation/widgets/run_history_modal.dart': '''
import '../../../cron/presentation/providers/cron_dependencies.dart';
''',
        // Rejected: a different lifecycle file is not an allowed site.
        'lib/core/services/other_service.dart': '''
import 'package:dev_stack/features/cron/presentation/providers/cron_dependencies.dart';
''',
        // Rejected: a different feature may not read the slots either.
        'lib/features/sites/presentation/sites_page.dart': '''
import 'package:dev_stack/features/cron/presentation/providers/cron_dependencies.dart';
''',
      });

      expect(edges, hasLength(6));
      expect(edges.map((edge) => edge.source).toSet(), {
        'lib/features/cron/presentation/cron_page.dart',
        'lib/features/cron/presentation/widgets/cron_form_modal.dart',
        'lib/features/cron/presentation/widgets/run_history_modal.dart',
        'lib/core/services/window_service.dart',
        'lib/core/services/other_service.dart',
        'lib/features/sites/presentation/sites_page.dart',
      });
      expect(
        edges.every(
          (edge) =>
              edge.target == slot &&
              (edge.rule == 'presentation-provider-boundary' ||
                  edge.rule == 'provider-boundary'),
        ),
        isTrue,
      );
    });

    test('permits only the exact controller module for presentation', () {
      final edges = findForbiddenEdges({
        // Permitted: the exact reviewed controller module, imported by the
        // owning feature's page and widget, and by provider wiring.
        'lib/features/cron/presentation/cron_page.dart': '''
import 'providers/cron_controller.dart';
''',
        'lib/features/cron/presentation/widgets/cron_form_modal.dart': '''
import '../providers/cron_controller.dart';
''',
        'lib/features/cron/presentation/widgets/run_history_modal.dart': '''
import 'package:dev_stack/features/cron/presentation/providers/cron_controller.dart';
''',
        'lib/features/cron/presentation/providers/cron_dependencies.dart': '''
import 'cron_controller.dart';
''',
        // Permitted: the Hosts page goes through its reviewed controller
        // module and never the dependency slots.
        'lib/features/hosts/presentation/hosts_page.dart': '''
import 'providers/hosts_controller.dart';
''',
      });

      expect(edges, isEmpty);
    });

    test('Supervisor widgets see the controller but not its dependencies', () {
      const source =
          'lib/features/supervisor/presentation/supervisor_page.dart';
      final edges = findForbiddenEdges({
        source: """
import 'providers/supervisor_controller.dart';
import 'providers/supervisor_dependencies.dart';
import '../application/supervisor_manager.dart';
import '../data/supervisor_process_adapter.dart';
""",
      });
      expect(
        edges.map((edge) => edge.target),
        unorderedEquals([
          'lib/features/supervisor/presentation/providers/supervisor_dependencies.dart',
          'lib/features/supervisor/application/supervisor_manager.dart',
          'lib/features/supervisor/data/supervisor_process_adapter.dart',
        ]),
      );
    });

    test('rejects a sibling provider helper from pages and widgets', () {
      final edges = findForbiddenEdges({
        'lib/features/cron/presentation/cron_page.dart': '''
import 'providers/cron_controller.dart';
import 'providers/cron_helpers.dart';
''',
        'lib/features/cron/presentation/widgets/cron_form_modal.dart': '''
import '../providers/cron_formatting.dart';
''',
        // Rejected: the Hosts dependency slots are wiring, not presentation
        // API, even for the owning feature's page.
        'lib/features/hosts/presentation/hosts_page.dart': '''
import 'providers/hosts_controller.dart';
import 'providers/hosts_dependencies.dart';
''',
      });

      expect(edges, hasLength(3));
      expect(edges.map((edge) => edge.target).toSet(), {
        'lib/features/cron/presentation/providers/cron_helpers.dart',
        'lib/features/cron/presentation/providers/cron_formatting.dart',
        'lib/features/hosts/presentation/providers/hosts_dependencies.dart',
      });
      expect(
        edges.every((edge) => edge.rule == 'presentation-provider-boundary'),
        isTrue,
      );
    });

    test('non-slot modules do not trigger the slot rule', () {
      final edges = findForbiddenEdges({
        'lib/features/cron/presentation/cron_page.dart': '''
import 'package:dev_stack/features/cron/domain/cron_job.dart';
import 'providers/cron_controller.dart';
''',
      });

      expect(edges, isEmpty);
    });

    test('slot imports are owned by the slot rule before the layer rules', () {
      // The slot policy decides reviewed sites on its own, so an otherwise
      // shared-to-feature source stays clean, while a core file is reported
      // once, under the slot rule, and its feature import separately.
      final edges = findForbiddenEdges({
        'lib/app/providers/desktop_bindings.dart': '''
import 'package:dev_stack/features/cron/presentation/providers/cron_dependencies.dart';
''',
        'lib/core/services/path_service.dart': '''
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:dev_stack/features/cron/presentation/providers/cron_dependencies.dart';
''',
      });

      expect(edges, hasLength(2));
      expect(
        edges,
        containsAll(const [
          ArchitectureEdge(
            source: 'lib/core/services/path_service.dart',
            target: 'lib/features/apps/domain/app_model.dart',
            rule: 'shared-to-feature',
          ),
          ArchitectureEdge(
            source: 'lib/core/services/path_service.dart',
            target: 'lib/features/cron/presentation/providers/cron_dependencies.dart',
            rule: 'provider-boundary',
          ),
        ]),
      );
    });

    test('rejects Cron UI imports of the application layer', () {
      final edges = findForbiddenEdges({
        'lib/features/cron/presentation/cron_page.dart': '''
import '../application/cron_scheduler.dart';
''',
        'lib/features/cron/presentation/widgets/cron_form_modal.dart': '''
import 'package:dev_stack/features/cron/application/cron_scheduler.dart';
''',
      });

      expect(
        edges,
        containsAll(const [
          ArchitectureEdge(
            source: 'lib/features/cron/presentation/cron_page.dart',
            target: 'lib/features/cron/application/cron_scheduler.dart',
            rule: 'cron-presentation-boundary',
          ),
          ArchitectureEdge(
            source:
                'lib/features/cron/presentation/widgets/cron_form_modal.dart',
            target: 'lib/features/cron/application/cron_scheduler.dart',
            rule: 'cron-presentation-boundary',
          ),
        ]),
      );
      expect(edges, hasLength(2));
    });

    test('rejects Cron UI imports of core database internals', () {
      final edges = findForbiddenEdges({
        'lib/features/cron/presentation/cron_page.dart': '''
import '../../../core/database/app_database_provider.dart';
''',
        'lib/features/cron/presentation/widgets/run_history_modal.dart': '''
import 'package:dev_stack/core/database/app_database_provider.dart';
''',
      });

      expect(
        edges,
        containsAll(const [
          ArchitectureEdge(
            source: 'lib/features/cron/presentation/cron_page.dart',
            target: 'lib/core/database/app_database_provider.dart',
            rule: 'cron-presentation-boundary',
          ),
          ArchitectureEdge(
            source:
                'lib/features/cron/presentation/widgets/run_history_modal.dart',
            target: 'lib/core/database/app_database_provider.dart',
            rule: 'cron-presentation-boundary',
          ),
        ]),
      );
      expect(edges, hasLength(2));
    });

    test('permits the controller, domain values and reviewed UI adapters', () {
      final edges = findForbiddenEdges({
        'lib/features/cron/presentation/cron_page.dart': '''
import 'providers/cron_controller.dart';
import '../domain/cron_job.dart';
''',
        'lib/features/cron/presentation/widgets/cron_form_modal.dart': '''
import 'package:dev_stack/features/cron/presentation/providers/cron_controller.dart';
import 'package:dev_stack/core/services/directory_picker.dart';
''',
        // Provider wiring is not UI: it may import the application layer and
        // the controller module.
        'lib/features/cron/presentation/providers/cron_controller.dart': '''
import '../../application/cron_scheduler.dart';
''',
      });

      expect(edges, isEmpty);
    });
  });

  group('newViolations', () {
    const legacy = ArchitectureEdge(
      source: 'lib/features/example/presentation/page.dart',
      target: 'lib/features/example/data/store.dart',
      rule: 'presentation-to-implementation',
    );

    test('excuses exact baseline triples outside strict features', () {
      expect(
        newViolations([legacy], [legacy], strictFeatures: const {}),
        isEmpty,
      );
    });

    test('rejects a changed target', () {
      const changed = ArchitectureEdge(
        source: 'lib/features/example/presentation/page.dart',
        target: 'lib/features/example/data/other_store.dart',
        rule: 'presentation-to-implementation',
      );

      expect(newViolations([changed], [legacy], strictFeatures: const {}), [
        changed,
      ]);
    });

    test('does not excuse baseline triples inside strict features', () {
      expect(
        newViolations([legacy], [legacy], strictFeatures: const {'example'}),
        [legacy],
      );
    });
  });

  group('ArchitectureBaseline', () {
    test('rejects wildcard entries', () {
      expect(
        () => ArchitectureBaseline.fromJson({
          'strictFeatures': <String>[],
          'edges': [
            {
              'source': 'lib/features/*/presentation/**',
              'target': 'lib/features/*/data/**',
              'rule': 'presentation-to-implementation',
              'owner': 'example',
              'phase': '1',
            },
          ],
        }),
        throwsFormatException,
      );
    });

    test('reads strict features and exact edge triples', () {
      final baseline = ArchitectureBaseline.fromJson({
        'strictFeatures': ['cron'],
        'edges': [
          {
            'source': 'lib/features/example/domain/value.dart',
            'target': 'package:flutter/widgets.dart',
            'rule': 'inner-to-outer',
            'owner': 'example',
            'phase': '2',
          },
        ],
      });

      expect(baseline.strictFeatures, {'cron'});
      expect(baseline.edges, hasLength(1));
      expect(
        baseline.edges.single.source,
        'lib/features/example/domain/value.dart',
      );
      expect(baseline.edges.single.rule, 'inner-to-outer');
    });
  });
}
