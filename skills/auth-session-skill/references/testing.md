# Testing auth

Mock the platform-facing classes (`FlutterSecureStorage`, `SharedPreferencesAsync`) with mocktail. Every Dart class is an implicit interface, so no platform channels are needed.

```dart
class _MockFlutterSecureStorage extends Mock implements FlutterSecureStorage {}

class _MockPreferences extends Mock implements SharedPreferencesAsync {}

class _MockSecureStorage extends Mock implements SecureStorage {}

class _MockApiClient extends Mock implements ApiClient {}

class _MockTokenStorage extends Mock implements TokenStorage {}

class _MockAuthRepository extends Mock implements AuthRepository {}

class _MockUserRepository extends Mock implements UserRepository {}
const _tokens = AuthTokens(accessToken: 'a', refreshToken: 'r');
const _ada = User(id: '1', name: 'Ada', email: 'ada@x.dev');

void main() {
  setUpAll(() => registerFallbackValue(_tokens));
  // groups below
}
```

## SecureStorage: the reinstall wipe

```dart
  group('SecureStorage.init', () {
    late _MockFlutterSecureStorage keychain;
    late _MockPreferences prefs;

    setUp(() {
      keychain = _MockFlutterSecureStorage();
      prefs = _MockPreferences();
      when(() => keychain.deleteAll()).thenAnswer((_) async {});
      when(() => prefs.setBool(any(), any())).thenAnswer((_) async {});
    });

    test('fresh install: wipes, then sets the marker', () async {
      when(() => prefs.getBool(SecureStorage.installMarkerKey)).thenAnswer((_) async => null);
      await SecureStorage(storage: keychain, preferences: prefs).init();
      verifyInOrder([
        () => keychain.deleteAll(),
        () => prefs.setBool(SecureStorage.installMarkerKey, true),
      ]);
    });

    test('marker present: keeps everything', () async {
      when(() => prefs.getBool(SecureStorage.installMarkerKey)).thenAnswer((_) async => true);
      await SecureStorage(storage: keychain, preferences: prefs).init();
      verifyNever(() => keychain.deleteAll());
      verifyNever(() => prefs.setBool(any(), any()));
    });

    test('upgrade from a version without the marker: keeps the session', () async {
      when(() => prefs.getBool(SecureStorage.installMarkerKey)).thenAnswer((_) async => null);
      await SecureStorage(storage: keychain, preferences: prefs, isExistingInstall: () async => true).init();
      verifyNever(() => keychain.deleteAll());
      verify(() => prefs.setBool(SecureStorage.installMarkerKey, true)).called(1);
    });

    test('failed wipe does not set the marker', () async {
      when(() => prefs.getBool(SecureStorage.installMarkerKey)).thenAnswer((_) async => null);
      when(() => keychain.deleteAll()).thenThrow(PlatformException(code: 'x'));
      await expectLater(SecureStorage(storage: keychain, preferences: prefs).init(), throwsA(isA<PlatformException>()));
      verifyNever(() => prefs.setBool(any(), any()));
    });

    test('unreadable value wipes and reads as null', () async {
      when(() => keychain.read(key: 'k')).thenThrow(PlatformException(code: 'Failed to unwrap key'));
      expect(await SecureStorage(storage: keychain, preferences: prefs).read('k'), isNull);
      verify(() => keychain.deleteAll()).called(1);
    });
  });
```

`verifyInOrder` is the key assertion: the marker is written **after** the wipe.

## TokenStorage

```dart
  group('TokenStorage', () {
    late _MockSecureStorage storage;
    setUp(() {
      storage = _MockSecureStorage();
      when(() => storage.write(any(), any())).thenAnswer((_) async {});
      when(() => storage.delete(any())).thenAnswer((_) async {});
    });

    test('reads once, then from memory', () async {
      when(() => storage.read('auth.tokens')).thenAnswer((_) async => '{"access_token":"a","refresh_token":"r"}');
      final t = TokenStorage(storage);
      expect(await t.read(), _tokens);
      expect(await t.readAccessToken(), 'a');
      verify(() => storage.read('auth.tokens')).called(1);
    });

    test('a write during the first load wins', () async {
      final load = Completer<String?>();
      when(() => storage.read('auth.tokens')).thenAnswer((_) => load.future);
      final t = TokenStorage(storage);
      final pending = t.read();
      const fresh = AuthTokens(accessToken: 'new', refreshToken: 'new');
      await t.write(fresh);
      load.complete('{"access_token":"old","refresh_token":"old"}');
      expect(await pending, fresh);
      expect(await t.read(), fresh);
    });

    test('corrupt value is dropped', () async {
      when(() => storage.read('auth.tokens')).thenAnswer((_) async => 'garbage');
      expect(await TokenStorage(storage).read(), isNull);
      verify(() => storage.delete('auth.tokens')).called(1);
    });
  });
```

