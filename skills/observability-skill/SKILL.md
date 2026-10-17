---
name: observability-skill
description: Error reporting, logging and diagnostics for production Flutter apps. Covers crash reporting with Sentry (sentry_flutter 9) or Firebase Crashlytics, the bootstrap error handlers (FlutterError.onError, PlatformDispatcher.onError, isolate errors), structured logging with package:logging, a BlocObserver that adds context without double-reporting, PII scrubbing, user context, dio breadcrumbs, release/environment tagging, and debug symbol upload for obfuscated builds. Use when setting up or reviewing crash reporting, logging, error handling in bootstrap, BlocObserver, "errors are reported twice", missing stack traces, or privacy of reported data.
---

# Observability

This skill builds on `bloc-skill` (`bootstrap`, `AppBlocObserver`), `flavors-config-skill` (`AppConfig.sentryDsn`, `flavor`), `dio-networking-skill` and `auth-session-skill` (user context). **Match the reporter the project already uses.** If there's none, prefer Sentry (one SDK for errors, breadcrumbs, performance and release health). Use Crashlytics if the app is already all-in on Firebase.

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
2. **`BlocObserver.onError` adds context, it doesn't capture.** An error thrown in a bloc event handler reaches `onError` **and** is rethrown to the zone, where `PlatformDispatcher.onError` catches it (verified). Capturing in the observer reports every bloc crash twice. Log at `WARNING`, which becomes a breadcrumb. Never use `SEVERE` there, because `sentry_logging` turns `SEVERE` into a second event.
3. **One `ErrorReporter` class** wraps the SDK. Everything else depends on it, and it's a concrete class (bloc-skill: no interfaces). Switching vendor touches one file, and tests mock it with mocktail. With no DSN (local builds, CI, tests), it's a no-op.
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
7. **Don't report handled HTTP errors.** Set `captureFailedRequests = false`, because repositories map them to typed failures. Report only what's truly unexpected, e.g. a `TypeError` from malformed JSON, which escapes the bloc handler and is caught globally.
8. **Tag every event** with `environment = config.flavor.name` and the release (`name@version+build`, set automatically from the app's version). Development errors must never pollute production dashboards. Use one DSN or Firebase project per flavor (flavors-config-skill).
9. **Symbolicate obfuscated builds.** Store builds use `--obfuscate --split-debug-info=build/symbols`. Upload those symbols plus the iOS dSYMs for each release (`sentry_dart_plugin`, or `firebase crashlytics:symbols:upload`). Otherwise stack traces are unreadable.
10. **Performance tracing is sampled.** Use `tracesSampleRate` 1.0 in development and around 0.1 in production. Add `SentryNavigatorObserver()` to `GoRouter(observers: [...])` and `dio.addSentry()` as the **last** step of `createDio` for HTTP spans and breadcrumbs.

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
  WidgetsFlutterBinding.ensureInitialized();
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
- Initialize Firebase (if used) before `setupLocator`, inside `start`.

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

## BlocObserver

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

Set it in bootstrap with `Bloc.observer = const AppBlocObserver();`. It replaces the simpler observer in bloc-skill. Combine it with other observers via `MultiBlocObserver` (bloc 9.2+).

## User context

```dart
// in the auth BlocListener of the App State (auth-session-skill), next to the cleanup
listener: (_, state) => switch (state) {
  Authenticated(:final user) => locator<ErrorReporter>().setUser(user.id),
  Unauthenticated() => locator<ErrorReporter>().setUser(null),
  AuthUnknown() => null,
},
```

## Pitfalls checklist

- Capturing in `BlocObserver.onError`, or logging `SEVERE` there, so every bloc crash is reported twice.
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
