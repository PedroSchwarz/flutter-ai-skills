# Pub workspaces, melos and boundary enforcement

Everything here was run on Flutter 3.41.9 / Dart 3.11.5: `flutter pub get`, `flutter analyze`, `melos test`/`analyze`/`run`, the dependency check and the analyzer plugin.

## Root pubspec

```yaml
# pubspec.yaml (repo root)
name: acme_workspace
publish_to: none

environment:
  sdk: ^3.11.0

workspace:
  - apps/*                 # globs need Dart 3.11+; list paths explicitly on older SDKs
  - packages/*
  - packages/features/*

dev_dependencies:
  melos: ^8.10.1
  very_good_analysis: ^10.2.0
  yaml: ^3.1.3

melos:
  scripts:
    generate:
      description: Code generation, only in packages that depend on build_runner.
      exec:
        command: dart run build_runner build -d
        concurrency: 1
      packageFilters:
        dependsOn: build_runner
    deps:check:
      description: Fail when a package depends against the layer arrows.
      run: dart run tool/check_dependencies.dart
```

A glob matches only directories that contain a `pubspec.yaml`, so `packages/*` skips `packages/features/` itself.

## Member pubspecs

```yaml
# packages/features/todos/pubspec.yaml
name: feature_todos
publish_to: none
resolution: workspace

environment:
  sdk: ^3.11.0
  flutter: ">=3.41.0"

dependencies:
  acme_core: any        # workspace members resolve to the local copy
  acme_data: any
  acme_ui: any
  bloc: ^9.2.1
  flutter:
    sdk: flutter
  flutter_bloc: ^9.1.1
  get_it: ^9.3.0
  go_router: ^17.5.0

dev_dependencies:
  flutter_test:
    sdk: flutter
```

```yaml
# packages/core/pubspec.yaml: pure Dart, tested with `dart test`
name: acme_core
publish_to: none
resolution: workspace

environment:
  sdk: ^3.11.0

dependencies:
  get_it: ^9.3.0

dev_dependencies:
  test: ^1.26.0
```

Every package declares what it imports, even when another member already depends on it (`depend_on_referenced_packages`). Each package's `analysis_options.yaml` is just `include: ../../analysis_options.yaml` (with one more `../` under `features/`).

## How resolution works

- `flutter pub get` anywhere in the repo resolves **once** for all members. It writes one root `pubspec.lock` and `.dart_tool/package_config.json`, and deletes stray per-package lock files. **Commit the root `pubspec.lock`** for apps.
- All members share one version of every package. A conflict shows up at `pub get` instead of at runtime. That's the point: two features can't drift onto different `go_router` majors.
- Flutter pins some packages (`meta`, `collection`, `vector_math`…) to the SDK's version, and these pins apply to the whole workspace.
- Put `dependency_overrides` in the **root** pubspec only. A package can be overridden only once in the workspace.
- `dart pub workspace list` prints members and paths. `dart pub -C packages/core <command>` runs pub for one member.
- A `pubspec.yaml` in a directory **between** the root and a member must itself be a member, or `pub get` fails. Siblings such as `tools/acme_lints/` are fine.
- Upgrades: `flutter pub upgrade --major-versions` at the root, then analyze and test everything.

### The analyzer plugin stays outside the workspace

The plugin depends on `analyzer`, which needs a newer `meta` than Flutter pins. As a member it fails resolution for the whole workspace:

```
Because acme_lints depends on analyzer ^14.5.0 ... meta ^1.18.3 is required.
So, because acme_app depends on flutter from sdk which depends on meta 1.17.0, version solving failed.
```

Keep it in `tools/acme_lints/` with **no** `resolution: workspace` and no entry in `workspace:`. The analysis server resolves plugin dependencies separately anyway.

## Migrating from one package

1. Write the ADR (SKILL.md). Agree on the arrows and the package names first.
2. Create the root pubspec. Move the app into `apps/<app>/` with `resolution: workspace`. Run `flutter pub get` and fix paths (assets, flavors, CI, `.vscode/launch.json`).
3. Extract **leaves first**: `core` (pure Dart), then `ui`, then `data`. Each step is its own PR that leaves the app green.
4. Extract features one at a time. Anything two features both use moves **down** into `data`/`core` rather than one feature exporting it.
5. Each extracted package gets a single public library, with `src/` for the rest. Fix `implementation_imports` warnings by exporting deliberately, not by exporting everything.
6. Enable `deps:check` and the plugin rule in CI once the first feature is extracted.

Assets in a package are referenced as `packages/<package>/assets/...` (or `AssetImage('assets/x.png', package: 'acme_ui')`). Fonts declared in `acme_ui`'s pubspec are used with `fontFamily: 'Inter', package: 'acme_ui'` or set once in the theme.

