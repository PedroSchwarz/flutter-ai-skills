---
name: bloc-skill
description: Production-grade Bloc/Cubit state management for Flutter (flutter_bloc 9, bloc 9). Use when creating, refactoring, reviewing or testing a Bloc or Cubit; modeling states and events; modeling immutable states, events and models with freezed (sealed unions or single-constructor states); wiring dependency injection with a get_it `locator` and Page-owned blocs; handling streams, WebSockets or real-time data in a bloc; event concurrency (debounce, droppable, restartable); persisting state with hydrated_bloc; bloc-to-bloc communication; navigation/side effects from state; or writing bloc_test/mocktail tests. Trigger on mentions of bloc, cubit, flutter_bloc, BlocBuilder, BlocListener, BlocSelector, BlocProvider, emit, blocTest, freezed states, or "state management" in a Flutter project.
---

# Bloc / Cubit in production Flutter

Before writing code, read the project's `pubspec.yaml` and an existing feature (if any). **Match the conventions already in the repo** (folder layout, DI style, naming). Use the defaults below only where the project has none. States and events are always freezed in new code: a sealed union or a single constructor for states (see **Choosing the state shape**), a sealed union for events. If an existing feature uses another style, don't mix styles inside it: convert the whole feature when you rework it.

## Package baseline (verified Oct 2026)

```yaml
dependencies:
  flutter_bloc: ^9.1.1        # BlocBuilder / BlocSelector / BlocListener
  bloc: ^9.2.1                # direct dep: bloc files import package:bloc, not flutter_bloc
  bloc_concurrency: ^0.3.0    # droppable / restartable / sequential / concurrent
  freezed_annotation: ^3.1.0  # states, events and models
  get_it: ^9.3.0              # service locator for repositories/services
  # optional
  json_annotation: ^4.9.0     # if models use json_serializable
  hydrated_bloc: ^11.0.0      # persisted state
  stream_transform: ^2.1.2    # debounce/throttle transformers
  web_socket_channel: ^3.0.3  # real-time

dev_dependencies:
  bloc_test: ^10.0.0
  mocktail: ^1.0.5
  bloc_lint: ^0.4.3           # include: package:bloc_lint/recommended.yaml
  build_runner: ^2.15.0
  freezed: ^3.2.5             # ^4.0.0 only if the project's Dart SDK is >= 3.13
  json_serializable: ^6.14.0  # if models use JSON
```

Turn off freezed's `map`/`when` helpers in `build.yaml`. Dart `switch` patterns replace them, and the helpers fail to compile on private variants such as an internal `._ticked` event:

```yaml
# build.yaml
targets:
  $default:
    builders:
      freezed:
        options:
          map: false
          when: false
```

Generate with `dart run build_runner build -d` (or `watch -d` while developing). Commit or ignore `*.freezed.dart` / `*.g.dart` according to the project's convention.

Use plain get_it registrations. **Don't add `injectable`**: the codegen isn't worth it for a handful of registrations. If a project already uses it, follow its existing pattern.

Breaking changes to keep in mind:
- **bloc 9**: `BlocOverrides` was removed. Set `Bloc.observer` directly. `MultiBlocObserver` exists (9.2) for combining observers.
- **freezed 4** requires Dart >= 3.13 (primary constructors) and drops `final` in constructor params. On older SDKs, stay on freezed 3.2.x. The classic `const factory X(...) = _X;` syntax used in this skill works on both.
- **hydrated_bloc 10+**: `HydratedStorage.build(storageDirectory: HydratedStorageDirectory(...))`. In 11, `storage:` is a named constructor param.

## Cubit or Bloc?

| Use **Cubit** when | Use **Bloc** when |
|---|---|
| UI calls simple methods → new state | You need event transformers (debounce, drop, restart) |
| Forms, toggles, settings, simple fetch | Streams/WebSockets, search-as-you-type, pagination |
| Little to no async coordination | You want a traceable event log (`onTransition`) |

Default to Cubit. Move to Bloc when concurrency control or event traceability matters. Every pattern in this skill is shown in both variants where they differ. Never mix the two styles in one class.

## Non-negotiable rules

