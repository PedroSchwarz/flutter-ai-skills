---
name: foundation-architecture-skill
description: Staff-level foundation work for Flutter apps that many features and teams build on (Flutter 3.41). Covers pub workspaces monorepos with dependency direction rules and melos 8, feature module boundaries, a shared widget kit, an app service layer (interfaces with vendor adapters, async init order with get_it, disposal, no god services), lint policy with custom analyzer plugin rules, ADRs, build-vs-buy package checks and a foundation PR checklist. Use when splitting a growing app into packages, setting up a monorepo, designing shared widgets or a UI kit, adding app-wide services, defining feature boundaries, writing architecture lint rules, choosing a package or writing an ADR. Trigger on monorepo, pub workspace, resolution workspace, melos, packages/, feature module, ui kit, shared widgets, widgetbook, service layer, feature flags, analysis_options, very_good_analysis, analyzer plugin, ADR.
---

# Foundation architecture

Foundation code is what every other team imports, so its mistakes are multiplied. Bias toward **small, boring, reversible** decisions, and write down the ones that aren't reversible (ADR below).

Before changing anything, read the root `pubspec.yaml`, `analysis_options.yaml`, the bootstrap/locator files and one existing feature. **Match what's there.** Split into packages only when a rule below asks for it.

## Package baseline (verified Nov 2026, Flutter 3.41.9 / Dart 3.11.5)

```yaml
# root pubspec.yaml dev_dependencies
melos: ^8.10.1               # optional; config lives in the root pubspec (melos.yaml was removed in 7.0)
very_good_analysis: ^10.2.0  # 11.x needs Dart 3.13
# or: flutter_lints: ^6.0.0
yaml: ^3.1.3                 # for tool/check_dependencies.dart

# per package, as used
get_it: ^9.3.0
go_router: ^17.5.0           # 18.x needs Flutter 3.44
widgetbook: ^3.23.0          # catalog app only; 3.24+ needs Flutter 3.44
widgetbook_annotation: ^3.11.0
widgetbook_generator: ^3.24.0   # dev, with build_runner ^2.15.0

# tools/<app>_lints (analyzer plugin, NOT a workspace member). Bump all "needs 3.44/3.13" pins together.
analysis_server_plugin: ^0.3.24
analyzer: ^14.5.0            # 14.6+ needs Dart 3.13
```

## When to split into packages

| Stay one package (`lib/features/<x>/`) | Move to a pub workspace |
|---|---|
| One team, one app | Several teams, or two apps sharing code |
| Boundaries hold through review and the lint rule below | Boundaries keep breaking and need the compiler (pubspec deps) to enforce them |
| Analyze/test runs are fast | You want to analyze/test only the packages a PR touched |

A single package with `lib/core`, `lib/ui`, `lib/data`, `lib/features/<x>` and the cross-feature lint gets most of the benefit. Don't create a package per feature for one team "for later".

## Rules

