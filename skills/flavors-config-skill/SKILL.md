---
name: flavors-config-skill
description: Build flavors and environment configuration for Flutter (development/staging/production). Covers native flavors (Android productFlavors, iOS/macOS schemes and build configurations) for app id, name, icon and Firebase project; `--dart-define-from-file` JSON per flavor read into a typed AppConfig; the `appFlavor` constant; per-flavor assets; launch configs and CI commands; and keeping secrets out of the binary. Use when adding or fixing flavors/environments, switching API base URLs per build, separate dev/prod app ids or Firebase projects, `--flavor`, `--dart-define`, `String.fromEnvironment`, or an "AppConfig".
---

# Flavors and AppConfig

Read the project first (`android/app/build.gradle(.kts)`, `ios/Runner.xcodeproj` schemes, `main*.dart`, existing config files) and **extend what exists**. `AppConfig` is a plain class, so it works with any DI or state management: pass it to whatever builds the HTTP client, the crash reporter and the rest at startup.

## Two layers, one flavor name

| Layer | Controls | Mechanism |
|---|---|---|
| **Native flavor** | application id / bundle id, app name, icon, `google-services.json` / `GoogleService-Info.plist`, signing | Android `productFlavors`, Xcode build configurations + schemes, selected by `--flavor <name>` |
| **Dart config** | API/WebSocket URLs, feature switches, logging, public keys (Sentry DSN) | `--dart-define-from-file=config/<name>.json`, read once into `AppConfig` |

The flavor name is **identical everywhere**: Gradle flavor, Xcode scheme, `FLAVOR` in the JSON, and the `Flavor` enum. Use `development`, `staging` and `production`.

```bash
flutter run   --flavor development --dart-define-from-file=config/development.json
flutter build appbundle --flavor production --dart-define-from-file=config/production.json
flutter build ipa       --flavor production --dart-define-from-file=config/production.json
flutter test  --dart-define-from-file=config/development.json   # only tests that read AppConfig.fromEnvironment
```

`--flavor` is supported on **Android, iOS and macOS** only (the flutter tool rejects it for web, Windows and Linux). There, the define file alone selects the environment, which is why `FLAVOR` lives in the JSON too.

## Rules

1. **One `main.dart`.** It calls `bootstrap(() async => const App(), config: AppConfig.fromEnvironment())`. No `main_development.dart` copies that drift apart. Flavor-specific *startup* code (e.g. a debug menu) branches on `config.flavor`.
2. **Read defines in exactly one place**, `AppConfig.fromEnvironment()`, using `const String.fromEnvironment(...)`. Everything else receives `AppConfig` through the locator. Never call `String.fromEnvironment` deep in a feature.
3. **Fail fast.** A missing or empty required define throws at startup with the exact command to fix it, instead of silently hitting an empty base URL.
4. **Cross-check `appFlavor`.** Flutter sets `appFlavor` (from `package:flutter/services.dart`) from `--flavor`. If it's non-null, it must equal `FLAVOR` from the JSON. That catches `--flavor production` with the dev config.
5. **Nothing in a define file is secret.** Values are compiled into the binary and are trivially extractable. Public identifiers are fine: base URLs, a Sentry DSN, a Firebase config, a Maps key restricted by app id. Private keys and server secrets belong on the server.
6. **Commit `config/development.json`, `staging.json` and `production.json`** with non-secret values. For per-developer overrides (a local API), use `config/*.local.json` in `.gitignore`. CI uses the committed files, or writes the file from CI variables.
7. **Production hardening is in code, not in a JSON flag someone might flip.** For example, `logHttp: logHttp && flavor != Flavor.production`.
8. **Distinct application ids per flavor** (`.dev`, `.stg` suffixes) so all three install side by side, each with its own name ("MyApp Dev") and a visibly different icon.
9. **One Firebase (and Sentry environment) per flavor.** Never send development crashes or analytics to the production project (see references/native-setup.md).
10. **Tests construct `AppConfig` directly** (`AppConfig(flavor: Flavor.development, apiUrl: ..., wsUri: ...)`). Only one config test runs with `--dart-define-from-file`.

## AppConfig

