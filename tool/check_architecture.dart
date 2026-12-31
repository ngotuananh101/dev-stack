import 'dart:convert';
import 'dart:io';

/// One forbidden dependency edge: [source] imports or re-exports [target].
///
/// Identity is exactly the `(source, target, rule)` triple. Optional [owner]
/// and [phase] metadata are carried by baseline records only and never take
/// part in equality.
class ArchitectureEdge implements Comparable<ArchitectureEdge> {
  const ArchitectureEdge({
    required this.source,
    required this.target,
    required this.rule,
    this.owner,
    this.phase,
  });

  /// Repo-relative path of the authored file that contains the directive.
  final String source;

  /// Normalized target: a `lib/...` path, a `package:...` URI, or `dart:...`.
  final String target;

  /// Policy name, one of [architectureRules].
  final String rule;

  /// Feature or capability that owns removal of a legacy edge.
  final String? owner;

  /// Rollout phase from the approved design that removes a legacy edge.
  final String? phase;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ArchitectureEdge &&
          other.source == source &&
          other.target == target &&
          other.rule == rule;

  @override
  int get hashCode => Object.hash(source, target, rule);

  @override
  int compareTo(ArchitectureEdge other) {
    final bySource = source.compareTo(other.source);
    if (bySource != 0) return bySource;
    final byTarget = target.compareTo(other.target);
    if (byTarget != 0) return byTarget;
    return rule.compareTo(other.rule);
  }

  @override
  String toString() => '$source -> $target [$rule]';
}

/// The rules enforced by the checker.
const Set<String> architectureRules = {
  'inner-to-outer',
  'presentation-to-implementation',
  'cross-feature-private',
  'shared-to-feature',
  'provider-boundary',
  'presentation-provider-boundary',
  'cron-presentation-boundary',
};

/// Reads forbidden edges from authored Dart sources.
///
/// [sources] maps repo-relative `lib/...` paths to their source text. Generated
/// files and paths outside `lib/` are ignored. Returns unique edges sorted by
/// source, target, then rule.
List<ArchitectureEdge> findForbiddenEdges(Map<String, String> sources) {
  final edges = <ArchitectureEdge>{};
  for (final entry in sources.entries) {
    final source = _normalizePath(entry.key);
    if (!source.startsWith('lib/') || !source.endsWith('.dart')) continue;
    if (source.endsWith('.g.dart') || source.endsWith('.freezed.dart')) {
      continue;
    }

    for (final uri in _DirectiveScanner(entry.value).scan()) {
      final target = _normalizeTarget(source, uri);
      if (target == null || target == source) continue;
      final cronUiRule = _cronPresentationBoundaryRuleFor(source, target);
      if (cronUiRule != null) {
        edges.add(
          ArchitectureEdge(source: source, target: target, rule: cronUiRule),
        );
        continue;
      }
      final slotRule = _providerBoundaryRuleFor(source, target);
      if (slotRule != null) {
        edges.add(
          ArchitectureEdge(source: source, target: target, rule: slotRule),
        );
        continue;
      }
      // Provider modules are decided entirely by their own policy: a reviewed
      // reader is allowed without the layer rules applying again.
      if (_dependencySlots.containsKey(target) ||
          _presentationControllerModules.containsKey(target)) {
        continue;
      }
      final rule = _ruleFor(source, target);
      if (rule != null) {
        edges.add(ArchitectureEdge(source: source, target: target, rule: rule));
        continue;
      }
      // Reviewed pure helpers are held to the same purity restrictions as the
      // inner layers that import them.
      if (_pureLocalAllowlist.contains(source) &&
          !_isPureHelperTarget(target)) {
        edges.add(
          ArchitectureEdge(
            source: source,
            target: target,
            rule: 'inner-to-outer',
          ),
        );
      }
    }
  }
  return edges.toList()..sort();
}

/// Returns observed edges that are not excused by the exact [baseline].
///
/// Only an identical `(source, target, rule)` triple is accepted. Sources that
/// live in a strict feature are never excused, even when a baseline record
/// still carries the same triple.
List<ArchitectureEdge> newViolations(
  List<ArchitectureEdge> observed,
  List<ArchitectureEdge> baseline, {
  required Set<String> strictFeatures,
}) {
  final baselineTriples = baseline.toSet();
  final violations = <ArchitectureEdge>{};
  for (final edge in observed) {
    if (_isStrictSource(edge.source, strictFeatures)) {
      violations.add(edge);
      continue;
    }
    if (!baselineTriples.contains(edge)) violations.add(edge);
  }
  return violations.toList()..sort();
}