## melos 8 (optional)

Plain `flutter pub get` already links the workspace. melos adds filtered multi-package commands, changed-package selection and versioning:

- `melos bootstrap` runs `pub get` and links local packages.
- `melos test` / `melos analyze` are built in (8.1+). `melos analyze` runs `dart analyze --fatal-infos` per package.
- `melos exec -- <cmd>` runs a command in each package. Filters include `--depends-on`, `--dir-exists`, `--scope`, `--diff=origin/main` (only changed packages) and `--post-filter`.
- `melos changed` lists packages changed since a ref. Use it to scope CI on large repos.
- `melos version` / `publish` only matter if packages are published.

Gotchas verified on 8.10.1:
- Config lives under `melos:` in the root `pubspec.yaml`. `melos.yaml` is gone since 7.0.
- Since 8.0, exec options go **inside** `exec:` (`command:`, `concurrency:`, `failFast:`). An `execOptions:` key is silently ignored.
- A `run: melos exec ...` script fails with `melos: command not found` when melos is only a dev dependency. Use the `exec:` form, or `dart pub global activate melos`.
- Concurrent `flutter` commands print "Waiting for another flutter command to release the startup lock". That's harmless, it just serializes.

Without melos, a CI loop over `dart pub workspace list` output works too.

## CI

```bash
flutter pub get --enforce-lockfile
dart run tool/check_dependencies.dart      # pubspec arrows
dart run melos analyze                     # or: flutter analyze apps packages (plugin rules included)
dart run melos test                        # widget, unit and golden tests
dart run melos run generate && git diff --exit-code   # if generated code is committed
```

Run goldens on a single OS (the one that generated them), since font rendering differs between macOS and Linux.

## Dependency direction check

