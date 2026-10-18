---
name: auth-session-skill
description: Authentication session for Flutter. Covers token storage with flutter_secure_storage 11 plus a shared_preferences install marker that wipes the iOS Keychain after a reinstall, an in-memory token cache, an AuthRepository exposing a ValueStream<AuthStatus>, the HTTP-layer refresh contract, session and login state with bloc/cubit or Riverpod/Provider/ValueNotifier, logout and session-expiry cleanup, and Android backup pitfalls. Use when implementing or reviewing login/logout, storing tokens or secrets, restoring a session at startup, handling an expired/rejected refresh token, Keychain/Keystore issues, or "user is still logged in after reinstall". Trigger on flutter_secure_storage, Keychain, Keystore, SharedPreferencesAsync, access token, refresh token, AuthRepository, AuthBloc, login, logout, session.
---

# Auth session

Read the project's existing auth code first, and **match its conventions**. The data layer (`SecureStorage`, `TokenStorage`, `AuthRepository`) works with any state management, DI and HTTP client. Only the UI wiring at the end depends on the project's stack, and there's a section for each common option.

```yaml
dependencies:
  flutter_secure_storage: ^11.2.0   # verified Oct 2026; Android minSdk 24
  shared_preferences: ^2.5.6        # SharedPreferencesAsync; needs Flutter >= 3.41 / Dart 3.11
  rxdart: ^0.28.0
  freezed_annotation: ^3.1.0        # AuthTokens and the bloc states
  json_annotation: ^4.9.0

dev_dependencies:
  build_runner: ^2.15.0
  freezed: ^3.2.5                   # ^4.0.0 only on Dart >= 3.13
  json_serializable: ^6.14.0
```

Models and states are freezed classes. Keep freezed's `map`/`when` helpers off in `build.yaml` (`freezed: options: {map: false, when: false}`) and use `switch` patterns. Run `dart run build_runner build -d` after changing them.

- **flutter_secure_storage 11** removed everything that was deprecated in 10: `encryptedSharedPreferences`, `sharedPreferencesName` (use `storageNamespace`), and the RSA-PKCS1 and AES-CBC ciphers. An app still on a version **older than 10** must ship a release on 10 first so existing data is migrated. Otherwise stored values are lost. `checkUpgradeStatus()` (11.1+) reports such a loss.
- Use **`SharedPreferencesAsync`** (or `SharedPreferencesWithCache`), not the legacy `SharedPreferences.getInstance()`. On Android they're different stores, so don't mix them for the same keys.

## Fit the project first

Check `pubspec.yaml` and one existing feature, then pick the matching parts:

| The project uses | Do this |
|---|---|
| `flutter_bloc` | UI wiring: **With bloc/cubit** (`AuthBloc` + `LoginCubit`) |
| `flutter_riverpod`, `provider`, or plain widgets | Same data layer. UI wiring: `references/other-state-management.md` |
| `get_it` | **Wiring with get_it** |
| Other DI (Riverpod providers, constructor injection) | In `main()`: `final storage = SecureStorage(); await storage.init();` **before** `runApp`, then build `TokenStorage` → `ApiClient` → `AuthRepository` once and provide them the project's way |
| `dio` | Implement **What the HTTP layer must do** as a `QueuedInterceptor` (notes there) |
| `http` or another client | Implement the same contract in the project's client wrapper |
| No freezed/build_runner, and adding it isn't wanted | Hand-write `==`/`hashCode` (and `toString` for `AuthTokens`), and make the states plain `sealed class` + `final class` variants with the same names |
| No `rxdart`, and adding it isn't wanted | Keep the same API (`status` stream + `currentStatus`) with a `StreamController<AuthStatus>.broadcast()` and a `_current` field. New listeners then don't get the current value automatically, so consumers must read `currentStatus` first |

## How the pieces fit

```
SecureStorage (Keychain/Keystore + install marker)
  -> TokenStorage (one JSON entry, in-memory cache)
       -> AuthInterceptor (adds the token, refreshes on 401, calls sessionExpired)
       -> AuthRepository (ValueStream<AuthStatus>: unknown / authenticated / unauthenticated)
            -> session state, app-scoped (AuthBloc / a Riverpod Notifier / ...): status + user
                 -> router redirect, app-level cleanup listener
            -> login form state, screen-scoped (LoginCubit / an autoDispose notifier / ...)
```

