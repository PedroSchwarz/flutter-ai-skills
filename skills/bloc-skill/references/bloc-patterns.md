# Bloc patterns

## State modeling: pick one shape per bloc

### A. Single class + status enum + `copyWith`
Use it when data must **persist across statuses**: a list that stays visible while refreshing, a form that keeps values on submit failure, or pagination. This is the default for most features (see the `TodosState` example in SKILL.md).

### B. Sealed class hierarchy
Use it when states are **mutually exclusive and carry different data**: auth, a single-item detail page, wizard steps.

```dart
sealed class AuthState extends Equatable {
  const AuthState();
  @override
  List<Object?> get props => [];
}

final class AuthUnknown extends AuthState { const AuthUnknown(); }

final class Authenticated extends AuthState {
  const Authenticated(this.user);
  final User user;
  @override
  List<Object?> get props => [user];
}

final class Unauthenticated extends AuthState { const Unauthenticated(); }
```

The UI uses an exhaustive `switch`, so the compiler flags any unhandled state:

```dart
return switch (state) {
  AuthUnknown() => const SplashView(),
  Authenticated(:final user) => HomeView(user: user),
  Unauthenticated() => const LoginView(),
};
```

Rules for both shapes:
- `final class` for leaves. `sealed` for the base so `switch` is exhaustive.
- Every field goes in `props`. A missing prop means equal states, and equal states are not emitted.
- Use collection literals for new lists (`[...state.items, item]`), never `state.items.add(item)`.
- Use Equatable (above) or freezed (below). Pick one per feature and follow the project.

## freezed

Use freezed for states, events and data models when the project uses it, or when states are large enough that hand-written `copyWith`/`props` becomes error-prone.

Versions: `freezed_annotation: ^3.1.0` + dev `freezed`, `build_runner` (and `json_serializable` for JSON). Use **freezed 3.2.x on Dart < 3.13** and freezed 4.x on Dart >= 3.13. Check `dart --version` / the `environment.sdk` in `pubspec.yaml`. The classic factory syntax below works on both. Regenerate with `dart run build_runner build -d` (or `watch -d` during development). Commit or ignore `*.freezed.dart` / `*.g.dart` according to the project's convention.

### Single-class state (status + data)

```dart
// todos_state.dart
part of 'todos_bloc.dart';

enum TodosStatus { initial, loading, success, failure }

@freezed
abstract class TodosState with _$TodosState {
  const factory TodosState({
    @Default(TodosStatus.initial) TodosStatus status,
    @Default(<Todo>[]) List<Todo> todos,
    TodosFailure? failure,
  }) = _TodosState;

  const TodosState._(); // required to add getters/methods

  int get pendingCount => todos.where((t) => !t.done).length;
}
```

The generated `copyWith` can set nullable fields back to null directly (`state.copyWith(failure: null)`), so the `() => value` wrapper isn't needed.

### Union (sealed) state

```dart
// auth_state.dart
part of 'auth_bloc.dart';

@freezed
sealed class AuthState with _$AuthState {
  const factory AuthState.unknown() = AuthUnknown;
  const factory AuthState.authenticated(User user) = Authenticated;
  const factory AuthState.unauthenticated() = Unauthenticated;
}
```

Name the redirected classes publicly (`= Authenticated`, not `= _Authenticated`) so the UI can use exhaustive `switch` patterns (`Authenticated(:final user) => ...`).

### Events

```dart
// auth_event.dart
part of 'auth_bloc.dart';

@freezed
sealed class AuthEvent with _$AuthEvent {
  const factory AuthEvent.loginSubmitted({required String email, required String password}) = AuthLoginSubmitted;
  const factory AuthEvent.logoutRequested() = AuthLogoutRequested;
}

// in the bloc: register per generated subclass so each keeps its own transformer
on<AuthLoginSubmitted>(_onLoginSubmitted, transformer: droppable());
on<AuthLogoutRequested>(_onLogoutRequested);

// dispatch
locator<AuthBloc>().add(const AuthEvent.logoutRequested()); // app-scoped singleton; from Page code only
```

The bloc file holds the single `part '<name>.freezed.dart';` plus `part` directives for the event/state files:

```dart
import 'package:bloc/bloc.dart';
import 'package:freezed_annotation/freezed_annotation.dart';

part 'auth_bloc.freezed.dart';
part 'auth_event.dart';
part 'auth_state.dart';
```

### Data models with JSON