## AuthBloc

Back the repositories' `ValueStream` getters with real `BehaviorSubject`s. They replay like production, which a `StreamController` or `Stream.value` wouldn't:

```dart
  group('AuthBloc', () {
    late _MockAuthRepository auth;
    late _MockUserRepository users;
    late BehaviorSubject<AuthStatus> status;
    late BehaviorSubject<User?> user;

    setUp(() {
      auth = _MockAuthRepository();
      users = _MockUserRepository();
      status = BehaviorSubject.seeded(AuthStatus.unknown);
      user = BehaviorSubject.seeded(null);
      when(() => auth.status).thenAnswer((_) => status.stream);
      when(() => auth.restoreSession()).thenAnswer((_) async {});
      when(() => auth.logout()).thenAnswer((_) async => status.add(AuthStatus.unauthenticated));
      when(() => users.user).thenAnswer((_) => user.stream);
    });
    tearDown(() {
      status.close();
      user.close();
    });

    blocTest<AuthBloc, AuthState>(
      'signed out',
      build: () => AuthBloc(authRepository: auth, userRepository: users),
      act: (b) async {
        b.add(const AuthEvent.subscriptionRequested());
        await Future<void>.delayed(Duration.zero);
        status.add(AuthStatus.unauthenticated);
      },
      expect: () => const [AuthState.unknown(), AuthState.unauthenticated()],
      verify: (_) => verify(() => auth.restoreSession()).called(1),
    );

    blocTest<AuthBloc, AuthState>(
      'signed in: loads the user, then authenticated',
      setUp: () => when(() => users.refresh()).thenAnswer((_) async {
        user.add(_ada);
        return _ada;
      }),
      build: () => AuthBloc(authRepository: auth, userRepository: users),
      act: (b) async {
        b.add(const AuthEvent.subscriptionRequested());
        await Future<void>.delayed(Duration.zero);
        status.add(AuthStatus.authenticated);
      },
      expect: () => const [AuthState.unknown(), AuthState.authenticated(_ada)],
      verify: (_) => verify(() => users.refresh()).called(1),
    );

    blocTest<AuthBloc, AuthState>(
      'offline while loading the user: stays unknown',
      setUp: () => when(() => users.refresh()).thenThrow(const UserException(UserFailure.network)),
      build: () => AuthBloc(authRepository: auth, userRepository: users),
      act: (b) async {
        b.add(const AuthEvent.subscriptionRequested());
        await Future<void>.delayed(Duration.zero);
        status.add(AuthStatus.authenticated);
      },
      expect: () => const [AuthState.unknown()],
    );

    blocTest<AuthBloc, AuthState>(
      'logout',
      seed: () => const AuthState.authenticated(_ada),
      build: () => AuthBloc(authRepository: auth, userRepository: users),
      act: (b) async {
        status.add(AuthStatus.authenticated);
        user.add(_ada);
        b.add(const AuthEvent.subscriptionRequested());
        await Future<void>.delayed(Duration.zero);
        b.add(const AuthEvent.logoutRequested());
      },
      expect: () => const [AuthState.unauthenticated()],
    );
  });
```

## AuthRepository and LoginCubit

- `login` stores tokens and emits `authenticated`. A 401 or 422 maps to `invalidCredentials`, and the status stays unchanged.
- `logout` while offline still clears tokens and emits `unauthenticated`.
- `LoginCubit`: emits `submitting`, then `failure` with the `AuthFailure`. It trims the email. A second submit while submitting is ignored.

The refresh flow in the HTTP layer needs its own tests: concurrent 401s cause one refresh, a rejected refresh clears tokens and calls `sessionExpired()`, and an offline refresh keeps the tokens. With dio, run them through a real `Dio` with a fake `HttpClientAdapter`, so the interceptor chain runs for real.
