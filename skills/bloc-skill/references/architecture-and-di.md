# Architecture & dependency injection

## Layers and responsibilities

| Layer | Contains | Knows about |
|---|---|---|
| Presentation | Pages, Views, widgets, Blocs/Cubits | Repositories, models |
| Data | Models, exceptions/failures, repositories, API/WebSocket/DB data sources | HTTP/socket/storage packages |

There is **no domain layer and no abstract repository interfaces**. A repository is a single concrete class in `data/`. Blocs depend on repositories, never on data sources directly. Repositories combine data sources, parse JSON into models, cache, and translate low-level exceptions into typed exceptions.

Don't write `abstract class TodosRepository` + `TodosRepositoryImpl`. Every Dart class is already an implicit interface, so tests mock the concrete class (`class _MockTodosRepository extends Mock implements TodosRepository {}`). Add an abstraction only when there are genuinely two production implementations (e.g. a REST and a Firebase backend selected by flavor).

## Errors: typed failures, not strings

```dart
// data/todos_exception.dart
enum TodosFailure { network, unauthorized, notFound, unknown }

class TodosException implements Exception {
  const TodosException(this.failure, [this.cause]);
  final TodosFailure failure;
  final Object? cause;
}
```

```dart
// data/todos_repository.dart
class TodosRepository {
  TodosRepository({required ApiClient client}) : _client = client;
  final ApiClient _client;

  Future<List<Todo>> fetchTodos() async {
    try {
      final json = await _client.get('/todos');
      return (json as List).map((e) => Todo.fromJson(e as Map<String, dynamic>)).toList();
    } on ApiException catch (e) {
      throw TodosException(switch (e.type) {
        ApiErrorType.network || ApiErrorType.timeout => TodosFailure.network,
        ApiErrorType.unauthorized => TodosFailure.unauthorized,
        ApiErrorType.notFound => TodosFailure.notFound,
        _ => TodosFailure.unknown,
      }, e);
    }
  }
}
```

`ApiClient` is the app's HTTP wrapper. It returns decoded JSON and throws only `ApiException`, whose `type` is an `ApiErrorType` (`network`, `timeout`, `unauthorized`, `notFound`, ...). Socket and timeout errors are already mapped, so repositories don't catch `SocketException`. If the project's client differs, map its errors here the same way. `dio-networking-skill`, if installed, has a full implementation.

The bloc stores the `TodosFailure` enum in state, and the **UI** maps it to a localized message. That keeps blocs free of Flutter and l10n, and lets tests assert on stable values.

A `Result<T>` / `Either` return type is also fine if the project already uses one. Don't introduce it into a codebase that throws.

## DI strategy: everything comes from the locator

The project has one get_it instance, `locator`, declared in `app/di/locator.dart`. No `BlocProvider`/`RepositoryProvider` in the widget tree.

| What | Registration | Who closes it |
|---|---|---|
| Services/clients (`ApiClient`, `RealtimeClient`, storage, analytics) | `registerLazySingleton` (+ `dispose:`), or `registerSingletonAsync` for async init | the locator |
| Repositories | `registerLazySingleton` | the locator |
| Screen/flow blocs and cubits | `registerFactory` / `registerFactoryParam` | the Page `State` that resolved it, in `dispose()` |
| App-scoped blocs (`AuthBloc`, `ThemeCubit`, `LocaleCubit`, `ConnectivityCubit`) | `registerLazySingleton(..., dispose: (b) => b.close())` | the locator, **never** a Page |

The two bloc rows must never be confused. A Page that closes a singleton bloc breaks every later screen ("Cannot add new events after calling close"). A Page whose feature bloc is a singleton shows stale data from the last visit and keeps its streams running in the background.

> If the project has the `get-it-expert` skill installed, defer to it for advanced get_it features (scopes, async init ordering, `allReady`).

### locator.dart

Register everything by hand in one file. Don't use `injectable`: plain registrations stay readable, need no build step, and keep the whole object graph visible in one place.