## Rules

1. **Wipe secure storage on a fresh install.** iOS keeps Keychain items after uninstall, but deletes UserDefaults (where shared_preferences stores data). So `SecureStorage.init()` checks a marker in shared_preferences. If it's missing, it wipes secure storage and only then writes the marker. If the app is killed in between, the next launch simply wipes again. `init()` completes **before anything reads a token** (see Bootstrap).
2. **Existing apps: avoid a one-time logout.** The first release with the marker can't tell an upgrade from a reinstall, so every existing user would be logged out once. Pass `isExistingInstall` when that's unacceptable: return true if a preference the previous version always wrote is present. A reinstall deletes those too, so it still wipes correctly. Leave it null for new apps.
3. **iOS/macOS accessibility is `first_unlock_this_device`.**
   - "ThisDeviceOnly" keeps tokens out of encrypted backups and device migration. Otherwise a restored phone gets UserDefaults **and** the tokens back, the marker exists, and the old session is silently resumed.
   - "first_unlock" (instead of the default `unlocked`) lets background work (push handlers, background fetch) read the token while the screen is locked.
4. **Android backup is the opposite problem.** Auto Backup can restore the app's files while the Keystore key that encrypts the secure values isn't restored. Reads then throw (`Failed to unwrap key`). Set `android:allowBackup="false"` (or exclude the secure storage files; see `references/platform-setup.md`). Additionally, `SecureStorage.read` catches `PlatformException`, wipes, and returns `null`, which means signed out instead of a crash at startup.
5. **Store both tokens as one JSON entry.** Two separate keys can be half-written (new access token, old refresh token) if the app dies in between.
6. **Cache tokens in memory** (`TokenStorage`). Every request reads them, and Keychain/Keystore calls aren't free. A `write()`/`clear()` that lands while the first load is still running wins over the stored value (tested).
7. **`AuthRepository` owns the status.** It's a private `BehaviorSubject` exposed as a read-only `ValueStream<AuthStatus>`: new listeners get the current status at once, and `currentStatus` reads it synchronously. Nothing else stores "is logged in".
8. **Startup doesn't validate the access token.** Having tokens means `authenticated`. An expired access token is refreshed by the first request, and a rejected refresh token ends the session via `sessionExpired()`. Don't decode the JWT `exp` to decide routing, because device clocks lie.
9. **Logout is local-first.** Revoke the refresh token on the server as a best effort, then always clear tokens and emit `unauthenticated`, even offline.
10. **Session expiry comes from the HTTP layer only.** When the refresh token is rejected, it clears the tokens and calls `AuthRepository.sessionExpired()`. A network failure never logs out.
11. **Two state holders, two jobs:**
    - **Session state** is app-scoped (`AuthBloc` as a singleton, or a non-autoDispose Riverpod `Notifier`). It maps status + user to the session and is read by the router and app-level listeners.
    - **Login form state** is screen-scoped (`LoginCubit` owned by `LoginPage`, or an autoDispose notifier). It submits the form and holds a sealed `LoginState` (`idle` / `submitting` / `failure(AuthFailure)`).

    A successful login needs no navigation code: the session becomes authenticated and the router redirect leaves `/login`.
12. **All user data is cleared when the session ends**, whether by logout, expiry or rejection at startup. One app-level listener does it (see Cleanup). The singletons survive the session, so they must be reset explicitly.
13. **Never log tokens.** `AuthTokens.toString()` is redacted. Don't put tokens in bloc state, analytics, crash reports or `HydratedBloc` storage.

## SecureStorage