1. **Layering:** UI → Bloc/Cubit → Repository → Data source (API client, WebSocket, DB). A bloc never touches `http`/`dio`/sockets/`SharedPreferences` directly, and never imports `package:flutter` (no `BuildContext`, no widgets, no `Colors`, no l10n strings). The `avoid_flutter_imports` lint enforces the import rule.
2. **Constructor injection:** dependencies are passed to the constructor as **private** fields (`final TodosRepository _repository;`). Don't call `locator<…>()` inside a bloc, so tests can inject mocks.
3. **States and events are freezed.** Events are always a sealed union. States are either a **sealed union** (one `const factory` per variant, redirected to a public `<Union><Variant>` class: `TodosState.loading()` = `TodosStateLoading`) or a **single constructor** with a `status` enum and every field the screen needs (see **Choosing the state shape**). freezed generates `==`, `copyWith` and `toString`. Every emitted state is a new instance; never mutate a list held in state. Emitting an equal state is a no-op, which is a frequent cause of "UI doesn't update" bugs.
4. **Blocs expose only `state`/`stream` and `add`.** No public methods or fields on a Bloc (`avoid_public_bloc_methods`). Cubits expose `void`/`Future<void>` methods only (`prefer_void_public_cubit_methods`): results flow through state, not return values.
5. **Catch errors in every handler.** An exception thrown from an `on<E>` handler goes to `onError` and is rethrown. Map exceptions to a failure state, and call `addError(e, st)` so the `BlocObserver` reports it.
6. **The Page owns the bloc.** Pages are `StatefulWidget`s: `_bloc = locator<XBloc>()` in `initState`, `_bloc.close()` in `dispose`. Screen blocs are registered with `registerFactory`. Only a few app-scoped blocs (auth, theme, locale) are `registerLazySingleton` and are never closed by a Page. No `BlocProvider` and no `context.read/watch/select`. Pass `bloc: _bloc` to `BlocBuilder`/`BlocSelector`/`BlocListener`.
7. **Child widgets never see a bloc.** They take plain data and callbacks (`ValueChanged<T>`, `VoidCallback`). The Page maps callbacks to `_bloc.add(...)`.
8. **Streams:** in a Bloc, consume streams with `await emit.forEach(...)` / `emit.onEach(...)` under a `restartable()` handler. In a Cubit, store the `StreamSubscription` and cancel it in `close()`.
9. **Cubit async safety:** after any `await` in a Cubit, check `if (isClosed) return;` before `emit`. (Bloc emitters are cancelled automatically when closed.)
10. **Side effects (navigation, snackbars, dialogs)** happen in the Page's `BlocListener` with `listenWhen`, never inside the bloc.
11. **Bloc-to-bloc:** don't inject one bloc into another. Share a repository stream both can listen to, or forward in the Page with a `BlocListener`.
12. **Rebuild narrowly:** wrap each state-dependent section of the Page in its own `BlocSelector` / `BlocBuilder` with `buildWhen`, not the whole `Scaffold`.
13. **Every bloc ships with a `blocTest`** covering success, failure and edge transitions.

## Canonical feature layout

```
lib/
  app/                  # app.dart, bootstrap.dart, router.dart, di/locator.dart, bloc_observer.dart
  core/                 # network/, realtime/, errors/, shared widgets
  features/<feature>/
    data/               # models (fromJson/toJson), exceptions, data sources, repositories (concrete classes)
    presentation/
      bloc/             # <feature>_bloc.dart + part '<feature>_event.dart' / '<feature>_state.dart'
      view/             # <feature>_page.dart: StatefulWidget that owns the bloc (+ routeName/routePath)
      widgets/          # plain widgets: data + callbacks in, no bloc imports
test/                   # mirrors lib/
```

File naming must match the class: `TodosBloc` → `todos_bloc.dart` (`prefer_file_naming_conventions`). Events and states are `part` files of the bloc file, which also holds the single `part '<feature>_bloc.freezed.dart';`.

## Minimal reference implementation

```dart
// todos_bloc.dart
import 'package:bloc/bloc.dart';
import 'package:bloc_concurrency/bloc_concurrency.dart';
import 'package:freezed_annotation/freezed_annotation.dart';

part 'todos_bloc.freezed.dart';
part 'todos_event.dart';
part 'todos_state.dart';

class TodosBloc extends Bloc<TodosEvent, TodosState> {
  TodosBloc({required TodosRepository repository})
      : _repository = repository,
        super(const TodosState.initial()) {
    on<TodosFetchRequested>(_onFetchRequested, transformer: droppable());
    on<TodoToggled>(_onToggled, transformer: sequential());
  }

  final TodosRepository _repository;

  Future<void> _onFetchRequested(
    TodosFetchRequested event,
    Emitter<TodosState> emit,
  ) async {
    emit(switch (state) {
      // Refresh: keep the list on screen.
      final TodosStateSuccess s => s.copyWith(isRefreshing: true, failure: null),
      _ => const TodosState.loading(),
    });
    try {
      final todos = await _repository.fetchTodos();
      emit(TodosState.success(todos: todos));
    } on TodosException catch (e, st) {
      addError(e, st);
      emit(switch (state) {
        final TodosStateSuccess s => s.copyWith(isRefreshing: false, failure: e.failure),
        _ => TodosState.failure(e.failure),
      });
    }
  }

  Future<void> _onToggled(TodoToggled event, Emitter<TodosState> emit) async {
    final current = state;
    if (current is! TodosStateSuccess) return;
    // optimistic update
    emit(current.copyWith(
      todos: [
        for (final t in current.todos)
          if (t.id == event.id) t.copyWith(done: !t.done) else t,
      ],
      failure: null,
    ));
    try {
      await _repository.toggle(event.id);
    } on TodosException catch (e, st) {
      addError(e, st);
      emit(current.copyWith(failure: e.failure)); // rollback
    }
  }
}
```

