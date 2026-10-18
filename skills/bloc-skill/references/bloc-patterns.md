# Bloc patterns

## State modeling

Events are always a freezed sealed union. States take one of two freezed shapes:

| Use a **sealed union** when | Use a **single constructor** when |
|---|---|
| The screen is in exactly one of a few states, and each carries different data | The same data stays on screen through every status |
| Auth (unknown / authenticated / unauthenticated), a detail page (loading / loaded / not found), search (idle / loading / results), wizard steps | Lists with refresh and pagination, forms, settings, a profile that stays visible while saving |
| A variant would only ever hold one or two fields | Several variants would repeat the same fields and flags |
| You want the compiler to force every screen to handle a new state | Updates are mostly `copyWith` of one or two fields |

### A. Sealed union

One `const factory` per variant, each redirected to a public class named `<Union><Variant>`.

```dart
// auth_state.dart
part of 'auth_bloc.dart';

@freezed
sealed class AuthState with _$AuthState {
  const factory AuthState.unknown() = AuthStateUnknown;
  const factory AuthState.authenticated(User user) = AuthStateAuthenticated;
  const factory AuthState.unauthenticated() = AuthStateUnauthenticated;
}
```

The UI uses an exhaustive `switch`, so the compiler flags any unhandled variant:

```dart
return switch (state) {
  AuthStateUnknown() => const SplashView(),
  AuthStateAuthenticated(:final user) => HomeView(user: user),
  AuthStateUnauthenticated() => const LoginView(),
};
```

The bloc file holds the single generated part plus the `part` directives for the event/state files:

```dart
import 'package:bloc/bloc.dart';
import 'package:freezed_annotation/freezed_annotation.dart';

part 'auth_bloc.freezed.dart';
part 'auth_event.dart';
part 'auth_state.dart';
```

Rules for unions:
- **Public redirect names** (`= AuthStateAuthenticated`, not `= _Authenticated`), so the UI, `listenWhen` and tests can match on them.
- **`copyWith` lives on the variant classes.** Narrow first (`if (state case final TodosStateSuccess s) emit(s.copyWith(...))`). freezed puts a field and its `copyWith` on the union type only when **every** factory declares it with the same type.
- **Getters on the union** (`int get pendingCount`) need `const TodosState._();`. Implement them with a `switch (this)`.
- **No `when`/`map`.** Use Dart `switch` patterns, and disable the helpers in `build.yaml` (SKILL.md). Private factory names (`._ticked`) only compile with the helpers off.

A variant can carry the sub-status of the data it shows, so a refresh doesn't wipe the screen: `TodosState.success(todos, isRefreshing, failure)` in SKILL.md. Once several variants need the same flags, switch to shape B.

#### A value every variant carries

