---
name: observability-skill
description: Error reporting, logging and diagnostics for production Flutter apps. Covers crash reporting with Sentry (sentry_flutter 9) or Firebase Crashlytics, the bootstrap error handlers (FlutterError.onError, PlatformDispatcher.onError, isolate errors), structured logging with package:logging, a BlocObserver that adds context without double-reporting and a Riverpod ProviderObserver that reports provider errors, PII scrubbing, user context, dio breadcrumbs, release/environment tagging, and debug symbol upload for obfuscated builds. Use when setting up or reviewing crash reporting, logging, error handling in bootstrap, BlocObserver, "errors are reported twice", missing stack traces, or privacy of reported data.
---

# Observability

**Match the reporter the project already uses.** If there's none, prefer Sentry (one SDK for errors, breadcrumbs, performance and release health). Use Crashlytics if the app is already all-in on Firebase.

```yaml
dependencies:
  logging: ^1.3.0
  # Sentry (choose one reporter)
  sentry_flutter: ^9.30.1   # 10.x needs Flutter >= 3.44
  sentry_logging: ^9.30.1   # logging -> breadcrumbs/events
  sentry_dio: ^9.30.1       # HTTP breadcrumbs + spans
  # or Crashlytics
  firebase_core: ^5.0.0
  firebase_crashlytics: ^6.0.0
```

Verified Oct 2026 on Flutter 3.41: sentry_flutter 10.0+ requires Flutter 3.44, so stay on 9.30.x until you upgrade Flutter. Keep all `sentry_*` packages on the **same version**.

## Fit the project first

| The project has | Do this |
|---|---|
| `flutter_bloc` | `AppBlocObserver` adds context only (**State management hooks → bloc**) |
| `flutter_riverpod` | `AppProviderObserver` **does** report (**→ Riverpod**). Provider errors never reach the global handler |
| `provider` / plain widgets | Nothing extra: errors thrown from callbacks and futures reach the global handlers |
| A config object | Read the DSN and environment name from it. Otherwise use `String.fromEnvironment('SENTRY_DSN')` and the build flavor/mode |
| dio | Optionally `dio.addSentry()` (last step of the Dio setup) for HTTP breadcrumbs and spans |
| An auth layer | Set or clear the user id where the app reacts to login and logout (**User context**) |

## What goes where

| Signal | Channel |
|---|---|
| Uncaught errors (framework, async, isolates) | crash reporter, **once**, through the global handlers |
| Bugs caught on purpose (parse error you recover from, impossible state) | `ErrorReporter.captureException` |
| Expected failures (offline, 401, validation, cancel) | **not** reported. Typed failures in state, maybe a `fine` log |
| Flow context (navigation, HTTP calls, bloc events, important actions) | breadcrumbs, from `logging` INFO+ and integrations |
| Developer diagnostics | `Logger('...').fine/finer`, console in debug only |

## Rules

1. **Every uncaught error is reported exactly once.** Install the reporter's handlers in `bootstrap` before `runApp`: `FlutterError.onError` (build, layout, paint), `PlatformDispatcher.instance.onError` (async and zone errors) and an isolate error listener. `SentryFlutter.init` installs the first two itself. Crashlytics needs them set by hand.
2. **State-management observers: know whether errors escape.**
   - **bloc:** an error thrown in an event handler reaches `BlocObserver.onError` **and** is rethrown to the zone, where `PlatformDispatcher.onError` catches it (verified). So the observer only adds context (a `WARNING`, which becomes a breadcrumb). Capturing there, or logging `SEVERE` (which `sentry_logging` turns into an event), reports every bloc crash twice.
   - **Riverpod:** a provider's error becomes `AsyncError` and is **not** rethrown to the zone (verified). `ProviderObserver.providerDidFail` must report it, skipping expected failures.