```dart
// todos_event.dart
part of 'todos_bloc.dart';

@freezed
sealed class TodosEvent with _$TodosEvent {
  const factory TodosEvent.fetchRequested() = TodosFetchRequested;
  const factory TodosEvent.toggled(String id) = TodoToggled;
}
```

```dart
// todos_state.dart
part of 'todos_bloc.dart';

@freezed
sealed class TodosState with _$TodosState {
  const TodosState._(); // needed for the getter below

  const factory TodosState.initial() = TodosStateInitial;
  const factory TodosState.loading() = TodosStateLoading;
  const factory TodosState.success({
    required List<Todo> todos,
    @Default(false) bool isRefreshing,
    TodosFailure? failure, // a refresh or toggle failed; the list stays visible
  }) = TodosStateSuccess;
  const factory TodosState.failure(TodosFailure failure) = TodosStateFailure;

  int get pendingCount => switch (this) {
        TodosStateSuccess(:final todos) => todos.where((t) => !t.done).length,
        _ => 0,
      };
}
```

How the state is shaped:
- **One variant per screen state.** The UI switches over the variants, so a new variant is a compile error until every screen handles it.
- **Data that must stay on screen lives on the variant that shows it.** A refresh or a failed toggle keeps `success` and changes `isRefreshing`/`failure`, so the list doesn't flash to a spinner or an error page. `failure` on `success` is a one-off error for a snackbar. It's cleared (`failure: null`) at the start of each action, so the same error twice still changes the state.
- **Narrow before you update:** `copyWith` exists on each variant class (`TodosStateSuccess`), not on `TodosState`, unless a field exists on every variant. Use `final current = state; if (current is! TodosStateSuccess) return;` or a `switch` pattern.
- `copyWith(failure: null)` really sets `null`: freezed doesn't need the `() => value` wrapper hand-written `copyWith`s use.
- Derived values (`pendingCount`) are getters on the union. They need the private `const TodosState._();` constructor.

### Cubit variant (same feature, same `TodosState`)

```dart
// todos_cubit.dart
import 'package:bloc/bloc.dart';
import 'package:freezed_annotation/freezed_annotation.dart';

part 'todos_cubit.freezed.dart';
part 'todos_state.dart';

class TodosCubit extends Cubit<TodosState> {
  TodosCubit({required TodosRepository repository})
      : _repository = repository,
        super(const TodosState.initial());

  final TodosRepository _repository;

  Future<void> load() async {
    switch (state) {
      case TodosStateLoading() || TodosStateSuccess(isRefreshing: true):
        return; // drop duplicate calls, like droppable()
      case final TodosStateSuccess s:
        emit(s.copyWith(isRefreshing: true, failure: null)); // keep the list on screen
      case _:
        emit(const TodosState.loading());
    }
    try {
      final todos = await _repository.fetchTodos();
      if (isClosed) return;
      emit(TodosState.success(todos: todos));
    } on TodosException catch (e, st) {
      addError(e, st);
      if (isClosed) return;
      emit(switch (state) {
        final TodosStateSuccess s => s.copyWith(isRefreshing: false, failure: e.failure),
        _ => TodosState.failure(e.failure),
      });
    }
  }

  Future<void> toggle(String id) async {
    final current = state;
    if (current is! TodosStateSuccess) return;
    emit(current.copyWith(todos: _flip(current.todos, id), failure: null)); // optimistic update
    try {
      await _repository.toggle(id);
    } on TodosException catch (e, st) {
      addError(e, st);
      if (isClosed) return;
      // Revert only this item, on the latest state. Cubit calls run concurrently,
      // so restoring a snapshot of the whole list would undo other in-flight toggles.
      if (state case final TodosStateSuccess latest) {
        emit(latest.copyWith(todos: _flip(latest.todos, id), failure: e.failure));
      }
    }
  }

  static List<Todo> _flip(List<Todo> todos, String id) => [
        for (final t in todos)
          if (t.id == id) t.copyWith(done: !t.done) else t,
      ];
}
```