When something is orthogonal to loading/success/failure (a socket's connection status, a sync indicator), declare it on every factory. freezed then exposes it and its `copyWith` on the union type, so `state.copyWith(connection: c)` works in any variant:

```dart
@freezed
sealed class ChatState with _$ChatState {
  // `connection` is on every variant, so it's readable and copyWith-able on ChatState itself.
  const factory ChatState.loading({required ConnectionStatus connection}) = ChatStateLoading;
  const factory ChatState.success({
    required ConnectionStatus connection,
    required List<ChatMessage> messages,
  }) = ChatStateSuccess;
  const factory ChatState.failure({required ConnectionStatus connection}) = ChatStateFailure;
}
```

### B. Single constructor

One `const factory` with a `status` enum and every field the screen needs. Give each a `@Default` (or make it nullable) so `const FeedState()` is the initial state. Mark a field `required` only when it has no sensible initial value (an id the screen was opened with), and pass it in the bloc's `super(...)`:

```dart
// feed_state.dart
part of 'feed_bloc.dart';

enum FeedStatus { initial, loading, success, failure }

@freezed
abstract class FeedState with _$FeedState {
  const factory FeedState({
    @Default(FeedStatus.initial) FeedStatus status,
    @Default(<String>[]) List<String> items,
    String? cursor,
    @Default(false) bool hasReachedMax,
    FeedFailure? failure,
  }) = _FeedState;
}
```

Rules for single-constructor states:
- **Data survives status changes.** `copyWith(status: FeedStatus.loading)` keeps `items`, so lists stay visible during refresh, load-more and failure.
- **Clear one-off fields when an action starts** (`copyWith(..., failure: null)`). freezed's `copyWith` really sets `null`; no `() => value` wrapper.
- **The UI switches on `state.status`**, and reads the fields it needs (`state.items.isEmpty` to choose between a spinner and the list).
- **Derived values are getters** (needs `const FeedState._();`), never extra fields that can drift out of sync.
- Name the class with a private redirect (`= _FeedState`). Nothing matches on it.

Both shapes:
- **Lists:** build new ones (`[...state.items, item]`). freezed wraps list/map/set fields in unmodifiable views, so `state.items.add(x)` throws instead of silently mutating state.
- Don't put `@freezed` on Blocs/Cubits, only on immutable values.

#### Forms

A form's typed values must survive every status, which makes it a single constructor:

```dart
// login_state.dart
part of 'login_cubit.dart';

final _emailRegex = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

enum LoginStatus { idle, submitting, success, failure }

@freezed
abstract class LoginState with _$LoginState {
  const LoginState._(); // needed for the getters below

  const factory LoginState({
    @Default('') String email,
    @Default('') String password,
    @Default(LoginStatus.idle) LoginStatus status,
    AuthFailure? failure,
  }) = _LoginState;

  bool get isEmailValid => _emailRegex.hasMatch(email);
  bool get isPasswordValid => password.length >= 8;
  bool get canSubmit => isEmailValid && isPasswordValid && status != LoginStatus.submitting;
}
```

```dart
class LoginCubit extends Cubit<LoginState> {
  LoginCubit({required LoginRepository repository})
      : _repository = repository,
        super(const LoginState());

  final LoginRepository _repository;

  void emailChanged(String email) =>
      emit(state.copyWith(email: email, status: LoginStatus.idle, failure: null));
  void passwordChanged(String password) =>
      emit(state.copyWith(password: password, status: LoginStatus.idle, failure: null));

  Future<void> submit() async {
    if (!state.canSubmit) return;
    emit(state.copyWith(status: LoginStatus.submitting, failure: null));
    try {
      await _repository.login(state.email, state.password);
      if (isClosed) return;
      emit(state.copyWith(status: LoginStatus.success));
    } on AuthException catch (e, st) {
      addError(e, st);
      if (isClosed) return;
      emit(state.copyWith(status: LoginStatus.failure, failure: e.failure)); // the typed values stay
    }
  }
}
```

Keep derived values (`canSubmit`, validity) as getters, not separate fields. Use `formz` only if the project already uses it.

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

- For hydrated blocs, a freezed state's `toJson`/`fromJson` work directly in `toJson(state)` / `fromJson(json)`. Add a version field yourself (persistence.md).
- A union's JSON needs a discriminator (`runtimeType` by default, `@Freezed(unionKey: 'type')` to match an API).

## Events

Events are a freezed sealed union too. The factory names the intent, and the redirected class is what `on<>` registers:

```dart
// todos_event.dart
part of 'todos_bloc.dart';

@freezed
sealed class TodosEvent with _$TodosEvent {
  const factory TodosEvent.fetchRequested() = TodosFetchRequested;
  const factory TodosEvent.toggled(String id) = TodoToggled;
}

// in the bloc: one on<> per generated class, so each keeps its own transformer
on<TodosFetchRequested>(_onFetchRequested, transformer: droppable());
on<TodoToggled>(_onToggled, transformer: sequential());

// dispatch from the Page
_bloc.add(const TodosEvent.fetchRequested());
```

- Name them in past tense, after what happened, not what to do: `queryChanged` (`SearchQueryChanged`), `submitted` (`LoginSubmitted`), `subscriptionRequested`. Avoid `fetchData` / `setX`.
- Event classes keep the bloc convention (`TodosFetchRequested`, not `TodosEventFetchRequested`): they read as sentences in `on<>`.
- Kick off initial work by dispatching an event from the Page's `initState` (`locator<TodosBloc>()..add(const TodosEvent.fetchRequested())`), not in the bloc constructor. This keeps tests explicit.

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
  emit(const TodosState.loading());
  await emit.forEach<List<Todo>>(
    _repository.watchTodos(),
    onData: (todos) => TodosState.success(todos: todos),
    onError: (error, stackTrace) {
      addError(error, stackTrace);
      return const TodosState.failure(TodosFailure.unknown);
    },
  );
}
```

The subscription lives as long as the handler. It is cancelled when the bloc closes or when `restartable` starts a new one. You never manage the `StreamSubscription` yourself. To listen to two streams at once, use `await Future.wait([emit.forEach(a, ...), emit.forEach(b, ...)])`, or use separate handlers.

`onData` and `onError` are synchronous. If you need async work per item, map it to an internal event instead of awaiting in `onData`. Make that event private, so only the bloc can add it:

```dart
@freezed
sealed class TickerEvent with _$TickerEvent {
  const factory TickerEvent.started() = TickerStarted;
  // Private: only the bloc itself can add it.
  const factory TickerEvent._ticked(int value) = _TickerTicked;
}

