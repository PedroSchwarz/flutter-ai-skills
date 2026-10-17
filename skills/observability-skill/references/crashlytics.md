# Crashlytics variant and tests

## ErrorReporter with Crashlytics

```dart
// app/observability/error_reporter.dart
class CrashlyticsErrorReporter {
  CrashlyticsErrorReporter({FirebaseCrashlytics? crashlytics})
      : _crashlytics = crashlytics ?? FirebaseCrashlytics.instance;

  final FirebaseCrashlytics _crashlytics;

  /// Call once in bootstrap, after Firebase.initializeApp.
  Future<void> install({required bool enabled}) async {
    await _crashlytics.setCrashlyticsCollectionEnabled(enabled);
    FlutterError.onError = _crashlytics.recordFlutterFatalError;
    PlatformDispatcher.instance.onError = (error, stack) {
      _crashlytics.recordError(error, stack, fatal: true);
      return true;
    };
  }

  Future<void> captureException(Object error, StackTrace? stackTrace, {String? reason}) =>
      _crashlytics.recordError(error, stackTrace, reason: reason);

  Future<void> breadcrumb(String message, {String? category, Map<String, Object?>? data}) =>
      _crashlytics.log(category == null ? message : '[$category] $message');

  Future<void> setUser(String? id) => _crashlytics.setUserIdentifier(id ?? '');
}
```

Rename it to `ErrorReporter` in a Crashlytics project. It has the same API as the Sentry version, so call sites don't change.

```dart
// bootstrap (Crashlytics)
WidgetsFlutterBinding.ensureInitialized();
await Firebase.initializeApp(options: firebaseOptionsFor(config.flavor));
final reporter = ErrorReporter();
await reporter.install(enabled: !kDebugMode);   // collection off for debug runs
Bloc.observer = const AppBlocObserver();
configureLogging(config, debug: kDebugMode);
// release builds: forward INFO+ logs as Crashlytics breadcrumbs (Crashlytics has no logging integration)
if (!kDebugMode) {
  Logger.root.onRecord.where((r) => r.level >= Level.INFO).listen((r) => reporter.breadcrumb(r.message, category: r.loggerName));
}
await setupLocator(config: config);
runApp(await builder());
```

- `recordFlutterFatalError` reports framework errors as **fatal** crashes. Use `recordFlutterError` if you want them as non-fatal.
- Crashlytics only uploads on the **next launch** after a crash. To verify the setup, call `FirebaseCrashlytics.instance.crash()` in a debug menu, then relaunch.
- Symbols: `firebase crashlytics:symbols:upload --app=<app-id> build/symbols` for obfuscated Dart. iOS dSYMs go through the Crashlytics run script build phase.
- `SEVERE` logs aren't sent as events automatically here. Call `reporter.captureException` where you'd want an event.

## Tests

Mock `ErrorReporter` with mocktail wherever code reports on purpose:

```dart
class _MockErrorReporter extends Mock implements ErrorReporter {}
when(() => reporter.captureException(any(), any(), reason: any(named: 'reason'))).thenAnswer((_) async {});
```

The scrubber:

```dart
  test('scrub removes auth headers and query', () {
    final event = SentryEvent(
      request: SentryRequest(
        url: 'https://api.test/me',
        headers: {'Authorization': 'Bearer t', 'Accept': 'json', 'cookie': 'c'},
        queryString: 'token=1',
      ),
    );
    final out = scrubEvent(event)!;
    expect(out.request!.headers, {'Accept': 'json'});
    expect(out.request!.queryString, isNull);
  });
```

The observer (no double report, warning only):

```dart
  test('handler error: observer logs a warning, the zone gets the error once', () async {
    Bloc.observer = const AppBlocObserver();
    Logger.root.level = Level.ALL;
    final records = <LogRecord>[];
    final sub = Logger.root.onRecord.listen(records.add);
    final uncaught = <Object>[];
    await runZonedGuarded(() async {
      final bloc = _Failing()..add(1);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await bloc.close();
    }, (e, _) => uncaught.add(e));
    await sub.cancel();
    expect(uncaught.single, isA<TypeError>());
    expect(records.where((r) => r.level == Level.WARNING && r.loggerName == 'bloc'), hasLength(1));
    expect(records.where((r) => r.level >= Level.SEVERE), isEmpty);
  });
```

`runZonedGuarded` stands in for `PlatformDispatcher.onError` here: the bloc rethrows the handler error to the zone, which proves the global handler (not the observer) is what reports it.
