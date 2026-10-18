# Bloc patterns

## State modeling

States and events are **freezed sealed unions**: one `const factory` per variant, each redirected to a public class named `<Union><Variant>`.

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

Rules:
- **Public redirect names** (`= AuthStateAuthenticated`, not `= _Authenticated`), so the UI, `listenWhen` and tests can match on them.
- **`copyWith` lives on the variant classes.** Narrow first (`if (state case final TodosStateSuccess s) emit(s.copyWith(...))`). freezed puts a field and its `copyWith` on the union type only when **every** factory declares it with the same type.
- **Getters on the union** (`int get pendingCount`, `bool get hasReachedMax`) need `const TodosState._();`. Implement them with a `switch (this)`.
- **No `when`/`map`.** Use Dart `switch` patterns, and disable the helpers in `build.yaml` (SKILL.md). Private factory names (`._ticked`) only compile with the helpers off.
- **Lists:** build new ones (`[...s.items, item]`). freezed wraps list/map/set fields in unmodifiable views, so `s.items.add(x)` throws instead of silently mutating state.
- Don't put `@freezed` on Blocs/Cubits, only on immutable values.

### Keep on-screen data on the variant that shows it

A refresh, a "load more" or a failed action shouldn't wipe what the user sees. Put that data and its sub-status on the variant itself, rather than adding a top-level `status` enum next to nullable fields:

```dart
// feed_state.dart
part of 'feed_bloc.dart';

@freezed
sealed class FeedState with _$FeedState {
  const FeedState._();

  const factory FeedState.loading() = FeedStateLoading;
  const factory FeedState.failure(FeedFailure failure) = FeedStateFailure;
  const factory FeedState.loaded({
    required List<String> items,
    String? cursor, // null after the last page
    @Default(false) bool isLoadingMore,
    FeedFailure? loadMoreFailure,
  }) = FeedStateLoaded;

  bool get hasReachedMax => switch (this) {
        FeedStateLoaded(:final cursor) => cursor == null,
        _ => false,
      };
}
```

`TodosState.success(todos, isRefreshing, failure)` in SKILL.md follows the same rule.

### A value every variant carries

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

### Forms: field values plus a sealed status

A form's typed values must survive every status, so the state is one freezed class, and the mutually exclusive part, the status, is a sealed union field:

```dart
// login_state.dart
part of 'login_cubit.dart';

final _emailRegex = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

@freezed
sealed class LoginStatus with _$LoginStatus {
  const factory LoginStatus.idle() = LoginStatusIdle;
  const factory LoginStatus.submitting() = LoginStatusSubmitting;
  const factory LoginStatus.success() = LoginStatusSuccess;
  const factory LoginStatus.failure(AuthFailure failure) = LoginStatusFailure;
}

@freezed
abstract class LoginState with _$LoginState {
  const LoginState._();

  const factory LoginState({
    @Default('') String email,
    @Default('') String password,
    @Default(LoginStatus.idle()) LoginStatus status,
  }) = _LoginState;

  bool get isEmailValid => _emailRegex.hasMatch(email);
  bool get isPasswordValid => password.length >= 8;
  bool get canSubmit => isEmailValid && isPasswordValid && status is! LoginStatusSubmitting;
}
```

```dart
class LoginCubit extends Cubit<LoginState> {
  LoginCubit({required LoginRepository repository})
      : _repository = repository,
        super(const LoginState());

  final LoginRepository _repository;

  void emailChanged(String email) => emit(state.copyWith(email: email, status: const LoginStatus.idle()));
  void passwordChanged(String password) =>
      emit(state.copyWith(password: password, status: const LoginStatus.idle()));

  Future<void> submit() async {
    if (!state.canSubmit) return;
    emit(state.copyWith(status: const LoginStatus.submitting()));
    try {
      await _repository.login(state.email, state.password);
      if (isClosed) return;
      emit(state.copyWith(status: const LoginStatus.success()));
    } on AuthException catch (e, st) {
      addError(e, st);
      if (isClosed) return;
      emit(state.copyWith(status: LoginStatus.failure(e.failure))); // the typed values stay
    }
  }
}
```

Keep derived values (`canSubmit`, validity) as getters on the state, not separate fields, so they can't drift out of sync. Use `formz` only if the project already uses it.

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
```

Without the `isClosed` guard, leaving the screen mid-request throws `StateError: Cannot emit new states after calling close`.

## Pagination (infinite scroll)

With `FeedState` from above:

```dart
class FeedBloc extends Bloc<FeedEvent, FeedState> {
  FeedBloc({required FeedRepository repository})
      : _repository = repository,
        super(const FeedState.loading()) {
    on<FeedRefreshed>(_onRefreshed, transformer: restartable());
    on<FeedNextPageRequested>(_onNextPage, transformer: throttleDroppable(const Duration(milliseconds: 100)));
  }

  final FeedRepository _repository;

  Future<void> _onRefreshed(FeedRefreshed e, Emitter<FeedState> emit) async {
    try {
      final page = await _repository.fetchFeed();
      emit(FeedState.loaded(items: page.items, cursor: page.nextCursor));
    } on FeedException catch (e, st) {
      addError(e, st);
      emit(FeedState.failure(e.failure));
    }
  }

  Future<void> _onNextPage(FeedNextPageRequested e, Emitter<FeedState> emit) async {
    final current = state;
    if (current is! FeedStateLoaded || current.hasReachedMax || current.isLoadingMore) return;
    emit(current.copyWith(isLoadingMore: true, loadMoreFailure: null));
    try {
      final page = await _repository.fetchFeed(cursor: current.cursor);
      emit(current.copyWith(
        items: [...current.items, ...page.items],
        cursor: page.nextCursor,
        isLoadingMore: false,
      ));
    } on FeedException catch (e, st) {
      addError(e, st);
      emit(current.copyWith(isLoadingMore: false, loadMoreFailure: e.failure)); // keep items visible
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
- `copyWith` isn't defined for the type `TodosState` → narrow to the variant first (`TodosStateSuccess`).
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