```dart
// data/models/todo.dart
@freezed
abstract class Todo with _$Todo {
  const factory Todo({
    required String id,
    required String title,
    @Default(false) bool done,
    @JsonKey(name: 'created_at') DateTime? createdAt,
  }) = _Todo;

  factory Todo.fromJson(Map<String, dynamic> json) => _$TodoFromJson(json);
}
```

Rules:
- Use Dart 3 `switch` pattern matching on freezed unions. freezed 3 removed the old `when`/`map` helpers, so code using them only compiles on freezed 2.
- For hydrated blocs, a freezed state's `toJson`/`fromJson` work directly in `toJson(state)` / `fromJson(json)` (add a version field yourself).
- Don't put `@freezed` on Blocs/Cubits, only on immutable values.

## Events

- Name them in past tense, after what happened, not what to do: `SearchQueryChanged`, `LoginSubmitted`, `TodoDeleted`, `MessagesSubscriptionRequested`. Avoid `FetchData` / `SetX`.
- Use a sealed base and `final class` leaves with `const` constructors.
- Register one `on<SpecificEvent>` per event type, so each gets its own transformer.
- Kick off initial work by dispatching an event in `create:` (`TodosBloc(...)..add(const TodosFetchRequested())`), not in the constructor. This keeps tests explicit.

## Concurrency (bloc_concurrency)

By default, **each `on<E>` handler processes its events concurrently**, and handlers for different event types also run concurrently with each other.

| Transformer | Behavior | Use for |
|---|---|---|
| `concurrent()` (default) | all run in parallel | independent fire-and-forget |
| `sequential()` | queue, one at a time | ordered writes, toggles, cart updates |
| `droppable()` | ignore new events while one is running | submit buttons, pull-to-refresh, load-next-page |
| `restartable()` | cancel the running one, start the newest | search, stream subscriptions, "latest wins" |

```dart
on<LoginSubmitted>(_onSubmitted, transformer: droppable());
on<MessagesSubscriptionRequested>(_onSubscribe, transformer: restartable());
```

A cancelled `restartable` handler stops at its next `emit` (it is ignored) and its `emit.forEach` subscription is cancelled. In-flight HTTP futures still complete, but their results are dropped.

### Debounce / throttle (stream_transform)

```dart
import 'package:stream_transform/stream_transform.dart';

EventTransformer<E> debounceRestartable<E>(Duration duration) =>
    (events, mapper) => events.debounce(duration).switchMap(mapper);

EventTransformer<E> throttleDroppable<E>(Duration duration) =>
    (events, mapper) => droppable<E>().call(events.throttle(duration), mapper);

on<SearchQueryChanged>(
  _onQueryChanged,
  transformer: debounceRestartable(const Duration(milliseconds: 300)),
);
on<NextPageRequested>(
  _onNextPage,
  transformer: throttleDroppable(const Duration(milliseconds: 100)),
);
```

## Consuming streams

### In a Bloc: `emit.forEach` / `emit.onEach`

```dart
on<TodosSubscriptionRequested>(_onSubscriptionRequested, transformer: restartable());

Future<void> _onSubscriptionRequested(
  TodosSubscriptionRequested event,
  Emitter<TodosState> emit,
) async {
  emit(state.copyWith(status: TodosStatus.loading));
  await emit.forEach<List<Todo>>(
    _repository.watchTodos(),
    onData: (todos) => state.copyWith(status: TodosStatus.success, todos: todos),
    onError: (error, stackTrace) {
      addError(error, stackTrace);
      return state.copyWith(status: TodosStatus.failure);
    },
  );
}
```

The subscription lives as long as the handler. It is cancelled when the bloc closes or when `restartable` starts a new one. You never manage the `StreamSubscription` yourself. To listen to two streams at once, use `await Future.wait([emit.forEach(a, ...), emit.forEach(b, ...)])`, or use separate handlers.

`onData` and `onError` are synchronous. If you need async work per item, map it to an internal event instead of awaiting in `onData`:

```dart
await emit.onEach<Message>(stream, onData: (m) => add(_MessageReceived(m)));
```

Private internal events (`final class _MessageReceived extends ChatEvent`) are fine and keep async work inside a normal handler.

### In a Cubit: manage the subscription

```dart
class ConnectivityCubit extends Cubit<ConnectivityState> {
  ConnectivityCubit(this._connectivity) : super(const ConnectivityState.unknown()) {
    _subscription = _connectivity.onStatusChanged.listen(
      (status) => emit(ConnectivityState(status)),
      onError: addError,
    );
  }

  final ConnectivityService _connectivity;
  late final StreamSubscription<ConnectivityStatus> _subscription;

  @override
  Future<void> close() async {
    await _subscription.cancel();
    return super.close();
  }
}
```