```dart
// app/config/app_config.dart
enum Flavor { development, staging, production }

/// Build-time configuration. Values come from `--dart-define-from-file=config/<flavor>.json`
/// and are compiled into the binary: never put secrets here.
final class AppConfig {
  const AppConfig({
    required this.flavor,
    required this.apiUrl,
    required this.wsUri,
    this.logHttp = false,
    this.sentryDsn,
  });

  factory AppConfig.fromEnvironment() {
    const flavorName = String.fromEnvironment('FLAVOR');
    const apiUrl = String.fromEnvironment('API_URL');
    const wsUrl = String.fromEnvironment('WS_URL');
    const logHttp = bool.fromEnvironment('LOG_HTTP');
    const sentryDsn = String.fromEnvironment('SENTRY_DSN');

    final flavor = Flavor.values.asNameMap()[flavorName];
    if (flavor == null || apiUrl.isEmpty || wsUrl.isEmpty) {
      throw StateError(
        'Missing build config (FLAVOR=$flavorName). '
        'Run with --flavor <name> --dart-define-from-file=config/<name>.json',
      );
    }
    // --flavor (Android/iOS/macOS) sets appFlavor; it must agree with the define file.
    if (appFlavor != null && appFlavor != flavor.name) {
      throw StateError('--flavor $appFlavor does not match FLAVOR=${flavor.name} in the define file');
    }
    return AppConfig(
      flavor: flavor,
      apiUrl: Uri.parse(apiUrl),
      wsUri: Uri.parse(wsUrl),
      logHttp: logHttp && flavor != Flavor.production,
      sentryDsn: sentryDsn.isEmpty ? null : sentryDsn,
    );
  }

  final Flavor flavor;
  final Uri apiUrl;
  final Uri wsUri;
  final bool logHttp;
  final String? sentryDsn;

  bool get isProduction => flavor == Flavor.production;
}
```

```json
// config/development.json
{
  "FLAVOR": "development",
  "API_URL": "https://api.dev.example.com",
  "WS_URL": "wss://api.dev.example.com/ws",
  "LOG_HTTP": true
}
```

- Define values are strings, booleans or numbers in JSON. Read them with `String.fromEnvironment`, `bool.fromEnvironment` or `int.fromEnvironment`, and use `bool.hasEnvironment('X')` to tell "absent" from "empty".
- The same keys are also available to native code. On Android, Gradle can read them from the `dart-defines` project property (base64-encoded). Prefer native flavor settings for native values instead of parsing defines.

## Bootstrap

```dart
// main.dart
void main() => bootstrap(() async => const App(), config: AppConfig.fromEnvironment());
```

`bootstrap` hands `config` to the DI setup first (get_it: `registerSingleton<AppConfig>(config)`; Riverpod: `ProviderScope(overrides: [appConfigProvider.overrideWithValue(config)])`), so the HTTP client, the WebSocket client and the crash reporter all read the same instance.

## Developer ergonomics

```jsonc
// .vscode/launch.json
{
  "version": "0.2.0",
  "configurations": [
    { "name": "development", "request": "launch", "type": "dart", "program": "lib/main.dart",
      "args": ["--flavor", "development", "--dart-define-from-file", "config/development.json"] },
    { "name": "staging", "request": "launch", "type": "dart", "program": "lib/main.dart",
      "args": ["--flavor", "staging", "--dart-define-from-file", "config/staging.json"] },
    { "name": "production", "request": "launch", "type": "dart", "program": "lib/main.dart", "flutterMode": "release",
      "args": ["--flavor", "production", "--dart-define-from-file", "config/production.json"] }
  ]
}
```

Android Studio: one run configuration per flavor, with "Build flavor" set and `--dart-define-from-file=...` in "Additional run args". A `Makefile` or `justfile` with `run-dev` and `build-prod` targets keeps the long commands out of people's heads.

## Per-flavor assets

```yaml
flutter:
  assets:
    - assets/images/
    - path: assets/debug/
      flavors: [development, staging]   # not bundled into production
```

## Pitfalls checklist

- Several `main_*.dart` files with diverging setup.
- `String.fromEnvironment` called without `const`. It then reads nothing at runtime on some platforms. Always use `const`.
- Secrets in define files or in Dart code.
- Mismatched names (`dev` in Gradle, `development` in the scheme), which makes `flutter run --flavor` fail or pick the wrong config.
- A forgotten `--dart-define-from-file`, which fails fast thanks to the `StateError`.
- One Firebase project shared by all flavors.
- The same app id across flavors, so dev builds overwrite the store build on testers' phones.

## References

- `references/native-setup.md`: Android `productFlavors` (Kotlin DSL), app name and icons per flavor, iOS/macOS build configurations, schemes and bundle ids, per-flavor Firebase files and `flutterfire configure`, signing, and CI commands.

Optional, if installed: `dio-networking-skill` (uses `apiUrl`/`logHttp`), `observability-skill` (uses `sentryDsn`/`flavor`).