How it differs from the Bloc:
- **Public methods instead of events.** Name them after the intent (`load`, `toggle`, `submit`). They return `void`/`Future<void>` only, and results flow through state.
- **No transformers.** Get `droppable` behavior with a guard on the current variant (as in `load`). For `restartable` behavior, use a generation counter (see `ChatCubit` in realtime-websockets.md). When you need debounce/throttle or strict ordering (`sequential`), switch to a Bloc rather than hand-rolling timers and queues.
- **`if (isClosed) return;` after every `await`** before emitting (rule 9).
- **Awaitable from the Page.** `onRefresh: _cubit.load` works directly, with no need to wait on the state stream.

### Choosing the state shape

There are two freezed shapes. Pick per bloc, by what the screen shows:

| Use a **sealed union** when | Use a **single constructor** when |
|---|---|
| The screen is in exactly one of a few states, and each carries different data | The same data stays on screen through every status |
| Auth (unknown / authenticated / unauthenticated), a detail page (loading / loaded / not found), search (idle / loading / results), wizard steps | Lists with refresh and pagination, forms, settings, a profile that stays visible while saving |
| A variant would only ever hold one or two fields | Several variants would repeat the same fields and flags |
| You want the compiler to force every screen to handle a new state | Updates are mostly `copyWith` of one or two fields |

The reference implementation above uses the sealed union. The same feature as a single constructor:

```dart
// todos_state.dart
part of 'todos_bloc.dart';

enum TodosStatus { initial, loading, success, failure }

@freezed
abstract class TodosState with _$TodosState {
  const TodosState._(); // needed for the getter below

  const factory TodosState({
    @Default(TodosStatus.initial) TodosStatus status,
    @Default(<Todo>[]) List<Todo> todos,
    TodosFailure? failure,
  }) = _TodosState;

  int get pendingCount => todos.where((t) => !t.done).length;
}
```

Handlers then update in place: `emit(state.copyWith(status: TodosStatus.loading, failure: null))`, then `emit(state.copyWith(status: TodosStatus.success, todos: todos))`. The UI switches on `state.status`, and the list stays visible on refresh because `todos` is kept. Choose this shape once a union needs the same flags (`isRefreshing`, `failure`) on several variants. Both shapes are in [bloc-patterns.md](references/bloc-patterns.md#state-modeling), with pagination and forms as single-constructor examples.

Don't mix shapes inside one state class (a union whose variants each copy a `status` enum, or a single class with a nullable field per variant).

## Workflow for a new feature

1. Define the model and the concrete repository in `data/` first. Don't add an abstract repository interface: mocktail mocks concrete classes directly.
2. Choose Cubit vs Bloc (table above) and the state shape (**Choosing the state shape**): a sealed union for mutually exclusive states, a single constructor with a `status` enum when data stays on screen across statuses.
3. Write events (Bloc) as a freezed sealed union with past-tense, user/system-intent names: `LoginEvent.submitted()` = `LoginSubmitted`, `SearchEvent.queryChanged(q)` = `SearchQueryChanged`.
4. Pick a concurrency transformer per handler (see bloc-patterns.md).
5. Register the repository (lazy singleton) and the bloc (factory) in `locator.dart` ([architecture-and-di.md](references/architecture-and-di.md)).
6. Build the stateful Page that owns the bloc, plus plain child widgets fed with data and callbacks. Add the `GoRoute` using the Page's `routeName`/`routePath` ([ui-integration.md](references/ui-integration.md)).
7. Write `blocTest`s, child-widget tests with plain values, and Page tests with a `MockBloc` registered in the locator ([testing.md](references/testing.md)).
8. Run `dart run build_runner build -d`, then `dart analyze`, `bloc lint .` (if `bloc_tools` is installed), and `flutter test`.

## References (load as needed)

- [references/architecture-and-di.md](references/architecture-and-di.md): layers, repositories, error mapping, get_it, bootstrap, `BlocObserver`, scoping and auth-session lifetimes.
- [references/bloc-patterns.md](references/bloc-patterns.md): state modeling with freezed (sealed union vs single constructor, forms, shared fields, models with JSON), events, private internal events, transformers (debounce/throttle/droppable/restartable), streams, pagination, bloc-to-bloc communication, common pitfalls.
- [references/ui-integration.md](references/ui-integration.md): stateful Page owning the bloc, data + callbacks widgets, builders/listeners/selectors, parameterized pages, dialogs, scoping (screen/flow/app), go_router route constants + auth redirects.
- [references/realtime-websockets.md](references/realtime-websockets.md): a reconnecting WebSocket client, topic subscriptions, repository streams, chat-style bloc, connection status, app lifecycle.
- [references/persistence.md](references/persistence.md): hydrated_bloc setup, serialization, versioning, clearing on logout.
- [references/testing.md](references/testing.md): bloc_test, mocktail, stream-driven tests, transformers/timers, child-widget tests, Page tests with `MockBloc` in the locator, hydrated tests.