/// A parsed `tool/architecture_legacy_edges.json` inventory.
class ArchitectureBaseline {
  ArchitectureBaseline({
    required Set<String> strictFeatures,
    required List<ArchitectureEdge> edges,
  }) : strictFeatures = Set.unmodifiable(strictFeatures),
       edges = List.unmodifiable(edges);

  /// Feature names whose remaining edges are always failures.
  final Set<String> strictFeatures;

  /// Exact legacy edges, with owner and phase metadata.
  final List<ArchitectureEdge> edges;

  /// Parses and validates the JSON inventory.
  ///
  /// Wildcard entries are rejected: every legacy edge must name one exact
  /// source, target, and rule. The first three record keys decide equality.
  factory ArchitectureBaseline.fromJson(Object? json) {
    if (json is! Map<String, dynamic>) {
      throw const FormatException('Baseline must be a JSON object.');
    }
    final strictJson = json['strictFeatures'];
    if (strictJson is! List) {
      throw const FormatException('Baseline strictFeatures must be a list.');
    }
    final strictFeatures = <String>{};
    for (final value in strictJson) {
      if (value is! String || value.trim().isEmpty) {
        throw const FormatException(
          'Baseline strictFeatures entries must be non-empty strings.',
        );
      }
      _rejectWildcard(value, 'strict feature');
      strictFeatures.add(value);
    }

    final edgesJson = json['edges'];
    if (edgesJson is! List) {
      throw const FormatException('Baseline edges must be a list.');
    }
    final edges = <ArchitectureEdge>[];
    final seen = <ArchitectureEdge>{};
    for (final value in edgesJson) {
      if (value is! Map<String, dynamic>) {
        throw const FormatException('Baseline edge must be a JSON object.');
      }
      final edge = ArchitectureEdge(
        source: _requiredString(value, 'source'),
        target: _requiredString(value, 'target'),
        rule: _requiredString(value, 'rule'),
        owner: _requiredString(value, 'owner'),
        phase: _requiredString(value, 'phase'),
      );
      _rejectWildcard(edge.source, 'edge source');
      _rejectWildcard(edge.target, 'edge target');
      if (!edge.source.startsWith('lib/')) {
        throw FormatException(
          'Baseline source must be a repo-relative lib/ path: ${edge.source}',
        );
      }
      if (!architectureRules.contains(edge.rule)) {
        throw FormatException('Unknown baseline rule: ${edge.rule}');
      }
      if (!seen.add(edge)) {
        throw FormatException('Duplicate baseline edge: $edge');
      }
      edges.add(edge);
    }
    return ArchitectureBaseline(strictFeatures: strictFeatures, edges: edges);
  }
}

String _requiredString(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is! String || value.trim().isEmpty) {
    throw FormatException('Baseline edge "$key" must be a non-empty string.');
  }
  return value;
}

final RegExp _wildcardPattern = RegExp(r'[*?\[\]{}]');

void _rejectWildcard(String value, String label) {
  if (_wildcardPattern.hasMatch(value)) {
    throw FormatException('Wildcards are not allowed in $label: $value');
  }
}

bool _isStrictSource(String source, Set<String> strictFeatures) {
  final parts = source.split('/');
  if (parts.length < 3 || parts[0] != 'lib' || parts[1] != 'features') {
    return false;
  }
  return strictFeatures.contains(parts[2]);
}

String? _normalizeTarget(String sourcePath, String uri) {
  final trimmed = uri.trim();
  if (trimmed.isEmpty) return null;
  if (trimmed.startsWith('dart:')) return trimmed;
  if (trimmed.startsWith('package:')) {
    const prefix = 'package:dev_stack/';
    if (trimmed.startsWith(prefix)) {
      return _normalizePosix('lib/${trimmed.substring(prefix.length)}');
    }
    return trimmed;
  }
  if (trimmed.contains(':')) return trimmed;
  final slash = sourcePath.lastIndexOf('/');
  final directory = slash < 0 ? '' : sourcePath.substring(0, slash);
  return _normalizePosix(directory.isEmpty ? trimmed : '$directory/$trimmed');
}