1. **Dependencies point one way:** `app → features → (data, ui, core)`, `data → core`. `ui` and `core` depend on no internal package. A **feature never depends on another feature**, in `pubspec.yaml` or by import.
2. **`core` is pure Dart.** Service contracts, typed flags, the route contract, `locator`. No Flutter, no vendor SDKs (Firebase, Sentry, Amplitude), so it's testable with `dart test` and reusable in CLIs/servers.
3. **Vendor SDKs live in adapters in the app (or one `*_adapters` package)** behind a `core` interface. Features never import `firebase_*`, `connectivity_plus`, `sentry_*`.
4. **Each package exports one public library** (`lib/feature_todos.dart`), and everything else lives in `lib/src/`. Importing another package's `src/` is a lint error (`implementation_imports`).
5. **A feature's public API is registration plus routes:** `TodosFeature.register(locator)` and `TodosFeature.routes`. Pages, blocs and widgets stay private.
6. **Cross-feature communication goes through `data`/`core`:** a shared repository stream for state (`UserRepository.user`), the `AppRoutes` path contract for navigation. Never import another feature's Page or bloc.
7. **The app is the composition root.** It registers foundation services, calls each feature's `register`, concatenates feature routes, and owns `bootstrap`. Nothing else knows about every feature.
8. **Interfaces only where there are two real implementations.** A vendor adapter plus a fake/no-op counts. Plain repositories stay concrete classes (bloc-skill's rule): mocktail mocks them directly.
9. **Services are narrow and single-purpose:** `AnalyticsService`, `FeatureFlags`, `ConnectivityService`, not `AppService` with 40 methods. If a service's constructor takes more than about four dependencies, split it.
10. **Async init is declared, not ordered by hand:** `registerSingletonAsync` + `dependsOn`, then `await locator.allReady(timeout: ...)`. Every long-lived service has a `dispose:`.
11. **Shared widgets take data and callbacks only.** No blocs, repositories, `locator`, l10n lookups or analytics calls inside `ui`. Colors, text and spacing come from theme tokens (theming-skill).
12. **The kit grows by variants and slots, not booleans.** An enum or named constructor for each visual variant, a `Widget?` slot for custom content. A fourth `bool showX` parameter means a new component or a slot is needed.
13. **Every shared component ships with** a widget test, a golden in light and dark, and a preview or widgetbook use case.
14. **Lint policy is one root `analysis_options.yaml`** that every package includes. Architecture rules are enforced by tooling (the analyzer plugin and `tool/check_dependencies.dart`), not only by review.
15. **Irreversible or cross-team decisions get an ADR** before the PR merges: new package, new layer, state management or DI change, new SDK.

## Workspace layout

```
pubspec.yaml               # workspace root: `workspace:` list, melos config, shared dev tools
analysis_options.yaml      # the one lint policy
tool/check_dependencies.dart
apps/
  acme_app/                # composition root: bootstrap, locator, router, vendor adapters
  widgetbook/              # catalog app for the ui kit (optional)
packages/
  core/      (acme_core)   # pure Dart: contracts, flags, AppRoutes, locator
  design_system/ (acme_ui) # tokens, theme, components, previews, goldens
  data/      (acme_data)   # models, API client, repositories (shared state)
  features/
    todos/   (feature_todos)
    profile/ (feature_profile)
tools/acme_lints/          # analyzer plugin; outside the workspace (see workspaces.md)
docs/adr/                  # decision records
```

Prefix package names (`acme_*`, `feature_*`) so they never collide with pub.dev names, and so lint rules can match on them. Root and member pubspecs, globs, overrides, melos and CI are in [workspaces.md](references/workspaces.md).

## Feature module

```dart
// packages/features/todos/lib/feature_todos.dart
/// Public API of the todos feature: registration and routes. Everything else is in src/.
library;

export 'src/todos_feature.dart';
```

```dart
// packages/features/todos/lib/src/todos_feature.dart
abstract final class TodosFeature {
  /// Called once from the app's setupLocator, after foundation services are registered.
  static void register(GetIt locator) {
    locator.registerFactory<TodosCubit>(() => TodosCubit(users: locator()));
  }

  static List<RouteBase> get routes => [
        GoRoute(
          name: TodosPage.routeName,
          path: TodosPage.routePath,
          builder: (_, _) => const TodosPage(),
        ),
      ];
}
```

Inside the feature, everything follows bloc-skill (Page-owned blocs from `locator`, freezed states, child widgets with callbacks). The only change in a workspace is that `locator` comes from `acme_core` (`final GetIt locator = GetIt.instance;`) instead of `app/di/`. With Riverpod, the feature exports its route list and any `overrides` instead of `register`.

### Cross-feature navigation and state

```dart
// packages/core/lib/src/navigation/app_routes.dart
/// Route contract for cross-feature navigation. Features register these paths and navigate
/// to other features only through them, never by importing another feature's Page.
abstract final class AppRoutes {
  static const todos = '/todos';
  static const profilePattern = '/profile/:userId';
  static String profile(String userId) => '/profile/$userId';
}
```

A Page sets `static const String routePath = AppRoutes.todos;`, and navigates with `context.push(AppRoutes.profile(user.id))`. Only **entry** routes go in `AppRoutes`. Routes internal to a feature stay as the Page's own constants.

Shared state (the current user, the cart) lives in a `data` repository exposing a stream (rxdart-repository-skill). The profile feature writes through `UserRepository.rename`, the todos feature's cubit listens to `UserRepository.user`, and neither knows the other exists.

```dart
// apps/acme_app/lib/app/router.dart
/// The app composes feature routes; features never list each other's routes.
GoRouter createRouter() => GoRouter(
      initialLocation: AppRoutes.todos,
      routes: [
        ...TodosFeature.routes,
        ...ProfileFeature.routes,
      ],
    );
```

Auth redirects and `refreshListenable` stay in the app's router (bloc-skill ui-integration.md, auth-session-skill).

## Service layer

```dart
// packages/core/lib/src/services/analytics_service.dart
abstract interface class AnalyticsService {
  Future<void> logEvent(AnalyticsEvent event);
  Future<void> setUserId(String? id);
}

/// Typed events: no free-form strings at call sites, one place to review for PII.
sealed class AnalyticsEvent {
  const AnalyticsEvent(this.name);
  final String name;
  Map<String, Object> get parameters => const {};
}
// final class ScreenViewed extends AnalyticsEvent { ... } — one subclass per event
```

```dart
// packages/core/lib/src/services/feature_flags.dart
/// Every flag is declared here with its safe default. Removing a flag is a compile error at every use.
enum Flag {
  newCheckout(defaultValue: false),
  todoSharing(defaultValue: false);

  const Flag({required this.defaultValue});
  final bool defaultValue;
  String get key => name; // remote config key
}

abstract interface class FeatureFlags {
  bool isEnabled(Flag flag);
  Stream<void> get changes; // emits after new values are activated
}
```

`FeatureFlagsService` reads from a `FlagSource` (Firebase Remote Config in the app, `InMemoryFlagSource` in tests, previews and a debug menu) and falls back to `flag.defaultValue`. Full code, the remote config and connectivity adapters are in [workspaces.md](references/workspaces.md#service-adapters).

### Registration and init order

```dart
// apps/acme_app/lib/app/di/locator.dart
Future<void> setupLocator() async {
  // 1. Foundation services. Async ones declare their dependencies instead of relying on order.
  locator
    ..registerLazySingleton<AnalyticsService>(LoggingAnalyticsService.new)
    ..registerSingletonAsync<ConnectivityService>(
      () => ConnectivityPlusService(Connectivity()).init(),
      dispose: (s) => (s as ConnectivityPlusService).dispose(),
    )
    ..registerSingletonAsync<FlagSource>(
      () async {
        final source = RemoteConfigFlagSource(FirebaseRemoteConfig.instance);
        await source.init();
        return source;
      },
      dispose: (s) => (s as RemoteConfigFlagSource).dispose(),
    )
    ..registerSingletonWithDependencies<FeatureFlags>(
      () => FeatureFlagsService(locator()),
      dependsOn: [FlagSource],
    )
    // 2. Shared repositories.
    ..registerLazySingleton<UserRepository>(UserRepository.new, dispose: (r) => r.dispose());

  // 3. Features register their own blocs/repositories, never each other's.
  TodosFeature.register(locator);
  ProfileFeature.register(locator);

  // Bounded: a hung remote config must not keep the splash forever.
  await locator.allReady(timeout: const Duration(seconds: 8));
}
```

Bootstrap order: `WidgetsFlutterBinding.ensureInitialized()` → error handlers and logging (observability-skill) → `Firebase.initializeApp` → `setupLocator()` → `runApp`. Only what the **first frame** needs is awaited. Everything else is lazy, or starts after `runApp` (analytics after consent, background fetches). Remote config activates the last fetched values and fetches new ones in the background, so a slow network never blocks startup.

Disposal: `dispose:` on every registration that holds streams, sockets or controllers. `locator.reset()` in tests and on "delete account" runs them in reverse order. Session data follows bloc-skill's session-scope rules.

### Avoiding god services

| Smell | Fix |
|---|---|
| `AppService` / `Utils` / `Manager` with unrelated methods | One interface per capability |
| A service calls `locator<…>()` inside methods | Constructor injection; only the composition root touches `locator` (and Pages resolving their bloc) |
| A service imports a feature | Invert: the feature listens to the service's stream |
| A service holds UI state (current tab, dialogs) | Move it to the bloc of the screen that shows it |
| Logging, analytics and crash reporting in one class | Separate services; a `BlocObserver`/router observer calls each |

## Lint and analysis policy

```yaml
# analysis_options.yaml (root); each package: include: ../../analysis_options.yaml
include: package:very_good_analysis/analysis_options.yaml   # or package:flutter_lints/flutter.yaml

analyzer:
  exclude:
    - "**/*.g.dart"
    - "**/*.freezed.dart"
  language:
    strict-casts: true
    strict-raw-types: true

linter:
  rules:
    public_member_api_docs: false   # turn on for packages published outside the team
    lines_longer_than_80_chars: false

plugins:
  acme_lints:
    path: tools/acme_lints
    diagnostics:
      avoid_cross_feature_imports: true   # plugin lint rules are off until enabled here
```

- very_good_analysis is strict (`discarded_futures`, `specify_nonobvious_property_types`). In `dispose()` write `unawaited(_bloc.close());`. Adopting it on a large existing codebase: start from `flutter_lints`, then enable rules in batches with `dart fix --apply`.
- Analyzer plugins (Dart 3.10+, `analysis_server_plugin`) run in the IDE, `dart analyze` and `flutter analyze`. Restart the analysis server after changing the plugin. Suppress with `// ignore: acme_lints/avoid_cross_feature_imports`. The rule's full code is in [workspaces.md](references/workspaces.md#analyzer-plugin-avoid_cross_feature_imports). It works for both the workspace (`package:feature_x`) and the one-package layout (`package:app/features/x/`).
- The plugin catches imports. `dart run tool/check_dependencies.dart` catches the **pubspec** arrows (rule 1). Run both in CI.
- Prefer plugin rules over `custom_lint` for new rules: `custom_lint` needs its own runner and isn't the SDK's plugin system.

## Widget kit (summary)

The kit is `acme_ui` (or `lib/ui/` in one package). Components are stateless where possible, typed (enums over strings), and accessible by default (semantics, 48 dp targets, text scaling). Full API principles, `AppButton`/`EmptyState` code, goldens, `@Preview` (experimental in 3.41) and widgetbook setup are in [widget-kit.md](references/widget-kit.md).

## Decision records

Store ADRs as `docs/adr/NNNN-kebab-title.md`. They're never edited after acceptance: supersede them with a new one.

```markdown
# 0007. Split features into pub workspace packages

- Status: Proposed | Accepted | Superseded by 0012
- Date: 2026-11-26
- Deciders: <names/teams>

## Context
What forces this decision (team count, build times, boundary violations found in review). Facts and numbers.

## Decision
What we will do, in one paragraph. Include the rule it creates (e.g. "features never depend on features").

## Alternatives considered
- Option B: why not.
- Do nothing: cost of staying.

## Consequences
Good, bad and follow-up work (migrations, lint rules, docs). How we'd reverse it.
```

### Build vs buy (adding a package)

Before adding a dependency to `core`, `ui`, `data` or the app, check:

- **Need:** under ~200 lines we can own and test → write it. A protocol, crypto, a platform SDK → buy.
- **Maintenance:** last release within ~6 months, open issues answered, more than one maintainer or a company behind it, verified publisher on pub.dev.
- **Compatibility:** supports our Flutter/Dart pins (check `environment:`, many current releases need Flutter 3.44), every platform we ship, and pub workspaces (no conflicting pins with the rest of the graph).
- **License:** MIT/BSD/Apache-2.0. GPL/AGPL needs legal sign-off.
- **Cost:** app size (`flutter build appbundle --analyze-size` before and after), transitive deps (`dart pub deps`), native setup, startup cost.
- **Exit:** used behind our own interface or in one adapter, so replacing it touches one file.
- **Record:** a short ADR for anything that touches more than one feature.

## Foundation PR review checklist

- Dependency arrows: no feature→feature, nothing into `core` from Flutter or vendors, no new `src/` imports across packages. `deps:check` and the plugin are green.
- Public API: only what's needed is exported. New public members are documented. Breaking changes are listed in the PR with a migration.
- Shared widgets: tokens only (no `Colors.`, magic numbers, `TextStyle(fontSize:)`), no business logic, data + callbacks in, variants/slots instead of bool flags, semantics, a widget test, goldens (light/dark), and a preview or use case.
- Services: an interface only where there are two implementations, constructor injection, registered with `dispose:`, async init declared with `dependsOn`, nothing added to the awaited startup path without a timeout.
- Feature flags: declared in `Flag` with a safe default, plus a removal ticket.
- Analytics: typed event, no PII in parameters.
- Packages: build-vs-buy checks done, version pinned with `^`, ADR linked if it's cross-team.
- CI: analyze (with `--fatal-infos`), tests, and goldens on the pinned Flutter version.

## References (load as needed)

- [references/workspaces.md](references/workspaces.md): root and member pubspecs, globs, lockfile and overrides, migrating from one package, melos 8 scripts, CI, `tool/check_dependencies.dart`, the analyzer plugin rule, the service adapters (remote config, connectivity, analytics).
- [references/widget-kit.md](references/widget-kit.md): component API principles, `AppButton` and `EmptyState`, widget and golden tests, `@Preview` widget previews, widgetbook catalog, deprecating components.

Optional, if installed: `bloc-skill` (features internals, DI lifetimes), `theming-skill` (tokens and themes), `rxdart-repository-skill` (shared repository streams), `observability-skill` (bootstrap error handlers, logging), `flavors-config-skill` (per-flavor `AppConfig`), `accessibility-skill` and `performance-skill` (kit quality), `get-it-expert` (scopes, advanced async init).
