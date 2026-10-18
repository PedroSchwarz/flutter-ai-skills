---
name: rxdart-repository-skill
description: Shared, observable state in a Flutter repository using rxdart's BehaviorSubject exposed as a ValueStream (rxdart 0.28). Use when a repository owns data that several blocs/cubits/Riverpod notifiers/screens must react to (current user, profile, settings, cart, session, feature flags); when deciding between BehaviorSubject, PublishSubject, StreamController.broadcast, a Future or bloc state; when exposing `repository.user` as a stream plus a synchronous `currentUser`; for optimistic updates with rollback, realtime pushes, cache-then-network, or combining repository streams in a bloc; or when testing such repositories and their consumers. Trigger on mentions of rxdart, BehaviorSubject, ValueStream, Subject, seeded, valueOrNull, combineLatest, or "make the app react when the repository changes".
---

# Observable repositories with BehaviorSubject + ValueStream

The repository pattern here doesn't depend on any state management package. **Consuming it** shows bloc/cubit (the default), Riverpod and plain `ValueNotifier` versions.

Before writing code, read `pubspec.yaml` and any existing repository. **Match the project's conventions.** If the repo already exposes repository streams some other way, follow it.

```yaml
dependencies:
  rxdart: ^0.28.0              # verified Oct 2026; latest stable
  freezed_annotation: ^3.1.0   # models and states (value equality the equality guard relies on)
  json_annotation: ^4.9.0

dev_dependencies:
  build_runner: ^2.15.0
  freezed: ^3.2.5              # ^4.0.0 only on Dart >= 3.13
  json_serializable: ^6.14.0
```

Keep freezed's `map`/`when` helpers off in `build.yaml` (`freezed: options: {map: false, when: false}`) and use `switch` patterns. Without codegen, hand-write `==`/`hashCode` on the models: the repository's equality guard depends on value equality.

## When to use it

Use a `BehaviorSubject` in a repository **only** when the repository is the single source of truth for a piece of data that:

1. has a **current value** that is always meaningful (the user, settings, the cart), **and**
2. is **read by more than one consumer**, or changes from **more than one place** (a screen edit, a realtime push, a refresh, logout), **and**
3. outlives any one screen.

| Situation | Use |
|---|---|
| Current user / profile shown in many screens, edited in one | **BehaviorSubject + ValueStream** |
| Settings, cart, feature flags, unread count | **BehaviorSubject + ValueStream** |
| One-shot fetch for one screen (`fetchTodos`, `search`) | `Future<T>`; the screen bloc holds the result |
| Screen-only state: loading flags, form input, pagination | bloc/cubit state, **never** the repository |
| Events with no "current value" (message received, toast, "session expired") | `StreamController.broadcast()` (or `PublishSubject`); late listeners must not get an old event |
| A stream the server or SDK already provides (socket topic, Firestore snapshots) | pass it through as `Stream<T>`; add a subject only if you need `.value` or must merge it with local edits |
| Auth status driving routing | an app-scoped session state holder (`AuthBloc`, a Riverpod `Notifier`) fed by the repository's stream |

Why not alternatives:
- **`StreamController.broadcast()` + a field:** late subscribers miss the current value. You end up hand-writing a BehaviorSubject.
- **`ValueNotifier`/`ChangeNotifier`:** these are Flutter classes and don't belong in `data/`. They're also awkward with `emit.forEach`.
- **A singleton bloc as the store:** blocs are presentation. Many blocs depending on one bloc couples features. A repository stream is what bloc's own docs recommend for bloc-to-bloc communication.

## Rules

1. **Private subject, public `ValueStream`.** Write `ValueStream<User?> get user => _user.stream;`. Never expose the `BehaviorSubject`. Never write `Stream<User?> get user => _user;` either, because callers can cast that back to the subject and `add` to it. `.stream` returns a read-only wrapper.
2. **Also expose a synchronous snapshot**, e.g. `User? get currentUser => _user.value;`. Consumers use it for their **initial state**, because the subject replays its value to a new listener **asynchronously** (in a later microtask), not during `listen`.
3. **One writer.** Only the repository calls `add`, through one private `_set()` that:
   - skips equal values (a `BehaviorSubject` re-emits on every `add`, even an equal one)
   - does nothing once the subject is closed (`add` after `close` throws `StateError`)

   Other repositories change the data by calling this repository's methods, never by holding their own copy.