```dart
// app/di/locator.dart
final locator = GetIt.instance;

Future<void> setupLocator({required AppConfig config}) async {
  locator
    ..registerSingleton<AppConfig>(config)
    // storage + network (your auth and HTTP layers; see auth-session-skill / dio-networking-skill if installed)
    ..registerSingletonAsync<SecureStorage>(() async {
      final storage = SecureStorage();
      await storage.init(); // wipes the Keychain after a reinstall, before any token read
      return storage;
    })
    ..registerLazySingleton<TokenStorage>(() => TokenStorage(locator()))
    ..registerLazySingleton<ApiClient>(
      () => ApiClient(createDio(
        config: config,
        tokens: locator(),
        onSessionExpired: () => locator<AuthRepository>().sessionExpired(),
      )),
      dispose: (c) => c.close(),
    )
    ..registerLazySingleton<RealtimeClient>(
      () => RealtimeClient(uri: config.wsUri, tokenProvider: locator<TokenStorage>().readAccessToken),
      dispose: (c) => c.dispose(),
    )
    // repositories
    ..registerLazySingleton<AuthRepository>(
      () => AuthRepository(client: locator(), tokens: locator()),
      dispose: (r) => r.dispose(),
    )
    ..registerLazySingleton<UserRepository>(
      () => UserRepository(client: locator()),
      dispose: (r) => r.dispose(),
    )
    ..registerLazySingleton<TodosRepository>(() => TodosRepository(client: locator()))
    ..registerLazySingleton<ChatRepository>(() => ChatRepository(api: locator(), realtime: locator()))
    // app-scoped blocs: singletons, closed by the locator only
    ..registerLazySingleton<AuthBloc>(
      () => AuthBloc(authRepository: locator(), userRepository: locator())
        ..add(const AuthEvent.subscriptionRequested()),
      dispose: (b) => b.close(),
    )
    ..registerLazySingleton<ThemeCubit>(ThemeCubit.new, dispose: (c) => c.close())
    // screen blocs: factories, closed by the Page that created them
    ..registerFactory<TodosBloc>(() => TodosBloc(repository: locator()))
    ..registerFactory<TodosCubit>(() => TodosCubit(repository: locator())) // same rules for cubits
    ..registerFactoryParam<ChatBloc, String, void>(
      (roomId, _) => ChatBloc(repository: locator(), roomId: roomId),
    );

  await locator.allReady(); // SecureStorage.init() has finished
}
```

Group registrations with comments as above. When the file grows, split it into one function per feature (`_registerTodos()`, `_registerChat()`) called from `setupLocator`, still in `app/di/`.

## Bootstrap

```dart
// app/bootstrap.dart (minimal; add crash reporting here, e.g. observability-skill if installed)
Future<void> bootstrap(Future<Widget> Function() builder, {required AppConfig config}) async {
  WidgetsFlutterBinding.ensureInitialized();
  Bloc.observer = const AppBlocObserver();
  await setupLocator(config: config);
  runApp(await builder());
}

// main.dart: one entrypoint for all flavors (AppConfig built from --dart-define values)
void main() => bootstrap(() async => const App(), config: AppConfig.fromEnvironment());
```

Global error handlers (`FlutterError.onError`, `PlatformDispatcher.instance.onError`) belong to the crash reporter setup (`observability-skill`, if installed).

## BlocObserver

```dart
class AppBlocObserver extends BlocObserver {
  const AppBlocObserver();

  static final _log = Logger('bloc'); // package:logging

  @override
  void onChange(BlocBase<dynamic> bloc, Change<dynamic> change) {
    super.onChange(bloc, change);
    _log.finer('${bloc.runtimeType}: ${change.currentState.runtimeType} -> ${change.nextState.runtimeType}');
  }

  @override
  void onError(BlocBase<dynamic> bloc, Object error, StackTrace stackTrace) {
    // Context only. A handler error is also rethrown to the zone, where the crash reporter
    // records it. Reporting here as well would send every bloc crash twice.
    _log.warning('${bloc.runtimeType} error: ${error.runtimeType}', error, stackTrace);
    super.onError(bloc, error, stackTrace);
  }
}
```

The observer sits in the app layer, so it may import Flutter. Use `onTransition` (Bloc only) for event-level tracing and `onDone` (bloc 9.1+) to measure handler durations. Log `runtimeType`, never full states: they can contain PII.

## Session-scoped dependencies

Data that must not survive logout (user repositories, socket subscriptions, caches) needs a session lifetime:

- **Option A (simplest):** repositories expose `clear()`. `AuthBloc` → `Unauthenticated` triggers clearing via a listener in the app layer, plus `HydratedBloc.storage.clear()`.
- **Option B:** use a get_it scope: `locator.pushNewScope(scopeName: 'session', init: (l) { ... })` on login, `locator.popScopesTill('session', inclusive: true)` on logout. Pages opened after login resolve the session registrations, and their blocs are closed as those Pages are disposed when the router redirects to login.

Whatever you choose, logout must dispose every authenticated Page so their factory blocs are closed. The auth redirect in ui-integration.md does this by replacing the route stack with the login route. App-scoped singleton blocs survive logout, so any user data they hold must be reset explicitly (Option A).