```dart
// data/storage/secure_storage.dart
/// Encrypted key-value storage that is wiped on a fresh install.
///
/// iOS keeps Keychain items after the app is uninstalled, while UserDefaults
/// (shared_preferences) are deleted. A missing marker in shared_preferences
/// therefore means "first launch of this install": wipe the Keychain before
/// anything reads it, so a reinstall never resurrects an old session.
class SecureStorage {
  SecureStorage({
    FlutterSecureStorage storage = const FlutterSecureStorage(
      // ThisDeviceOnly: never restored to another device from a backup.
      // first_unlock: readable when the app wakes in the background (push, background fetch).
      iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock_this_device),
      mOptions: MacOsOptions(accessibility: KeychainAccessibility.first_unlock_this_device),
    ),
    SharedPreferencesAsync? preferences,
    Future<bool> Function()? isExistingInstall,
  })  : _storage = storage,
        _preferences = preferences ?? SharedPreferencesAsync(),
        _isExistingInstall = isExistingInstall;

  static const installMarkerKey = 'secure_storage.was_initialized';

  final FlutterSecureStorage _storage;
  final SharedPreferencesAsync _preferences;

  /// For apps already in the stores: return true when this launch is an upgrade from a
  /// version without the marker (e.g. a preference the old version always wrote), so
  /// existing users aren't logged out once. Leave null for new apps.
  final Future<bool> Function()? _isExistingInstall;

  /// Must complete before the first read. Call it once in bootstrap.
  Future<void> init() async {
    if (await _preferences.getBool(installMarkerKey) ?? false) return;
    if (!(await _isExistingInstall?.call() ?? false)) {
      await _storage.deleteAll();
    }
    // Only after the wipe succeeded: if we're killed in between, the next launch wipes again.
    await _preferences.setBool(installMarkerKey, true);
  }

  Future<String?> read(String key) async {
    try {
      return await _storage.read(key: key);
    } on PlatformException catch (e, s) {
      // Typically Android after a backup restore: the data came back, its Keystore key didn't.
      // It can never be decrypted, so drop everything and behave as signed out.
      log('Unreadable secure storage, wiping', error: e, stackTrace: s, name: 'SecureStorage');
      await _storage.deleteAll();
      return null;
    }
  }

  Future<void> write(String key, String value) => _storage.write(key: key, value: value);

  Future<void> delete(String key) => _storage.delete(key: key);

  /// Wipes secure values only. The install marker stays, so this isn't treated as a reinstall.
  Future<void> deleteAll() => _storage.deleteAll();
}
```

## Tokens

```dart
// data/auth/auth_tokens.dart
@freezed
abstract class AuthTokens with _$AuthTokens {
  const AuthTokens._();

  const factory AuthTokens({
    @JsonKey(name: 'access_token') required String accessToken,
    @JsonKey(name: 'refresh_token') required String refreshToken,
  }) = _AuthTokens;

  factory AuthTokens.fromJson(Map<String, dynamic> json) => _$AuthTokensFromJson(json);

  @override
  String toString() => 'AuthTokens(***)'; // never log tokens; freezed keeps a hand-written toString
}
```

```dart
// data/auth/token_storage.dart
/// Tokens in secure storage with an in-memory cache, since every request reads them.
class TokenStorage {
  TokenStorage(this._storage);

  static const _key = 'auth.tokens'; // one entry: access and refresh token are written atomically

  final SecureStorage _storage;
  AuthTokens? _cached;
  bool _loaded = false;
  Future<AuthTokens?>? _loading;

  Future<AuthTokens?> read() async {
    if (!_loaded) {
      final stored = await (_loading ??= _load());
      // A write() or clear() that finished while we were loading wins over the stored value.
      if (!_loaded) {
        _cached = stored;
        _loaded = true;
      }
    }
    return _cached;
  }

  Future<String?> readAccessToken() async => (await read())?.accessToken;

  Future<void> write(AuthTokens tokens) async {
    _cached = tokens;
    _loaded = true;
    await _storage.write(_key, jsonEncode(tokens.toJson()));
  }

  Future<void> clear() async {
    _cached = null;
    _loaded = true;
    await _storage.delete(_key);
  }

  Future<AuthTokens?> _load() async {
    final raw = await _storage.read(_key);
    if (raw == null) return null;
    try {
      return AuthTokens.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } on Object {
      await _storage.delete(_key); // corrupt or old format
      return null;
    }
  }
}
```

## AuthRepository

```dart
// data/auth/auth_exception.dart
enum AuthFailure { invalidCredentials, network, unknown }

class AuthException implements Exception {
  const AuthException(this.failure, [this.cause]);
  final AuthFailure failure;
  final Object? cause;
}
```