4. **Immutable models with value equality** (freezed). Never mutate the current object and `add` it again: the equality guard sees the same instance and drops the change, and consumers that compare old and new states see no difference.
5. **Errors go to the caller, not into the subject.** Mutations throw a typed exception (`UserException(UserFailure.network)`). Don't use `_user.addError(...)` for a failed request. A BehaviorSubject **replays the last error** to every new listener until the next value arrives, so one failed save would break every screen opened afterwards. A failure is an operation result, not data.
6. **Seed when there's an honest initial value.** Use `BehaviorSubject<User?>.seeded(null)` when "no user" is a real state, and `.value` is then always safe. Use an unseeded subject only when "not known yet" must differ from every real value. In that case read it with `valueOrNull`/`hasValue`, because `.value` on an empty subject throws `ValueStreamError`.
7. **Loading and failure status live in the bloc.** The repository holds data, and the bloc holds `status`/`failure` for its screen. Don't add `isLoading` subjects to repositories.
8. **Lifecycle: the DI container owns it.** Use one instance per app: get_it `registerLazySingleton(..., dispose: (r) => r.dispose())`, or a Riverpod `Provider` with `ref.onDispose(repository.dispose)`. `dispose()` cancels any inner subscriptions and closes the subject. On logout call `clear()`, which emits `null`. **Never** close the subject on logout, because the singleton is reused by the next session. (If you use a get_it session scope, the scope's dispose closes it.)
9. **Derive in the consumer, not in getters.** A getter like `Stream<String?> get name => _user.map(...)` builds a new stream on every call. A getter that calls `shareValue()`/`publishValue()` also creates a new subject on every call and leaks it. Consumers write `repository.user.map((u) => u?.name).distinct()` themselves.
10. **Leaf widgets never subscribe.** A state holder consumes the stream: a bloc (`emit.forEach`/`emit.onEach` under `restartable()`), a cubit (a subscription cancelled in `close()`), a Riverpod `Notifier`, or a `ValueStreamNotifier`. Widgets read that state holder. No `StreamBuilder` on a repository deep in the tree.
11. **Concurrency: last write wins, rollback is conditional.** Updates are optimistic. On failure, roll back **only if** the subject still holds your optimistic value (`identical`), so a push, another edit or a logout that landed meanwhile isn't overwritten.

## Reference implementation

```dart
// data/user/user.dart
@freezed
abstract class User with _$User {
  const factory User({
    required String id,
    required String name,
    required String email,
    @JsonKey(name: 'avatar_url') String? avatarUrl,
  }) = _User;

  factory User.fromJson(Map<String, dynamic> json) => _$UserFromJson(json);
}
```

```dart
// data/user/user_exception.dart
enum UserFailure { network, unauthorized, notSignedIn, unknown }

class UserException implements Exception {
  const UserException(this.failure, [this.cause]);
  final UserFailure failure;
  final Object? cause;
}
```

```dart
// data/user/user_repository.dart
class UserRepository {
  UserRepository({required ApiClient client}) : _client = client;

  final ApiClient _client;
  final _user = BehaviorSubject<User?>.seeded(null);

  /// The signed-in user (null when signed out) and every later change.
  /// New listeners get the latest value first.
  ValueStream<User?> get user => _user.stream;

  /// Synchronous snapshot. Use it for a bloc's initial state.
  User? get currentUser => _user.value;

  Future<User> refresh() async {
    final user = await _guard(() async {
      final json = await _client.get('/me');
      return User.fromJson(json as Map<String, dynamic>);
    });
    _set(user);
    return user;
  }

  Future<void> updateName(String name) async {
    final previous = _requireUser();
    final optimistic = previous.copyWith(name: name);
    _set(optimistic);
    try {
      final saved = await _guard(() async {
        final json = await _client.patch('/me', body: {'name': name});
        return User.fromJson(json as Map<String, dynamic>);
      });
      _set(saved);
    } on UserException {
      // Roll back only if nothing newer (a push, another update, a logout) replaced it.
      if (identical(_user.value, optimistic)) _set(previous);
      rethrow;
    }
  }

  /// Called on logout. Never close the subject here: the repository outlives the session.
  void clear() => _set(null);

  Future<void> dispose() => _user.close();

  User _requireUser() => _user.value ?? (throw const UserException(UserFailure.notSignedIn));

  // The only place that writes to the subject.
  void _set(User? next) {
    if (_user.isClosed || _user.value == next) return;
    _user.add(next);
  }

  Future<T> _guard<T>(Future<T> Function() body) async {
    try {
      return await body();
    } on ApiException catch (e) {
      throw UserException(switch (e.type) {
        ApiErrorType.network || ApiErrorType.timeout => UserFailure.network,
        ApiErrorType.unauthorized => UserFailure.unauthorized,
        _ => UserFailure.unknown,
      }, e);
    }
  }
}
```

```dart
// app/di/locator.dart (get_it)
..registerLazySingleton<UserRepository>(
  () => UserRepository(client: locator()),
  dispose: (r) => r.dispose(),
)
..registerFactory<ProfileCubit>(() => ProfileCubit(repository: locator()))
```

Logout wiring (app layer): wherever the app reacts to the session ending (e.g. a listener on the auth state at the root), call `userRepository.clear()`.

## Consuming it

### Cubit

```dart
// presentation/profile/cubit/profile_cubit.dart
@freezed
sealed class ProfileStatus with _$ProfileStatus {
  const factory ProfileStatus.idle() = ProfileStatusIdle;
  const factory ProfileStatus.loading() = ProfileStatusLoading;
  const factory ProfileStatus.saving() = ProfileStatusSaving;
  const factory ProfileStatus.failure(UserFailure failure) = ProfileStatusFailure;
}

/// The user stays visible through every status, so it's a field next to a sealed status.
@freezed
abstract class ProfileState with _$ProfileState {
  const factory ProfileState({
    User? user,
    @Default(ProfileStatus.idle()) ProfileStatus status,
  }) = _ProfileState;
}

class ProfileCubit extends Cubit<ProfileState> {
  ProfileCubit({required UserRepository repository})
      : _repository = repository,
        super(ProfileState(user: repository.currentUser)) {
    _userSubscription = _repository.user.listen(_onUser);
  }

  final UserRepository _repository;
  late final StreamSubscription<User?> _userSubscription;

  // The subject replays the current value on listen. Bloc doesn't dedupe the
  // first emit, so skip it here or the replay emits a copy of the initial state.
  void _onUser(User? user) {
    if (user != state.user) emit(state.copyWith(user: user));
  }

  Future<void> load() async {
    if (state.status is ProfileStatusLoading) return;
    emit(state.copyWith(status: const ProfileStatus.loading()));
    try {
      await _repository.refresh(); // the user itself arrives through the stream
      if (isClosed) return;
      emit(state.copyWith(status: const ProfileStatus.idle()));
    } on UserException catch (e) {
      if (isClosed) return;
      emit(state.copyWith(status: ProfileStatus.failure(e.failure)));
    }
  }

  Future<void> rename(String name) async {
    emit(state.copyWith(status: const ProfileStatus.saving()));
    try {
      await _repository.updateName(name);
      if (isClosed) return;
      emit(state.copyWith(status: const ProfileStatus.idle()));
    } on UserException catch (e) {
      if (isClosed) return;
      emit(state.copyWith(status: ProfileStatus.failure(e.failure)));
    }
  }

  @override
  Future<void> close() async {
    await _userSubscription.cancel();
    return super.close();
  }
}
```

The user stays on screen through every status, so `ProfileState` is one freezed class with `User? user` next to a sealed `ProfileStatus` (`idle` / `loading` / `saving` / `failure(UserFailure)`). freezed's `copyWith(user: null)` really clears the user. Both live in the cubit file, with `part 'profile_cubit.freezed.dart';`.

Key points:
- **The user only enters bloc state from the stream**, never from `refresh()`'s return value. So edits made elsewhere (another screen, a push, logout) show up here automatically, and there's exactly one path to test.
- **Initial state comes from `currentUser`**, so the first frame already has data. A cubit's state is never `null`-then-user for a user that's already loaded.
- **Skip the replayed duplicate.** The replay arrives as an `emit` equal to the initial state. Bloc skips equal states only after the first emit, so without the `!=` check you get one extra, identical state (and one extra rebuild).

### Bloc

```dart
on<ProfileSubscriptionRequested>(
  (event, emit) => emit.onEach<User?>(
    _repository.user,
    onData: (user) {
      if (user != state.user) emit(state.copyWith(user: user));
    },
  ),
  transformer: restartable(),
);
```

The screen adds `ProfileSubscriptionRequested` when it opens (e.g. in its `initState`). `emit.onEach` cancels the subscription when the bloc closes, so there's nothing to clean up. Use `emit.forEach` instead when every value maps to a new state and the duplicate first state doesn't matter.

### Riverpod

```dart
class CurrentUserNotifier extends Notifier<User?> {
  @override
  User? build() {
    final repository = ref.watch(userRepositoryProvider);
    final subscription = repository.user.listen((user) => state = user);
    ref.onDispose(subscription.cancel);
    return repository.currentUser; // synchronous: no loading frame
  }
}

final currentUserProvider = NotifierProvider<CurrentUserNotifier, User?>(CurrentUserNotifier.new);
```

The same rule applies: the initial value comes from the snapshot, then changes come from the stream. A `StreamProvider` also works, but starts as `AsyncLoading` for one frame. Loading and failure of `refresh()`/`updateName()` belong in a separate (autoDispose) screen notifier, as `ProfileState.status` does in the cubit.

### Without a state management package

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

`ValueListenableBuilder(valueListenable: notifier, ...)` rebuilds on changes. Create the notifier in the screen's `State` and dispose it there.

### Derived and combined

```dart
// Only rebuild for the avatar, not for every user change.
_subscription = repository.user.map((u) => u?.avatarUrl).distinct().listen(_onAvatar);

// Two repositories into one state.
_subscription = Rx.combineLatest2(
  users.user.map((u) => u?.name).distinct(),
  settings.settings,
  (name, s) => HomeState(greeting: name == null ? null : 'Hi $name (${s.theme.name})'),
).listen(emit);
```

`map`/`where`/`combineLatest` return plain `Stream`s, without `.value`. Read the initial value from the repositories' snapshots. `combineLatest` waits until **every** source has emitted, which BehaviorSubjects do immediately (if seeded or already loaded). Unseeded empty sources block it.

## Pitfalls checklist

- Subject exposed publicly, or as `Stream` via the subject itself (castable): expose `.stream`.
- `.value` on an unseeded empty subject throws `ValueStreamError`: seed it, or use `valueOrNull`.
- `addError` for a failed request: the error is replayed forever to new listeners.
- Missing equality guard: duplicate emits and rebuilds. Mutable models: changes are lost.
- `close()` on logout: the next login gets `StateError: Cannot add new events after calling close`.
- `add` after `dispose` (a request finishes after the scope is popped) throws: guard with `isClosed`.
- A cubit listening without cancelling in `close()` leaks, and later emits throw after close.
- Initial state not taken from the snapshot: one frame of "empty" before the replay arrives.
- The same data held in two repositories, or in a repository **and** a singleton bloc: they drift apart. Keep one owner.
- Screen state (`isLoading`, form drafts) pushed into the repository.

## Workflow

1. Check the "When to use it" table. If it's a one-shot fetch, return a `Future` and stop.
2. Model the data as immutable with value equality, plus a typed exception.
3. Write the repository: a private subject (seeded if honest), a `ValueStream` getter, a snapshot getter, a single `_set`, mutations that throw, `clear()` and `dispose()`.
4. Register it as a lazy singleton with `dispose:`, and call `clear()` on logout.
5. Consume it in blocs/cubits: initial state from the snapshot, then the stream, with the duplicate guard.
6. Test the repository and its consumers (see the testing reference).

## References

- `references/patterns.md`: realtime pushes merged into the subject, cache-then-network, unseeded subjects, collections keyed by id, session scopes, and when to switch to a local database stream.
- `references/testing.md`: testing the repository with `emitsInOrder`, stubbing `ValueStream` getters with a real `BehaviorSubject` in bloc/cubit tests, and testing the rollback race.

Optional, if installed: `bloc-skill` (Page-owned blocs and the locator), `auth-session-skill` (where `clear()` is called on logout).
