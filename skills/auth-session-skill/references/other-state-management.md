# Auth without bloc

The data layer (`SecureStorage`, `TokenStorage`, `AuthRepository`, `UserRepository`) is unchanged. Only the consumers differ. The rules from SKILL.md still apply: the session is app-scoped, the login form is screen-scoped, and cleanup runs once when the session ends.

## Riverpod (flutter_riverpod 3)

`flutter_riverpod: ^3.3.2` is the newest version for Dart 3.11. 3.4+ needs Dart 3.12.

```dart
// Built once in main() and passed in with overrides (or constructed here from other providers).
final authRepositoryProvider = Provider<AuthRepository>((ref) => throw UnimplementedError('override in main'));
final userRepositoryProvider = Provider<UserRepository>((ref) => throw UnimplementedError('override in main'));

/// ValueStream -> Notifier: synchronous initial value, then every change.
class AuthStatusNotifier extends Notifier<AuthStatus> {
  @override
  AuthStatus build() {
    final repository = ref.watch(authRepositoryProvider);
    final subscription = repository.status.listen((status) => state = status);
    ref.onDispose(subscription.cancel);
    unawaited(repository.restoreSession());
    return repository.currentStatus;
  }
}

final authStatusProvider = NotifierProvider<AuthStatusNotifier, AuthStatus>(AuthStatusNotifier.new);

/// Screen-scoped login form (autoDispose = the screen's lifetime).
class LoginController extends Notifier<LoginState> {
  @override
  LoginState build() => const LoginState();

  Future<void> submit({required String email, required String password}) async {
    if (state.status == LoginStatus.submitting) return;
    state = const LoginState(status: LoginStatus.submitting);
    try {
      await ref.read(authRepositoryProvider).login(email: email.trim(), password: password);
      if (!ref.mounted) return;
      state = const LoginState();
    } on AuthException catch (e) {
      if (!ref.mounted) return;
      state = LoginState(status: LoginStatus.failure, failure: e.failure);
    }
  }
}

final loginControllerProvider = NotifierProvider.autoDispose<LoginController, LoginState>(LoginController.new);

/// Session cleanup at the root, like the bloc version's BlocListener.
class SessionCleanup extends ConsumerWidget {
  const SessionCleanup({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen(authStatusProvider, (previous, next) {
      if (previous != AuthStatus.unauthenticated && next == AuthStatus.unauthenticated) {
        ref.read(userRepositoryProvider).clear();
        // + other repositories, caches, database wipe
      }
    });
    return child;
  }
}
```

`LoginState` is the same class as in the bloc version (`LoginStatus status`, `AuthFailure? failure`).

- **A `ValueStream` becomes a `Notifier`:** return `currentStatus` from `build()` (synchronous, so there's no loading frame), listen for changes, and cancel in `ref.onDispose`. A `StreamProvider` would also work, but starts as `AsyncLoading` for one frame.
- Check `ref.mounted` after every `await` in a notifier, the same way `isClosed` is checked in a cubit.
- In `main()`: `await secureStorage.init()`, build the repositories, then `runApp(ProviderScope(overrides: [authRepositoryProvider.overrideWithValue(auth), ...], child: SessionCleanup(child: App())))`.
- Router redirect: build the `GoRouter` with a `refreshListenable` that is notified from `ref.listen(authStatusProvider, ...)`, and read `ref.read(authStatusProvider)` in `redirect`.
- Tests: `ProviderContainer.test(overrides: [...])` with the repository mocked and its stream backed by a real `BehaviorSubject` (verified).

## Provider (provider 6)

```dart
// provider package: expose the ValueStream with its current value as initialData
Widget authStatusScope({required AuthRepository repository, required Widget child}) =>
    p.StreamProvider<AuthStatus>.value(
      value: repository.status,
      initialData: repository.currentStatus,
      child: child,
    );
```

`initialData: currentStatus` avoids a first frame with no status. Widgets read `context.watch<AuthStatus>()`. Put the cleanup in a `StatefulWidget` at the root that listens to `repository.status` in `initState` and cancels in `dispose`.

## Plain Flutter (no state management package)

```dart
/// Exposes a repository's ValueStream as a ValueListenable, for apps without bloc/riverpod.
/// The initial value is read synchronously, so the first frame already has data.
class ValueStreamNotifier<T> extends ValueNotifier<T> {
  ValueStreamNotifier(ValueStream<T> stream) : super(stream.value) {
    _subscription = stream.listen((v) => value = v); // ValueNotifier skips equal values
  }

  late final StreamSubscription<T> _subscription;

  @override
  void dispose() {
    _subscription.cancel();
    super.dispose();
  }
}
```

Use `ValueStreamNotifier(authRepository.status)` with `ValueListenableBuilder`, and as the `GoRouter.refreshListenable`. Dispose it with the widget that created it (or never, if it lives as long as the app).