```dart
// data/auth/auth_repository.dart
enum AuthStatus { unknown, authenticated, unauthenticated }

class AuthRepository {
  AuthRepository({required ApiClient client, required TokenStorage tokens})
      : _client = client,
        _tokens = tokens;

  final ApiClient _client;
  final TokenStorage _tokens;
  final _status = BehaviorSubject<AuthStatus>.seeded(AuthStatus.unknown);

  ValueStream<AuthStatus> get status => _status.stream;
  AuthStatus get currentStatus => _status.value;

  /// Startup: signed in if tokens survived (SecureStorage.init already wiped them on a reinstall).
  /// An expired access token is fine: the first request refreshes it.
  Future<void> restoreSession() async {
    final tokens = await _tokens.read();
    _set(tokens == null ? AuthStatus.unauthenticated : AuthStatus.authenticated);
  }

  Future<void> login({required String email, required String password}) async {
    try {
      final json = await _client.post(
        '/auth/login',
        body: {'email': email, 'password': password},
        authenticated: false,
      );
      await _tokens.write(AuthTokens.fromJson(json as Map<String, dynamic>));
      _set(AuthStatus.authenticated);
    } on ApiException catch (e) {
      throw AuthException(switch (e.type) {
        ApiErrorType.unauthorized || ApiErrorType.validation => AuthFailure.invalidCredentials,
        ApiErrorType.network || ApiErrorType.timeout => AuthFailure.network,
        _ => AuthFailure.unknown,
      }, e);
    }
  }

  /// Revokes the refresh token server-side (best effort), then ends the session locally.
  /// Local logout always succeeds, even offline.
  Future<void> logout() async {
    final tokens = await _tokens.read();
    if (tokens != null) {
      try {
        await _client.post('/auth/logout', body: {'refresh_token': tokens.refreshToken});
      } on ApiException {
        // Offline or already revoked: still log out locally.
      }
    }
    await _tokens.clear();
    _set(AuthStatus.unauthenticated);
  }

  /// Called by AuthInterceptor after the refresh token was rejected (tokens already cleared).
  void sessionExpired() => _set(AuthStatus.unauthenticated);

  Future<void> dispose() => _status.close();

  void _set(AuthStatus next) {
    if (_status.isClosed || _status.value == next) return;
    _status.add(next);
  }
}
```

## What the HTTP layer must do

`AuthRepository` uses a small `ApiClient`: `post(path, {Object? body, bool authenticated = true})` returns decoded JSON and throws only `ApiException`:

```dart
enum ApiErrorType { network, timeout, cancelled, unauthorized, forbidden, notFound, conflict, validation, server, unknown }

class ApiException implements Exception {
  const ApiException(this.type, {this.statusCode, this.cause});
  final ApiErrorType type;
  final int? statusCode;
  final Object? cause;
}
```

If the project already has a client and error type, map them in `AuthRepository` instead of adding these.

The client (or an interceptor around it) must:

1. Attach `Authorization: Bearer <access>` from `TokenStorage.read()`, except for `authenticated: false` calls (login, register, refresh).
2. On a 401, refresh **once** even when several requests fail together (single-flight: one shared refresh `Future`). Retry each failed request with the new token. A request whose token differs from the stored one was already refreshed by someone else, so it just retries.
3. Write the new tokens before retrying (refresh tokens often rotate).
4. On a rejected refresh (400/401/403 from the refresh endpoint): `tokens.clear()`, then `authRepository.sessionExpired()`. Look `AuthRepository` up lazily (e.g. `() => locator<AuthRepository>().sessionExpired()`), because it depends on the client itself.
5. On a network error during the refresh: keep the tokens and fail the original request with `network`.

**dio:** implement it as a `QueuedInterceptor` (it serializes `onError`, which gives you rule 2), and do the refresh **and** the retry with a second `Dio` that doesn't have this interceptor. Calling the main `Dio` from inside a `QueuedInterceptor` deadlocks as soon as that call fails. Clone `FormData` bodies before retrying them, since they're single-use. If `dio-networking-skill` is installed, it has the full, tested interceptor.

**`http`:** wrap `http.Client` in the `ApiClient`. Keep a `Future<AuthTokens>? _refreshing` field, so concurrent 401s await the same refresh, and clear it when it completes.

Test it: concurrent 401s cause one refresh, a rejected refresh ends the session, and an offline refresh keeps it.

## With bloc/cubit

### AuthBloc (app-scoped)