## Cubit async methods

```dart
Future<void> load() async {
  emit(state.copyWith(status: ProfileStatus.loading));
  try {
    final profile = await _repository.fetchProfile();
    if (isClosed) return;
    emit(state.copyWith(status: ProfileStatus.success, profile: profile));
  } on ProfileException catch (e, st) {
    addError(e, st);
    if (isClosed) return;
    emit(state.copyWith(status: ProfileStatus.failure, failure: () => e.failure));
  }
}
```

Without the `isClosed` guard, leaving the screen mid-request throws `StateError: Cannot emit new states after calling close`.

## Pagination (infinite scroll)

```dart
final class FeedState extends Equatable {
  const FeedState({
    this.status = FeedStatus.initial,
    this.items = const [],
    this.hasReachedMax = false,
    this.cursor,
  });
  // fields, copyWith, props...
}

on<FeedRefreshed>(_onRefreshed, transformer: restartable());
on<FeedNextPageRequested>(_onNextPage, transformer: throttleDroppable(const Duration(milliseconds: 100)));

Future<void> _onNextPage(FeedNextPageRequested e, Emitter<FeedState> emit) async {
  if (state.hasReachedMax || state.status == FeedStatus.loading) return;
  emit(state.copyWith(status: FeedStatus.loading));
  try {
    final page = await _repository.fetchFeed(cursor: state.cursor);
    emit(state.copyWith(
      status: FeedStatus.success,
      items: [...state.items, ...page.items],
      cursor: () => page.nextCursor,
      hasReachedMax: page.nextCursor == null,
    ));
  } on FeedException catch (e, st) {
    addError(e, st);
    emit(state.copyWith(status: FeedStatus.failure)); // keep items visible
  }
}
```

In the UI, dispatch `FeedNextPageRequested` when the scroll position is within ~200px of `maxScrollExtent`, or when the item builder reaches `index >= items.length - 3`.

## Forms

Use a Cubit with field values plus per-field validation and a submission status:

```dart
final class LoginState extends Equatable {
  const LoginState({this.email = '', this.password = '', this.status = FormStatus.idle, this.failure});
  final String email;
  final String password;
  final FormStatus status; // idle, submitting, success, failure
  final AuthFailure? failure;

  bool get isEmailValid => _emailRegex.hasMatch(email);
  bool get isPasswordValid => password.length >= 8;
  bool get canSubmit => isEmailValid && isPasswordValid && status != FormStatus.submitting;
  ...
}
```

Keep derived values (`canSubmit`, validity) as getters on the state, not separate fields, so they can't drift out of sync. Use `formz` only if the project already uses it.

## Bloc-to-bloc communication

**Preferred:** both blocs listen to the same repository stream. For shared data with a current value (the user, settings, a cart), use a `BehaviorSubject` exposed as a `ValueStream`, (`rxdart-repository-skill`, if installed, covers the pattern).

```dart
// AuthRepository exposes Stream<AuthStatus> status;
// AuthBloc and ProfileBloc both subscribe to it. Neither knows about the other.
```

**Page-level forwarding** (when one bloc reacts to UI-level state of another). The Page that owns `_cartBloc` listens to the app-scoped `AuthBloc`:

```dart
BlocListener<AuthBloc, AuthState>(
  bloc: locator<AuthBloc>(),
  listenWhen: (prev, curr) => prev is Authenticated && curr is Unauthenticated,
  listener: (context, _) => _cartBloc.add(const CartCleared()),
  child: ...,
)
```

**Avoid:** passing `AuthBloc` into another bloc's constructor and listening to its stream. It couples their lifecycles and makes both harder to test.

## Pitfalls checklist

- State not updating → a field is missing from `props`, or a list was mutated in place.
- "Cannot add new events after calling close" → a Page closed an app-scoped singleton bloc in `dispose()`. Pages may only close blocs registered with `registerFactory`.
- Stale data from the previous visit, or a stream still running after leaving a screen → a screen bloc was registered as a singleton instead of a factory.
- Page shows the previous item after navigating to another id → missing `ValueKey(id)` on a parameterized Page, so `initState` didn't run again.
- Duplicate requests on rapid taps → missing `droppable()`.
- Stale search results → missing `restartable()` / `switchMap`.
- Unhandled exception in a handler → no `try/catch`, so the error surfaces as an unhandled zone error.
- `BuildContext` or `Navigator` inside a bloc → move it to a `BlocListener`.
- Heavy work in `onData` of `emit.forEach` → move it to an internal event.
- A giant "AppBloc" that holds everything → split per feature. App-wide blocs should be few and small.