```dart
// tool/check_dependencies.dart: fails CI when a package depends against the arrows.
import 'dart:io';

import 'package:yaml/yaml.dart';

/// Which internal packages each layer may depend on (prefix match on package names).
const allowed = <String, List<String>>{
  'acme_core': [],
  'acme_ui': [],
  'acme_data': ['acme_core'],
  'feature_': ['acme_core', 'acme_data', 'acme_ui'],
  'acme_app': ['acme_', 'feature_'],
  'acme_widgetbook': ['acme_ui'],
};
const internal = ['acme_', 'feature_'];

void main() {
  final root = loadYaml(File('pubspec.yaml').readAsStringSync()) as YamlMap;
  final violations = <String>[];
  for (final pattern in (root['workspace'] as YamlList).cast<String>()) {
    for (final dir in _expand(pattern)) {
      final pubspec = loadYaml(File('${dir.path}/pubspec.yaml').readAsStringSync()) as YamlMap;
      final name = pubspec['name'] as String;
      final rule = allowed.entries.where((e) => name.startsWith(e.key)).firstOrNull;
      if (rule == null) {
        violations.add('$name: no layer rule; add it to tool/check_dependencies.dart');
        continue;
      }
      final deps = [...?(pubspec['dependencies'] as YamlMap?)?.keys.cast<String>()];
      for (final dep in deps.where((d) => internal.any(d.startsWith))) {
        if (!rule.value.any(dep.startsWith)) violations.add('$name must not depend on $dep');
      }
      if (name == 'acme_core' && deps.contains('flutter')) violations.add('acme_core must stay pure Dart');
    }
  }
  if (violations.isEmpty) return stdout.writeln('Dependency rules OK');
  stderr.writeln(violations.join('\n'));
  exitCode = 1;
}

/// Supports `dir/*` globs like the workspace field (Dart 3.11+).
Iterable<Directory> _expand(String pattern) sync* {
  if (!pattern.endsWith('/*')) {
    yield Directory(pattern);
    return;
  }
  final parent = Directory(pattern.substring(0, pattern.length - 2));
  for (final entity in parent.listSync()..sort((a, b) => a.path.compareTo(b.path))) {
    if (entity is Directory && File('${entity.path}/pubspec.yaml').existsSync()) yield entity;
  }
}
```

Adding `feature_todos` to `feature_profile`'s pubspec prints `feature_profile must not depend on feature_todos` and exits 1. Order matters in `allowed`: `acme_widgetbook` must not also match a broader `acme_` key listed before it.

## Analyzer plugin: avoid_cross_feature_imports

```yaml
# tools/acme_lints/pubspec.yaml (not a workspace member)
name: acme_lints
publish_to: none

environment:
  sdk: ^3.11.0

dependencies:
  analysis_server_plugin: ^0.3.24
  analyzer: ^14.5.0
```

```dart
// tools/acme_lints/lib/main.dart: the analysis server looks for a top-level `plugin`.
import 'package:acme_lints/src/avoid_cross_feature_imports.dart';
import 'package:analysis_server_plugin/plugin.dart';
import 'package:analysis_server_plugin/registry.dart';

final plugin = AcmeLintsPlugin();

class AcmeLintsPlugin extends Plugin {
  @override
  String get name => 'acme_lints';

  @override
  void register(PluginRegistry registry) {
    // Lint rules are off until enabled under `diagnostics:` in analysis_options.yaml.
    // Use registerWarningRule for rules that should be on by default.
    registry.registerLintRule(AvoidCrossFeatureImports());
  }
}
```

```dart
// tools/acme_lints/lib/src/avoid_cross_feature_imports.dart
import 'package:analyzer/analysis_rule/analysis_rule.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/error/error.dart';

/// Flags a feature importing another feature, in both layouts:
/// - workspace:   package:feature_todos/... -> package:feature_profile/...
/// - one package: package:app/features/todos/... -> package:app/features/profile/...
class AvoidCrossFeatureImports extends AnalysisRule {
  AvoidCrossFeatureImports()
      : super(
          name: 'avoid_cross_feature_imports',
          description: 'A feature must not import another feature.',
        );

  static const LintCode code = LintCode(
    'avoid_cross_feature_imports',
    "Feature '{0}' imports feature '{1}'.",
    correctionMessage:
        'Share it through a repository/stream in data or core, or navigate by route name.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  DiagnosticCode get diagnosticCode => code;

  @override
  void registerNodeProcessors(RuleVisitorRegistry registry, RuleContext context) {
    final libraryUri = context.libraryElement?.uri;
    if (libraryUri == null) return;
    final self = featureOf(libraryUri);
    if (self == null) return; // app, core, data, ui: not a feature
    final visitor = _Visitor(this, libraryUri, self);
    registry
      ..addImportDirective(this, visitor)
      ..addExportDirective(this, visitor);
  }

  /// `feature_todos` or `app/features/todos`; null when [uri] is not inside a feature.
  static String? featureOf(Uri uri) {
    if (uri.scheme != 'package' || uri.pathSegments.length < 2) return null;
    final package = uri.pathSegments.first;
    if (package.startsWith('feature_')) return package;
    if (uri.pathSegments[1] == 'features' && uri.pathSegments.length > 3) {
      return '$package/features/${uri.pathSegments[2]}';
    }
    return null;
  }
}

class _Visitor extends SimpleAstVisitor<void> {
  _Visitor(this.rule, this.libraryUri, this.self);

  final AnalysisRule rule;
  final Uri libraryUri;
  final String self;

  @override
  void visitImportDirective(ImportDirective node) => _check(node);

  @override
  void visitExportDirective(ExportDirective node) => _check(node);

  void _check(NamespaceDirective node) {
    final target = node.uri.stringValue;
    if (target == null) return;
    final other = AvoidCrossFeatureImports.featureOf(libraryUri.resolve(target));
    if (other != null && other != self) {
      rule.reportAtNode(node.uri, arguments: [self, other]);
    }
  }
}
```

Enable it in the root `analysis_options.yaml` (`plugins: acme_lints: path: tools/acme_lints`, `diagnostics: avoid_cross_feature_imports: true`). Output:

```
warning • Feature 'acme_app/features/a' imports feature 'acme_app/features/b' • lib/features/a/x.dart:1:8 • avoid_cross_feature_imports
```

Notes:
- Extend `SimpleAstVisitor` and register only the node types you need (`registry.add<Node>`). Other visitors are slow.
- `print` doesn't reach the console (the plugin runs in its own isolate). Log to a file while debugging. Crashes show on the analysis server's diagnostics "plugins" page.
- Restart the analysis server after any change to the plugin or its config.
- More rules worth writing the same way: no `package:flutter` in `core`, no `locator` calls outside Pages and the composition root, no `Colors.`/`Color(0x…)` in feature code, no `firebase_*` imports outside adapters.
- Test rules with `analyzer_testing` (`^0.4.3` on Dart 3.11; its `AnalysisRuleTest` base class). The analysis_server_plugin docs on writing rules and tests cover it.

## Service adapters

The contracts live in `acme_core`; these adapters live in the app. Verified against firebase_core 5.1.0, firebase_remote_config 7.0.1 and connectivity_plus 7.3.2 (the latest releases that support Flutter 3.41).

```dart
// packages/core/lib/src/services/feature_flags.dart (continued)
/// Source of raw values (remote config, a debug menu, a test map).
abstract interface class FlagSource {
  Future<void> init();
  bool? valueFor(String key);
  Stream<void> get updates;
}

final class FeatureFlagsService implements FeatureFlags {
  FeatureFlagsService(this._source);
  final FlagSource _source;

  @override
  bool isEnabled(Flag flag) => _source.valueFor(flag.key) ?? flag.defaultValue;

  @override
  Stream<void> get changes => _source.updates;
}

/// In-memory source for tests, previews and the debug menu.
final class InMemoryFlagSource implements FlagSource {
  InMemoryFlagSource([Map<String, bool>? values]) : _values = {...?values};
  final Map<String, bool> _values;
  final _updates = StreamController<void>.broadcast();

  @override
  Future<void> init() async {}

  @override
  bool? valueFor(String key) => _values[key];

  @override
  Stream<void> get updates => _updates.stream;

  void set(Flag flag, {required bool enabled}) {
    _values[flag.key] = enabled;
    _updates.add(null);
  }

  Future<void> dispose() => _updates.close();
}
```

```dart
// apps/acme_app/lib/app/services/remote_config_flag_source.dart
/// Vendor SDK stays in the app; features only see `FeatureFlags`.
final class RemoteConfigFlagSource implements FlagSource {
  RemoteConfigFlagSource(this._remoteConfig);
  final FirebaseRemoteConfig _remoteConfig;
  final _updates = StreamController<void>.broadcast();
  StreamSubscription<RemoteConfigUpdate>? _subscription;

  @override
  Future<void> init() async {
    await _remoteConfig.setConfigSettings(RemoteConfigSettings(
      fetchTimeout: const Duration(seconds: 5),
      minimumFetchInterval: const Duration(hours: 1),
    ));
    await _remoteConfig.setDefaults({for (final f in Flag.values) f.key: f.defaultValue});
    // Activate what was fetched last session; fetch fresh values in the background.
    await _remoteConfig.activate();
    unawaited(_remoteConfig.fetch().catchError((Object _) {}));
    _subscription = _remoteConfig.onConfigUpdated.listen((_) async {
      await _remoteConfig.activate();
      _updates.add(null);
    });
  }

  @override
  bool? valueFor(String key) => _remoteConfig.getBool(key);

  @override
  Stream<void> get updates => _updates.stream;

  Future<void> dispose() async {
    await _subscription?.cancel();
    await _updates.close();
  }
}
```

Activating live updates (`onConfigUpdated` → `activate`) mid-session changes flags under the user. If a flag gates a whole flow, read it once when the flow starts. Values fetched in the background are otherwise applied on the next launch.

```dart
// apps/acme_app/lib/app/services/connectivity_plus_service.dart
final class ConnectivityPlusService implements ConnectivityService {
  ConnectivityPlusService(this._connectivity);
  final Connectivity _connectivity;
  final _online = StreamController<bool>.broadcast();
  StreamSubscription<List<ConnectivityResult>>? _subscription;
  bool _isOnline = true;

  /// Async init: the first value is known before any feature asks.
  Future<ConnectivityPlusService> init() async {
    _isOnline = _hasNetwork(await _connectivity.checkConnectivity());
    _subscription = _connectivity.onConnectivityChanged.listen((results) {
      final online = _hasNetwork(results);
      if (online == _isOnline) return;
      _isOnline = online;
      _online.add(online);
    });
    return this;
  }

  @override
  bool get isOnline => _isOnline;

  @override
  Stream<bool> get onlineChanges => _online.stream;

  Future<void> dispose() async {
    await _subscription?.cancel();
    await _online.close();
  }

  static bool _hasNetwork(List<ConnectivityResult> results) =>
      results.any((r) => r != ConnectivityResult.none);
}
```

"Has a network interface" isn't "the API is reachable". Treat `isOnline == false` as a hint for UI (an offline banner, deferring sync), and still handle request failures.

```dart
// apps/acme_app/lib/app/services/logging_analytics_service.dart
/// Debug/staging implementation. Production registers a Firebase/Amplitude adapter instead.
final class LoggingAnalyticsService implements AnalyticsService {
  static final _log = Logger('analytics');

  @override
  Future<void> logEvent(AnalyticsEvent event) async => _log.fine('${event.name} ${event.parameters}');

  @override
  Future<void> setUserId(String? id) async => _log.fine('user set: ${id != null}');
}
```

Choose the implementation per flavor in `setupLocator` (flavors-config-skill's `AppConfig`). Tests register fakes: `locator.registerSingleton<FeatureFlags>(FeatureFlagsService(InMemoryFlagSource({'newCheckout': true})))`, and call `await locator.reset()` in `tearDown`.