String _normalizePath(String path) =>
    _normalizePosix(path.replaceAll('\\', '/'));

String _normalizePosix(String path) {
  final output = <String>[];
  for (final part in path.split('/')) {
    if (part.isEmpty || part == '.') continue;
    if (part == '..') {
      if (output.isNotEmpty && output.last != '..') {
        output.removeLast();
      } else {
        output.add(part);
      }
      continue;
    }
    output.add(part);
  }
  return output.join('/');
}

/// `lib/features/<feature>/<layer>/...`, `lib/core/...`, `lib/shared/...`, or
/// `lib/app/...` classification used by the policy.
class _PathInfo {
  const _PathInfo({
    this.feature,
    this.layer,
    this.isCore = false,
    this.isShared = false,
    this.isApp = false,
    this.isComposition = false,
    this.isMain = false,
  });

  final String? feature;
  final String? layer;
  final bool isCore;
  final bool isShared;
  final bool isApp;

  /// Explicit wiring exception: `lib/app/providers/`, `lib/app/composition/`.
  final bool isComposition;

  /// The exact `lib/main.dart` entry point.
  final bool isMain;

  bool get isFeature => feature != null;

  static _PathInfo parse(String path) {
    if (path == 'lib/main.dart') {
      return const _PathInfo(isApp: true, isMain: true);
    }
    final parts = path.split('/');
    if (parts.length >= 3 && parts[0] == 'lib' && parts[1] == 'features') {
      final layer = parts.length > 3 ? parts[3] : 'other';
      return _PathInfo(feature: parts[2], layer: _knownLayer(layer));
    }
    if (parts.length >= 2 && parts[0] == 'lib') {
      switch (parts[1]) {
        case 'core':
          return const _PathInfo(isCore: true);
        case 'shared':
          return const _PathInfo(isShared: true);
        case 'app':
          final section = parts.length > 2 ? parts[2] : '';
          final isComposition =
              section == 'providers' || section == 'composition';
          // Only the explicit wiring directories are exempt. Every other
          // `lib/app/` source, including a nested `main.dart`, follows
          // application-layer rules.
          return _PathInfo(
            layer: isComposition ? null : 'application',
            isApp: true,
            isComposition: isComposition,
          );
      }
    }
    return const _PathInfo();
  }

  static String _knownLayer(String value) {
    return const {
          'domain',
          'application',
          'data',
          'presentation',
        }.contains(value)
        ? value
        : 'other';
  }
}

/// The typed slots a feature exposes to its composition wiring.
///
/// These modules contain only provider declarations, so importing them is
/// equivalent to depending on the composition root. Only the feature's own
/// provider wiring, the app composition, and the entry point may do so;
/// presentation code must go through the controller module instead. Core and
/// shared files have no lifecycle exemption: desktop lifecycle wiring lives in
/// `lib/app/providers/`.
const Map<String, String> _dependencySlots = {
  'lib/features/apps/presentation/providers/apps_dependencies.dart': 'apps',
  'lib/features/cron/presentation/providers/cron_dependencies.dart': 'cron',
  'lib/features/logs/presentation/providers/logs_dependencies.dart': 'logs',
  'lib/features/settings/presentation/providers/settings_dependencies.dart':
      'settings',
  'lib/features/sites/presentation/providers/sites_dependencies.dart': 'sites',
  'lib/features/supervisor/presentation/providers/supervisor_dependencies.dart':
      'supervisor',
  'lib/features/system/presentation/providers/system_info_dependencies.dart':
      'system',
  'lib/features/tunnels/presentation/providers/tunnels_dependencies.dart':
      'tunnels',
  'lib/features/updates/presentation/providers/updates_dependencies.dart':
      'updates',
};