class TickerBloc extends Bloc<TickerEvent, int> {
  TickerBloc(this._source) : super(0) {
    on<TickerStarted>((e, emit) => emit.onEach<int>(_source, onData: (v) => add(TickerEvent._ticked(v))));
    on<_TickerTicked>((e, emit) async {
      await Future<void>.delayed(Duration.zero); // async work per item lives in a normal handler
      emit(e.value);
    });
  }
  final Stream<int> _source;
}
```

### In a Cubit: manage the subscription

```dart
class ConnectivityCubit extends Cubit<ConnectivityState> {
  ConnectivityCubit(this._connectivity) : super(const ConnectivityState.unknown()) {
    _subscription = _connectivity.onStatusChanged.listen(
      (status) => emit(ConnectivityState.known(status)),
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
  if (state.status == ProfileStatus.loading) return;
  emit(state.copyWith(status: ProfileStatus.loading, failure: null));
  try {
    await _repository.refresh(); // the user itself arrives through the stream
    if (isClosed) return;
    emit(state.copyWith(status: ProfileStatus.idle));
  } on UserException catch (e) {
    if (isClosed) return;
    emit(state.copyWith(status: ProfileStatus.failure, failure: e.failure));
  }
}
```

Without the `isClosed` guard, leaving the screen mid-request throws `StateError: Cannot emit new states after calling close`.

## Pagination (infinite scroll)

With the single-constructor `FeedState` from above:

```dart
class FeedBloc extends Bloc<FeedEvent, FeedState> {
  FeedBloc({required FeedRepository repository})
      : _repository = repository,
        super(const FeedState()) {
    on<FeedRefreshed>(_onRefreshed, transformer: restartable());
    on<FeedNextPageRequested>(_onNextPage, transformer: throttleDroppable(const Duration(milliseconds: 100)));
  }

  final FeedRepository _repository;

  Future<void> _onRefreshed(FeedRefreshed e, Emitter<FeedState> emit) async {
    emit(state.copyWith(status: FeedStatus.loading, failure: null)); // items stay visible
    try {
      final page = await _repository.fetchFeed();
      emit(FeedState(
        status: FeedStatus.success,
        items: page.items,
        cursor: page.nextCursor,
        hasReachedMax: page.nextCursor == null,
      ));
    } on FeedException catch (e, st) {
      addError(e, st);
      emit(state.copyWith(status: FeedStatus.failure, failure: e.failure));
    }
  }

  Future<void> _onNextPage(FeedNextPageRequested e, Emitter<FeedState> emit) async {
    if (state.hasReachedMax || state.status == FeedStatus.loading || state.status == FeedStatus.initial) return;
    emit(state.copyWith(status: FeedStatus.loading, failure: null));
    try {
      final page = await _repository.fetchFeed(cursor: state.cursor);
      emit(state.copyWith(
        status: FeedStatus.success,
        items: [...state.items, ...page.items],
        cursor: page.nextCursor,
        hasReachedMax: page.nextCursor == null,
      ));
    } on FeedException catch (e, st) {
      addError(e, st);
      emit(state.copyWith(status: FeedStatus.failure, failure: e.failure)); // keep items visible
    }
  }
}
```

In the UI, dispatch `FeedEvent.nextPageRequested()` when the scroll position is within ~200px of `maxScrollExtent`, or when the item builder reaches `index >= items.length - 3`.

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
  listenWhen: (prev, curr) => prev is AuthStateAuthenticated && curr is AuthStateUnauthenticated,
  listener: (context, _) => _cartBloc.add(const CartEvent.cleared()),
  child: ...,
)
```

**Avoid:** passing `AuthBloc` into another bloc's constructor and listening to its stream. It couples their lifecycles and makes both harder to test.

## Pitfalls checklist

- State not updating → the new state equals the old one (same values), or a hand-built list reused the old instance. Clear one-off fields like `failure` at the start of each action, so the same error twice still emits.
- `copyWith` isn't defined for the type `TodosState` (sealed union) → narrow to the variant first (`TodosStateSuccess`). If that happens everywhere, the state is probably a single-constructor case.
- Stale generated code (`_$TodosState` errors after editing a factory) → rerun `dart run build_runner build -d`.
- "Cannot add new events after calling close" → a Page closed an app-scoped singleton bloc in `dispose()`. Pages may only close blocs registered with `registerFactory`.
- Stale data from the previous visit, or a stream still running after leaving a screen → a screen bloc was registered as a singleton instead of a factory.
- Page shows the previous item after navigating to another id → missing `ValueKey(id)` on a parameterized Page, so `initState` didn't run again.
- Duplicate requests on rapid taps → missing `droppable()`.
- Stale search results → missing `restartable()` / `switchMap`.
- Unhandled exception in a handler → no `try/catch`, so the error surfaces as an unhandled zone error.
- `BuildContext` or `Navigator` inside a bloc → move it to a `BlocListener`.
- Heavy work in `onData` of `emit.forEach` → move it to an internal event.
- A giant "AppBloc" that holds everything → split per feature. App-wide blocs should be few and small.