```dart
// app/auth/bloc/auth_event.dart + auth_state.dart
@freezed
sealed class AuthEvent with _$AuthEvent {
  const factory AuthEvent.subscriptionRequested() = AuthSubscriptionRequested;
  const factory AuthEvent.logoutRequested() = AuthLogoutRequested;
}

@freezed
sealed class AuthState with _$AuthState {
  const factory AuthState.unknown() = AuthStateUnknown;
  const factory AuthState.authenticated(User user) = AuthStateAuthenticated;
  const factory AuthState.unauthenticated() = AuthStateUnauthenticated;
}
```

Both are `part` files of `auth_bloc.dart`, which declares `part 'auth_bloc.freezed.dart';` next to them. The login cubit file declares its own `part 'login_cubit.freezed.dart';`.

```dart
// app/auth/bloc/auth_bloc.dart
/// App-scoped: the session as the router and app-level listeners see it.
class AuthBloc extends Bloc<AuthEvent, AuthState> {
  AuthBloc({required AuthRepository authRepository, required UserRepository userRepository})
      : _auth = authRepository,
        _users = userRepository,
        super(const AuthState.unknown()) {
    on<AuthSubscriptionRequested>(_onSubscriptionRequested, transformer: restartable());
    on<AuthLogoutRequested>((_, _) => _auth.logout(), transformer: droppable());
  }

  final AuthRepository _auth;
  final UserRepository _users;

  Future<void> _onSubscriptionRequested(AuthSubscriptionRequested event, Emitter<AuthState> emit) async {
    unawaited(_auth.restoreSession());
    await emit.onEach<(AuthStatus, User?)>(
      Rx.combineLatest2(_auth.status, _users.user, (status, user) => (status, user)),
      onData: (session) {
        switch (session) {
          case (AuthStatus.unknown, _):
            emit(const AuthState.unknown());
          case (AuthStatus.unauthenticated, _):
            emit(const AuthState.unauthenticated());
          case (AuthStatus.authenticated, final User user):
            emit(AuthState.authenticated(user));
          case (AuthStatus.authenticated, null):
            emit(const AuthState.unknown()); // signed in, profile not loaded yet: keep the splash
            unawaited(_loadUser());
        }
      },
    );
  }

  Future<void> _loadUser() async {
    try {
      await _users.refresh(); // arrives through _users.user
    } on UserException {
      // Rejected session: the interceptor already reported it (status -> unauthenticated).
      // Offline: stay on the splash; it offers a retry (see the auth skill).
    }
  }
}
```

- `combineLatest2` of the two `ValueStream`s emits immediately with their current values. `restartable()` makes re-adding `AuthEvent.subscriptionRequested()` (e.g. a splash "Retry" button) resubscribe, which triggers the user load again.
- The router redirect and app-level listeners `switch` over `AuthStateUnknown` / `AuthStateAuthenticated` / `AuthStateUnauthenticated`.
- **Offline at startup with no cached user** leaves the app on `AuthStateUnknown`. The splash shows a retry while the device is offline. Caching the user locally (e.g. JSON in shared_preferences, emitted before the network refresh) makes that case rare.
- `UserRepository` exposes `ValueStream<User?> user`, `refresh()` and `clear()` the same way `AuthRepository` exposes the status.

### LoginCubit (screen-scoped)

```dart
// presentation/login/cubit/login_cubit.dart
@freezed
sealed class LoginState with _$LoginState {
  const factory LoginState.idle() = LoginStateIdle;
  const factory LoginState.submitting() = LoginStateSubmitting;
  const factory LoginState.failure(AuthFailure failure) = LoginStateFailure;
}

/// Screen-scoped: the login form. Success needs no state: AuthBloc becomes
/// authenticated and the router redirect leaves the login page.
class LoginCubit extends Cubit<LoginState> {
  LoginCubit({required AuthRepository authRepository})
      : _auth = authRepository,
        super(const LoginState.idle());

  final AuthRepository _auth;

  Future<void> submit({required String email, required String password}) async {
    if (state is LoginStateSubmitting) return;
    emit(const LoginState.submitting());
    try {
      await _auth.login(email: email.trim(), password: password);
      if (isClosed) return;
      emit(const LoginState.idle());
    } on AuthException catch (e) {
      if (isClosed) return;
      emit(LoginState.failure(e.failure));
    }
  }
}
```