/// The one provider module each feature's pages and widgets may import.
///
/// This is deliberately an exact file, not the whole `providers/` directory: a
/// sibling helper under that directory is still wiring and stays unreachable
/// from presentation.
const Map<String, String> _presentationControllerModules = {
  'lib/features/apps/presentation/providers/apps_controller.dart': 'apps',
  'lib/features/cron/presentation/providers/cron_controller.dart': 'cron',
  'lib/features/databases/presentation/providers/redis_controller.dart':
      'databases',
  'lib/features/databases/presentation/providers/databases_controller.dart':
      'databases',
  'lib/features/databases/presentation/providers/database_runtime.dart':
      'databases',
  'lib/features/settings/presentation/providers/settings_controller.dart':
      'settings',
  'lib/features/hosts/presentation/providers/hosts_controller.dart': 'hosts',
  'lib/features/logs/presentation/providers/logs_controller.dart': 'logs',
  'lib/features/sites/presentation/providers/sites_controller.dart': 'sites',
  'lib/features/supervisor/presentation/providers/supervisor_controller.dart':
      'supervisor',
  'lib/features/system/presentation/providers/system_info_controller.dart':
      'system',
  'lib/features/tunnels/presentation/providers/tunnels_controller.dart':
      'tunnels',
  'lib/features/updates/presentation/providers/updates_controller.dart':
      'updates',
};

/// Decides direct Cron UI imports of inner implementation.
///
/// Cron pages and widgets reach behavior only through the controller module.
/// They may still import the feature's domain values and reviewed public UI
/// adapters (for example the directory picker), but a direct import of the
/// feature's own `application/` layer or of the shared SQLite database
/// internals bypasses the controller and is rejected. The provider wiring under
/// `presentation/providers/` (controller and typed slots) is not UI and stays
/// governed by the provider-boundary rules instead.
String? _cronPresentationBoundaryRuleFor(String source, String target) {
  final from = _PathInfo.parse(source);
  if (from.feature != 'cron' || from.layer != 'presentation') return null;
  if (source.contains('/presentation/providers/')) return null;
  final to = _PathInfo.parse(target);
  if (to.isFeature && to.feature == 'cron' && to.layer == 'application') {
    return 'cron-presentation-boundary';
  }
  if (target.startsWith('lib/core/database/')) {
    return 'cron-presentation-boundary';
  }
  return null;
}

/// Decides imports of a feature's `presentation/providers/` modules.
///
/// Provider wiring is not presentation API: a page or widget may import only
/// the exact reviewed controller module of its own feature. Composition, the
/// entry point, and the owning feature's wiring stay allowed. Returns the
/// violated rule, or null when reviewed.
String? _providerBoundaryRuleFor(String source, String target) {
  final to = _PathInfo.parse(target);
  if (!to.isFeature || !target.contains('/presentation/providers/')) {
    return null;
  }
  if (source == 'lib/main.dart') return null;
  final from = _PathInfo.parse(source);
  if (from.isComposition) return null;

  // The owning feature's wiring may compose its provider modules and slots.
  if (from.feature == to.feature &&
      source.contains('/presentation/providers/')) {
    return null;
  }
  // A page or widget may import the exact controller module of its feature;
  // any sibling helper under `providers/` stays private wiring.
  if (from.feature == to.feature && from.layer == 'presentation') {
    return _presentationControllerModules[target] == to.feature
        ? null
        : 'presentation-provider-boundary';
  }
  // Cross-feature or inner-layer access to provider wiring is not reviewed.
  return 'provider-boundary';
}

const Map<String, String> _publicPresentationConsumers = {
  'lib/features/system/presentation/widgets/system_info_modal.dart': 'settings',
  'lib/features/updates/presentation/widgets/updates_modal.dart': 'settings',
  'lib/features/tunnels/presentation/widgets/create_tunnel_modal.dart': 'sites',
  'lib/features/tunnels/presentation/widgets/tunnel_qr_modal.dart': 'sites',
};

const Set<String> _runtimeAdapters = {
  'lib/core/services/path_service.dart',
  'lib/core/services/ssl_service.dart',
  'lib/features/apps/data/app_installer_service.dart',
};