3. **One `ErrorReporter` class** wraps the SDK. Everything else depends on it. Keep it a concrete class with no interface: switching vendor touches one file, and tests mock it with mocktail. With no DSN (local builds, CI, tests), it's a no-op.
4. **Use `package:logging`, not `print`/`debugPrint`.** One `Logger('<ClassName>')` per class, as a `static final`. `Logger.root.level` is `ALL` in debug and `INFO` in release. Console output happens in debug only (`developer.log`, which shows in DevTools with levels and errors).
5. **Level discipline:**
   - `fine`/`finer`: developer noise
   - `info`: a business-relevant step (sync finished, purchase started)
   - `warning`: unexpected but handled
   - `severe`: a bug that the reporter must see

   Expected failures are never `severe`.
6. **No PII, ever.**
   - Use `sendDefaultPii = false`.
   - Set the user by **opaque id** on login (`ErrorReporter.setUser(user.id)`) and clear it on logout, from the auth cleanup listener.
   - Never log emails, names, tokens, request or response bodies, or full state objects. The observer logs `runtimeType` only.
   - Add `beforeSend` scrubbing as a safety net, and keep `attachScreenshot` off unless the screens are known to be safe.
7. **Don't report handled HTTP errors.** Set `captureFailedRequests = false`, because repositories map them to typed failures. Report only what's truly unexpected, e.g. a `TypeError` from malformed JSON, which escapes the handler and is caught globally (or by the Riverpod observer).
8. **Tag every event** with `environment = config.flavor.name` and the release (`name@version+build`, set automatically from the app's version). Development errors must never pollute production dashboards. Use one DSN or Firebase project per flavor.
9. **Symbolicate obfuscated builds.** Store builds use `--obfuscate --split-debug-info=build/symbols`. Upload those symbols plus the iOS dSYMs for each release (`sentry_dart_plugin`, or `firebase crashlytics:symbols:upload`). Otherwise stack traces are unreadable.
10. **Performance tracing is sampled.** Use `tracesSampleRate` 1.0 in development and around 0.1 in production. Add `SentryNavigatorObserver()` to `GoRouter(observers: [...])` (or `navigatorObservers`), and `dio.addSentry()` as the **last** step of the Dio setup for HTTP spans and breadcrumbs.

## ErrorReporter (Sentry)

```dart
// app/observability/error_reporter.dart
/// The only class that talks to the crash reporter. Everything else depends on this,
/// so switching to Crashlytics (or adding analytics) touches one file.
class ErrorReporter {
  const ErrorReporter({required this.enabled});

  /// False when there's no DSN (local builds, tests): calls become no-ops.
  final bool enabled;

  Future<void> captureException(Object error, StackTrace? stackTrace, {String? reason}) async {
    if (!enabled) return;
    await Sentry.captureException(
      error,
      stackTrace: stackTrace,
      withScope: reason == null ? null : (scope) => scope.setTag('reason', reason),
    );
  }

  Future<void> breadcrumb(String message, {String? category, Map<String, Object?>? data}) async {
    if (!enabled) return;
    await Sentry.addBreadcrumb(Breadcrumb(message: message, category: category, data: data));
  }

  /// Opaque id only: never email, name or phone.
  Future<void> setUser(String? id) async {
    if (!enabled) return;
    await Sentry.configureScope((scope) => scope.setUser(id == null ? null : SentryUser(id: id)));
  }
}
```

Register it in the locator (`registerSingleton<ErrorReporter>(reporter)`) and pass it where errors are caught on purpose.

## Bootstrap

```dart
// app/bootstrap.dart
Future<void> bootstrap(Future<Widget> Function() builder, {required AppConfig config}) async {
  // Sentry's binding, not WidgetsFlutterBinding: once a plain binding exists,
  // Sentry can't install its own and slow/frozen frame tracking is lost.
  SentryWidgetsFlutterBinding.ensureInitialized();
  configureLogging(config, debug: kDebugMode);
  final reporter = ErrorReporter(enabled: config.sentryDsn != null);

  Future<void> start() async {
    Bloc.observer = const AppBlocObserver();
    // await setupLocator(config: config, reporter: reporter);
    runApp(SentryWidget(child: await builder()));
  }

  if (!reporter.enabled) {
    // No reporter: still log uncaught errors instead of losing them.
    FlutterError.onError = (details) {
      FlutterError.presentError(details);
      Logger('flutter').severe(details.exceptionAsString(), details.exception, details.stack);
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      Logger('platform').severe('Uncaught', error, stack);
      return true;
    };
    return start();
  }

  await SentryFlutter.init(
    (options) {
      options
        ..dsn = config.sentryDsn
        ..environment = config.flavor.name
        ..sendDefaultPii = false // no IP, cookies, headers or user info
        ..captureFailedRequests = false // HTTP errors are handled; report unexpected ones ourselves
        ..tracesSampleRate = config.isProduction ? 0.1 : 1.0
        ..attachScreenshot = false // screenshots can contain personal data
        ..addIntegration(LoggingIntegration(minBreadcrumbLevel: Level.INFO, minEventLevel: Level.SEVERE))
        ..beforeSend = (event, hint) => scrubEvent(event);
    },
    // SentryFlutter installs FlutterError.onError and PlatformDispatcher.onError itself.
    appRunner: start,
  );

  // Errors in the root isolate that escape both handlers (e.g. from Isolate.run spawns' listeners).
  Isolate.current.addErrorListener(RawReceivePort((List<dynamic> pair) {
    final [error, stack] = pair;
    reporter.captureException(error as Object, StackTrace.fromString('$stack'), reason: 'isolate');
  }).sendPort);
}

const _sensitiveHeaders = {'authorization', 'cookie', 'set-cookie', 'x-api-key'};

@visibleForTesting
SentryEvent? scrubEvent(SentryEvent event) {
  final request = event.request;
  if (request == null) return event;
  // Defense in depth: never ship auth headers or query tokens, even if a later change enables them.
  // `headers` returns an unmodifiable copy: assign a filtered map instead of removing in place.
  request
    ..headers = {
      for (final MapEntry(:key, :value) in request.headers.entries)
        if (!_sensitiveHeaders.contains(key.toLowerCase())) key: value,
    }
    ..queryString = null;
  return event;
}
```

- `SentryWidget` enables widget-level features (user interaction breadcrumbs, optional screenshots). It wraps the root.
- The `beforeSend` scrubber assigns a filtered map, because `SentryRequest.headers` returns an **unmodifiable** copy and `remove()` on it throws (verified).
- Initialize Firebase (if used) before the DI setup, inside `start`.
- `Bloc.observer` only applies to bloc apps. With Riverpod, `builder` returns `ProviderScope(observers: [AppProviderObserver(reporter)], child: const App())`. `setupLocator` stands for whatever DI setup the project has.
- `AppConfig` only needs `flavor`, `sentryDsn` and `isProduction`. Without a config object, read them from `--dart-define` values or `kReleaseMode`.

## Logging

```dart
// app/observability/logging.dart
/// Debug builds print everything to the console (DevTools logging view).
/// Release builds keep INFO+, which sentry_logging turns into breadcrumbs (and SEVERE into events).
void configureLogging(AppConfig config, {required bool debug}) {
  Logger.root.level = debug ? Level.ALL : Level.INFO;
  if (!debug) return;
  Logger.root.onRecord.listen((r) {
    developer.log(
      r.message,
      name: r.loggerName,
      level: r.level.value,
      error: r.error,
      stackTrace: r.stackTrace,
      time: r.time,
    );
  });
}
```

```dart
class TodosRepository {
  static final _log = Logger('TodosRepository');
  // ...
  _log.info('Synced ${rows.length} todos');           // breadcrumb in release
  _log.warning('Server rejected todo $id', e);       // breadcrumb + context
  _log.severe('Unexpected payload', error, stack);  // reported as an event
}
```

## State management hooks

### bloc

```dart
// app/observability/app_bloc_observer.dart
class AppBlocObserver extends BlocObserver {
  const AppBlocObserver();

  static final _log = Logger('bloc');

  @override
  void onEvent(Bloc<dynamic, dynamic> bloc, Object? event) {
    super.onEvent(bloc, event);
    // Types only: events and states can carry user data.
    _log.fine('${bloc.runtimeType} <- ${event.runtimeType}');
  }

  @override
  void onChange(BlocBase<dynamic> bloc, Change<dynamic> change) {
    super.onChange(bloc, change);
    _log.finer('${bloc.runtimeType}: ${change.currentState.runtimeType} -> ${change.nextState.runtimeType}');
  }

  @override
  void onError(BlocBase<dynamic> bloc, Object error, StackTrace stackTrace) {
    // An error thrown in an event handler reaches this method AND is rethrown to the zone,
    // where the crash reporter records it. Capturing here too would report it twice, so this
    // only adds context: a WARNING becomes a breadcrumb, not an event.
    _log.warning('${bloc.runtimeType} error: ${error.runtimeType}', error, stackTrace);
    super.onError(bloc, error, stackTrace);
  }
}
```

Set it in bootstrap with `Bloc.observer = const AppBlocObserver();`. Combine it with other observers via `MultiBlocObserver` (bloc 9.2+).

### Riverpod

```dart
// app/observability/app_provider_observer.dart
/// Marker for typed, expected failures (offline, unauthorized, validation...).
/// Feature exceptions implement it, so they're not reported as crashes.
abstract interface class ExpectedFailure implements Exception {}

final class AppProviderObserver extends ProviderObserver {
  const AppProviderObserver(this._reporter);

  final ErrorReporter _reporter;
  static final _log = Logger('riverpod');

  @override
  void providerDidFail(ProviderObserverContext context, Object error, StackTrace stackTrace) {
    // Unlike bloc, Riverpod keeps a provider's error as AsyncError and does NOT rethrow it
    // to the zone, so the global handler never sees it: report unexpected ones here.
    if (error is ExpectedFailure) {
      _log.fine('${context.provider} failed: ${error.runtimeType}');
      return;
    }
    _log.warning('${context.provider} failed: ${error.runtimeType}', error, stackTrace);
    _reporter.captureException(error, stackTrace, reason: '${context.provider}');
  }
}
```

Register it with `ProviderScope(observers: [AppProviderObserver(reporter)], child: ...)`. Feature exceptions (`TodosException`, `AuthException`, ...) implement `ExpectedFailure`, so offline or 401 states don't flood the dashboard. Errors thrown from notifier **methods** (not `build`) go to the caller, which reaches the global handler if it doesn't catch them.

## User context

```dart
// bloc: in the app root's listener on the session state (next to the logout cleanup)
listener: (_, state) => switch (state) {
  AuthStateAuthenticated(:final user) => locator<ErrorReporter>().setUser(user.id),
  AuthStateUnauthenticated() => locator<ErrorReporter>().setUser(null),
  AuthStateUnknown() => null,
},
```

`AuthState` is the session's sealed union (unknown / authenticated / unauthenticated). Riverpod: the same switch inside `ref.listen(authStatusProvider, ...)` at the root. Anywhere else: call `setUser(id)` right after login succeeds and `setUser(null)` on logout. Always pass an opaque id, never an email.

## Pitfalls checklist

- Capturing in `BlocObserver.onError`, or logging `SEVERE` there, so every bloc crash is reported twice.
- Riverpod without a reporting `ProviderObserver`, so provider errors are never reported.
- `print` in production code, or console logging in release builds.
- Reporting offline, 401 or validation errors, which drowns real crashes.
- Emails, tokens or bodies in logs or breadcrumbs. `sendDefaultPii = true`. Screenshots of personal data.
- No environment tag, so dev crashes show up in production alerts.
- Obfuscated releases without uploaded symbols.
- Mismatched `sentry_*` package versions.
- `addSentry()` called before the adapter or interceptors are configured (it must be last).
- Mutating `event.request!.headers` in `beforeSend`, which throws because the map is unmodifiable.

## References

- `references/crashlytics.md`: the same setup with Firebase Crashlytics (reporter class, bootstrap, breadcrumbs, symbol upload), plus testing the reporter, the observer and the scrubber.

Optional, if installed: `flavors-config-skill` (DSN and environment per flavor), `dio-networking-skill`, `auth-session-skill` (where login and logout happen), `bloc-skill`.