`LoginPage` is a `StatefulWidget`: it gets `_cubit = locator<LoginCubit>()` in `initState` and closes it in `dispose`. Child widgets get callbacks, not the cubit: `onSubmitted: (email, password) => _cubit.submit(email: email, password: password)`.

## Wiring with get_it

```dart
// app/di/locator.dart (excerpt)
Future<void> setupLocator({required AppConfig config}) async {
  locator
    ..registerSingleton<AppConfig>(config)
    // Async init: the reinstall wipe must finish before anything can read a token.
    ..registerSingletonAsync<SecureStorage>(() async {
      final storage = SecureStorage();
      await storage.init();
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
    ..registerLazySingleton<AuthRepository>(
      () => AuthRepository(client: locator(), tokens: locator()),
      dispose: (r) => r.dispose(),
    )
    ..registerLazySingleton<UserRepository>(
      () => UserRepository(client: locator()),
      dispose: (r) => r.dispose(),
    )
    ..registerLazySingleton<AuthBloc>(
      () => AuthBloc(authRepository: locator(), userRepository: locator())
        ..add(const AuthEvent.subscriptionRequested()),
      dispose: (b) => b.close(),
    )
    ..registerFactory<LoginCubit>(() => LoginCubit(authRepository: locator()));

  await locator.allReady(); // waits for SecureStorage.init()
}
```

The lazy singletons that read tokens (`TokenStorage` and everything above it) are only created after `allReady()` has returned, which is why the wipe is guaranteed to happen first. `createDio` builds the client with the interceptor from "What the HTTP layer must do". Anything else that needs the token (e.g. a WebSocket client) gets `locator<TokenStorage>().readAccessToken`.

Without get_it, keep the same order by hand: `await secureStorage.init()` in `main()`, then construct the rest.

## Cleanup when the session ends

```dart
// app/view/app.dart: the app root's State (bloc version; Riverpod/Provider: references/other-state-management.md)
BlocListener<AuthBloc, AuthState>(
  bloc: _authBloc,
  listenWhen: (previous, current) => previous is! AuthStateUnauthenticated && current is AuthStateUnauthenticated,
  listener: (_, _) => _clearSession(),
  child: MaterialApp.router(routerConfig: _router),
)

Future<void> _clearSession() async {
  locator<UserRepository>().clear();
  await HydratedBloc.storage.clear();              // if the project uses hydrated_bloc
  await locator<RealtimeClient>().disconnect();
  // + every other repository/app-scoped cubit that holds user data
}
```

This also fires on a cold start that resolves to unauthenticated (`AuthStateUnknown` → `AuthStateUnauthenticated`). That's intended: it clears data left behind by a session that expired while the app was closed. Screens are disposed by the router redirect, so their screen-scoped state closes itself.

## Pitfalls checklist

- Reading tokens before `SecureStorage.init()` finished (e.g. registering `TokenStorage` eagerly or reading in `main`).
- Writing the install marker **before** the wipe.
- The default iOS accessibility `unlocked`: background handlers fail with the screen locked, and tokens migrate via backups.
- `android:allowBackup` left on: a crash at startup (`Failed to unwrap key`) after a restore.
- Two keys for access and refresh tokens.
- "Logged in" tracked in more than one place (a bool in prefs, a bloc, the repository).
- Logging out when a refresh fails because of the network.
- Navigating manually after login instead of letting the redirect react to the session state.
- User data or hydrated state surviving logout.
- Tokens in logs, state or crash reports.

## References

- `references/platform-setup.md`: Android backup rules, minSdk, iOS/macOS Keychain notes (access groups, entitlements), web and desktop caveats.
- `references/testing.md`: `SecureStorage` (fresh install, upgrade, failed wipe, unreadable values), `TokenStorage` races, `AuthRepository`, `AuthBloc` and `LoginCubit` tests.
- `references/other-state-management.md`: session status, login form and cleanup with Riverpod, Provider or plain `ValueNotifier`.

Optional, if installed: `dio-networking-skill` (the complete dio client and interceptor), `rxdart-repository-skill` (more on `ValueStream` repositories), `bloc-skill` (Page-owned blocs and the locator).