String? _ruleFor(String source, String target) {
  final from = _PathInfo.parse(source);
  final to = _PathInfo.parse(target);

  // App composition is the explicit outer-wiring exception: only the reviewed
  // wiring directories and the exact `lib/main.dart` entry point may import
  // any layer. This is not a global exemption for `lib/app/`.
  if (from.isComposition || from.isMain) {
    return null;
  }

  // No layer may reach inward into `lib/app/` or the entry point. Composition
  // is a *source* exception only: it wires other layers, and no feature,
  // core, or shared file may import it back.
  final inwardToApp = to.isMain || to.isApp;

  if (_runtimeAdapters.contains(source) &&
      (target.startsWith('package:riverpod/') ||
          target.startsWith('package:flutter_riverpod/') ||
          target.startsWith('package:hooks_riverpod/') ||
          target.startsWith('package:riverpod_annotation/'))) {
    return 'provider-boundary';
  }
  if (source == 'lib/features/apps/data/app_installer_service.dart' &&
      target == 'lib/features/apps/data/apps_provider.dart') {
    return 'provider-boundary';
  }
  if (from.feature == 'settings' &&
      from.layer == 'presentation' &&
      (target == 'lib/core/services/ssl_service.dart' ||
          target == 'lib/core/services/ssl_bindings.dart')) {
    return 'provider-boundary';
  }

  if (from.layer == 'domain' || from.layer == 'application') {
    if (target.startsWith('dart:')) {
      return _pureDartLibraries.contains(target) ? null : 'inner-to-outer';
    }
    if (target.startsWith('package:')) {
      return _isPureUtility(target) ? null : 'inner-to-outer';
    }
    if (inwardToApp) return 'inner-to-outer';
    if (to.isCore || to.isShared) {
      // Only reviewed pure, framework-independent utilities may be imported.
      return _isPureUtility(target) ? null : 'inner-to-outer';
    }
    if (to.isFeature) {
      if (to.layer == 'domain') {
        // Public domain values are shared across features deliberately.
        return null;
      }
      if (to.layer == 'application' && from.layer == 'application') {
        // Application workflows may compose other application workflows.
        return null;
      }
      return 'inner-to-outer';
    }
    // Unknown local sources are not an approved dependency target.
    return 'inner-to-outer';
  }

  // Cross-feature UI composition is deliberate. All other presentation
  // files are feature-private, including when a caller tries to re-export one.
  if (from.isFeature &&
      to.isFeature &&
      from.feature != to.feature &&
      to.layer == 'presentation') {
    final isPublicDialog =
        from.layer == 'presentation' &&
        _publicPresentationConsumers[target] == from.feature;
    if (!isPublicDialog) return 'cross-feature-private';
  }

  // Settings UI opens Diagnostics through its dialog, not its data or report
  // model. Diagnostics keeps the rest of that surface private to Settings.
  if (from.feature == 'settings' &&
      to.feature == 'system' &&
      from.layer == 'presentation' &&
      to.layer != 'presentation') {
    return 'cross-feature-private';
  }

  // Diagnostics receives a version callback, not a connection, regardless
  // of where a System implementation or helper lives.
  final isDatabaseDependency =
      target.startsWith('lib/core/database/') ||
      target.startsWith('package:sqlite3/');
  if (from.feature == 'system' && isDatabaseDependency) {
    return from.layer == 'presentation'
        ? 'presentation-to-implementation'
        : 'cross-feature-private';
  }

  if (from.layer == 'presentation') {
    if (from.feature == 'system' &&
        (target == 'dart:io' ||
            target == 'dart:ffi' ||
            target.startsWith('package:package_info_plus/') ||
            target.startsWith('package:path_provider/'))) {
      return 'presentation-to-implementation';
    }
    // Logs presentation uses typed ports, even inside provider wiring.
    if (from.feature == 'logs' &&
        (to.feature == 'apps' ||
            to.layer == 'application' ||
            target == 'dart:io' ||
            target == 'lib/core/config/app_config.dart' ||
            target == 'lib/shared/utils/log_tail_reader.dart')) {
      return 'presentation-to-implementation';
    }
    if ((from.feature == 'supervisor' || from.feature == 'tunnels') &&
        !source.contains('/presentation/providers/') &&
        (to.layer == 'application' ||
            target.startsWith('lib/core/database/'))) {
      return 'presentation-to-implementation';
    }
    if (to.isFeature && to.layer == 'data') {
      return 'presentation-to-implementation';
    }
    if (inwardToApp) return 'presentation-to-implementation';
    return null;
  }

  if (from.layer == 'data' || from.layer == 'other') {
    if (inwardToApp) return 'presentation-to-implementation';
    if (to.isFeature &&
        to.feature != from.feature &&
        (to.layer == 'data' ||
            to.layer == 'application' ||
            to.layer == 'other')) {
      return 'cross-feature-private';
    }
    return null;
  }

  if (from.isCore || from.isShared) {
    // Startup/desktop wiring belongs in lib/app. Feature domain values and
    // public presentation entry points are reviewed legacy edges tracked in
    // the inventory; only new edges are rejected until their slice removes
    // them or introduces a narrow public lifecycle slot.
    if (inwardToApp) return 'shared-to-feature';
    // Reviewed pure utilities may be used freely regardless of direction.
    if (_isPureUtility(target)) return null;
    if (to.isFeature &&
        (to.layer == 'domain' ||
            to.layer == 'presentation' ||
            to.layer == 'data' ||
            to.layer == 'application' ||
            to.layer == 'other')) {
      return 'shared-to-feature';
    }
    return null;
  }

  return null;
}

/// Reviewed, framework-independent packages that domain/application code may
/// import. Unknown packages fail closed.
const Set<String> _purePackageAllowlist = {'intl', 'path', 'collection'};

/// Reviewed pure Dart utilities inside `lib/` that domain/application code may
/// import. These are additionally verified by their own imports in tests.
const Set<String> _pureLocalAllowlist = {
  'lib/core/config/webserver_bind_policy.dart',
  'lib/core/config/nginx_config_builder.dart',
  'lib/core/utils/circular_log_buffer.dart',
  // The neutral batch contract and its bounded runner are reviewed plain-Dart
  // helpers: they import only each other and `dart:async`, and their own
  // imports are pinned by `test/architecture/dependency_rules_test.dart`.
  'lib/shared/utils/batch_models.dart',
  'lib/shared/utils/bounded_runner.dart',
};

/// Dart libraries that are pure computation and safe for domain/application.
const Set<String> _pureDartLibraries = {
  'dart:async',
  'dart:collection',
  'dart:convert',
  'dart:math',
};

/// A target is pure only when it is one of the exact centrally reviewed local
/// helpers or allowlisted packages. There is no marker or feature-wide escape.
bool _isPureUtility(String target) {
  if (_pureLocalAllowlist.contains(target)) return true;
  if (!target.startsWith('package:')) return false;
  final rest = target.substring('package:'.length);
  final slash = rest.indexOf('/');
  final name = slash < 0 ? rest : rest.substring(0, slash);
  return _purePackageAllowlist.contains(name);
}

/// Imports a reviewed pure helper may make: pure Dart libraries, allowlisted
/// packages, or other reviewed local helpers.
bool _isPureHelperTarget(String target) {
  if (target.startsWith('dart:')) return _pureDartLibraries.contains(target);
  return _isPureUtility(target);
}

/// Scans top-level `import`/`export` directives and returns every URI literal,
/// including conditional branches. Comments and other string literals are
/// skipped so they cannot masquerade as directives.
class _DirectiveScanner {
  _DirectiveScanner(this.text);

  final String text;
  int _index = 0;
  int _braceDepth = 0;

  List<String> scan() {
    final uris = <String>[];
    while (_index < text.length) {
      final char = text[_index];
      if (char == '/' && _peek(1) == '/') {
        _skipLineComment();
        continue;
      }
      if (char == '/' && _peek(1) == '*') {
        _skipBlockComment();
        continue;
      }
      if (char == "'" || char == '"') {
        _readString();
        continue;
      }
      if (_isIdentifierStart(char)) {
        final identifier = _readIdentifier();
        if (_braceDepth == 0 &&
            (identifier == 'import' || identifier == 'export')) {
          _readDirectiveUris(uris);
          continue;
        }
        if (identifier == 'r' && _atQuote()) {
          _readString(raw: true);
        }
        continue;
      }
      if (char == '{') {
        _braceDepth++;
        _index++;
        continue;
      }
      if (char == '}') {
        if (_braceDepth > 0) _braceDepth--;
        _index++;
        continue;
      }
      _index++;
    }
    return uris;
  }

  void _readDirectiveUris(List<String> uris) {
    // A string literal in a directive is a target unless it is the right-hand
    // side of a conditional comparison, as in
    // `if (dart.library.io == 'dart:io')`. Only a conditional-keyword `if`
    // opens the comparison state; every string after it is ignored until the
    // condition closes, so comparison strings never become edges.
    var inCondition = false;
    while (_index < text.length) {
      final char = text[_index];
      if (char == ';' && !inCondition) {
        _index++;
        return;
      }
      if (char == '/' && _peek(1) == '/') {
        _skipLineComment();
        continue;
      }
      if (char == '/' && _peek(1) == '*') {
        _skipBlockComment();
        continue;
      }
      if (char == "'" || char == '"') {
        final value = _readConcatenatedString(raw: false);
        if (value != null && !inCondition) uris.add(value);
        continue;
      }
      if (_isIdentifierStart(char)) {
        final identifier = _readIdentifier();
        if (identifier == 'r' && _atQuote()) {
          final value = _readConcatenatedString(raw: true);
          if (value != null && !inCondition) uris.add(value);
          continue;
        }
        if (identifier == 'if') inCondition = true;
        continue;
      }
      if (inCondition && char == ')') {
        inCondition = false;
        _index++;
        continue;
      }
      _index++;
    }
  }

  /// Reads one string literal, or several adjacent literals that Dart joins
  /// into a single compile-time constant URI (for example `'pack' 'age.dart'`).
  String? _readConcatenatedString({required bool raw}) {
    var value = _readString(raw: raw);
    if (value == null) return null;
    while (true) {
      var lookahead = _index;
      while (lookahead < text.length && _isWhitespace(text[lookahead])) {
        lookahead++;
      }
      if (lookahead >= text.length) return value;
      final next = text[lookahead];
      if (next == 'r' &&
          lookahead + 1 < text.length &&
          _isQuote(text[lookahead + 1])) {
        _index = lookahead + 1;
        final part = _readString(raw: true);
        if (part == null) return value;
        value = value! + part;
        continue;
      }
      if (!_isQuote(next)) return value;
      _index = lookahead;
      final part = _readString(raw: false);
      if (part == null) return value;
      value = value! + part;
    }
  }

  String? _readString({bool raw = false}) {
    final quote = text[_index];
    final triple =
        _index + 2 < text.length &&
        text[_index + 1] == quote &&
        text[_index + 2] == quote;
    _index += triple ? 3 : 1;
    final buffer = StringBuffer();

    while (_index < text.length) {
      final char = text[_index];
      if (triple) {
        if (char == quote && _peek(1) == quote && _peek(2) == quote) {
          _index += 3;
          return buffer.toString();
        }
      } else if (char == quote) {
        _index++;
        return buffer.toString();
      }

      if (!raw && char == r'\') {
        _index++;
        if (_index >= text.length) break;
        buffer.write(_decodeEscape());
        continue;
      }

      if (!raw && char == r'$') {
        if (_peek(1) == '{') {
          _index += 2;
          _skipInterpolation();
          continue;
        }
        _index++;
        while (_index < text.length && _isIdentifierPart(text[_index])) {
          _index++;
        }
        continue;
      }

      if (!triple && (char == '\n' || char == '\r')) {
        // Unterminated single-line string: stop at the line boundary.
        return buffer.toString();
      }

      buffer.write(char);
      _index++;
    }
    return buffer.toString();
  }

  /// Decodes the escape sequence at [_index] and advances past it.
  ///
  /// Handles `\n`, `\r`, `\t`, `\b`, `\f`, `\v`, `\xHH`, `\uHHHH` and
  /// `\u{H...}` so an escaped URI is compared as the decoded string Dart sees.
  String _decodeEscape() {
    final char = text[_index];
    switch (char) {
      case 'n':
        _index++;
        return '\n';
      case 'r':
        _index++;
        return '\r';
      case 't':
        _index++;
        return '\t';
      case 'b':
        _index++;
        return '\b';
      case 'f':
        _index++;
        return '\f';
      case 'v':
        _index++;
        return '\v';
      case 'x':
        _index++;
        return _readHexEscape(2);
      case 'u':
        _index++;
        if (_index < text.length && text[_index] == '{') {
          _index++;
          final start = _index;
          while (_index < text.length && text[_index] != '}') {
            _index++;
          }
          final digits = text.substring(start, _index);
          if (_index < text.length) _index++;
          final value = int.tryParse(digits, radix: 16);
          return value == null ? '' : String.fromCharCode(value);
        }
        return _readHexEscape(4);
      default:
        _index++;
        return char;
    }
  }

  String _readHexEscape(int length) {
    if (_index + length > text.length) {
      _index = text.length;
      return '';
    }
    final digits = text.substring(_index, _index + length);
    _index += length;
    final value = int.tryParse(digits, radix: 16);
    return value == null ? '' : String.fromCharCode(value);
  }

  void _skipInterpolation() {
    var depth = 1;
    while (_index < text.length && depth > 0) {
      final char = text[_index];
      if (char == '/' && _peek(1) == '/') {
        _skipLineComment();
        continue;
      }
      if (char == '/' && _peek(1) == '*') {
        _skipBlockComment();
        continue;
      }
      if (char == "'" || char == '"') {
        _readString();
        continue;
      }
      if (char == '{') {
        depth++;
        _index++;
        continue;
      }
      if (char == '}') {
        depth--;
        _index++;
        continue;
      }
      _index++;
    }
  }

  void _skipLineComment() {
    while (_index < text.length &&
        text[_index] != '\n' &&
        text[_index] != '\r') {
      _index++;
    }
  }

  void _skipBlockComment() {
    var depth = 0;
    while (_index < text.length) {
      if (text[_index] == '/' && _peek(1) == '*') {
        depth++;
        _index += 2;
        continue;
      }
      if (text[_index] == '*' && _peek(1) == '/') {
        depth--;
        _index += 2;
        if (depth == 0) return;
        continue;
      }
      _index++;
    }
  }

  String _readIdentifier() {
    final start = _index;
    while (_index < text.length && _isIdentifierPart(text[_index])) {
      _index++;
    }
    return text.substring(start, _index);
  }

  String? _peek(int offset) {
    final position = _index + offset;
    return position < text.length ? text[position] : null;
  }

  bool _atQuote() => _index < text.length && _isQuote(text[_index]);

  static bool _isQuote(String char) => char == "'" || char == '"';

  static bool _isIdentifierStart(String char) {
    final code = char.codeUnitAt(0);
    return (code >= 65 && code <= 90) ||
        (code >= 97 && code <= 122) ||
        code == 95 ||
        code == 36;
  }

  static bool _isIdentifierPart(String char) {
    final code = char.codeUnitAt(0);
    return _isIdentifierStart(char) || (code >= 48 && code <= 57);
  }

  static bool _isWhitespace(String char) =>
      char == ' ' || char == '\t' || char == '\n' || char == '\r';
}

String? _relativeLibPath(File file) {
  final normalized = file.path.replaceAll('\\', '/');
  final marker = normalized.indexOf('lib/');
  if (marker < 0) return null;
  return normalized.substring(marker);
}

void main() {
  final libDirectory = Directory('lib');
  if (!libDirectory.existsSync()) {
    stderr.writeln(
      'Architecture check requires the repo root working directory.',
    );
    exit(1);
  }

  final sources = <String, String>{};
  for (final entity in libDirectory.listSync(
    recursive: true,
    followLinks: false,
  )) {
    if (entity is! File || !entity.path.endsWith('.dart')) continue;
    final relative = _relativeLibPath(entity);
    if (relative == null) continue;
    if (relative.endsWith('.g.dart') || relative.endsWith('.freezed.dart')) {
      continue;
    }
    sources[relative] = entity.readAsStringSync();
  }

  final baselineFile = File('tool/architecture_legacy_edges.json');
  if (!baselineFile.existsSync()) {
    stderr.writeln('Missing ${baselineFile.path}.');
    exit(1);
  }

  late final ArchitectureBaseline baseline;
  try {
    baseline = ArchitectureBaseline.fromJson(
      jsonDecode(baselineFile.readAsStringSync()),
    );
  } on FormatException catch (error) {
    stderr.writeln('Invalid architecture baseline: ${error.message}');
    exit(1);
  }

  final observed = findForbiddenEdges(sources);
  final fresh = newViolations(
    observed,
    baseline.edges,
    strictFeatures: baseline.strictFeatures,
  );
  final observedTriples = observed.toSet();
  final obsolete =
      baseline.edges.where((edge) => !observedTriples.contains(edge)).toList()
        ..sort();

  if (fresh.isEmpty && obsolete.isEmpty) {
    stdout.writeln(
      'Architecture check passed: ${observed.length} tracked legacy edges, '
      '${baseline.strictFeatures.length} strict features.',
    );
    exit(0);
  }

  if (fresh.isNotEmpty) {
    stdout.writeln('New architecture violations:');
    for (final edge in fresh) {
      stdout.writeln('  $edge');
    }
  }
  if (obsolete.isNotEmpty) {
    stdout.writeln('Obsolete baseline entries (remove them):');
    for (final edge in obsolete) {
      stdout.writeln('  $edge (owner: ${edge.owner}, phase: ${edge.phase})');
    }
  }
  exit(1);
}
