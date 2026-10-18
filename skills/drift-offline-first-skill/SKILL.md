---
name: drift-offline-first-skill
description: Local database and offline-first data with drift 2.34 (SQLite) in Flutter. Covers tables, the database class with drift_flutter, reactive `watch()` queries feeding blocs or Riverpod providers, a store/DAO layer, offline-first repositories (local writes with pending flags and tombstones, single-flight sync, pull without clobbering unsynced edits), migrations with make-migrations, clearing data on logout, web setup, and in-memory database tests. Use when adding persistence beyond key-value prefs, caching API data for offline use, syncing local changes, writing drift tables/queries/migrations, or testing database code. Trigger on drift, moor, sqlite, sqflite, offline, cache, sync, outbox, migration, schemaVersion, watch().
---

# Offline-first with drift

Read the project's existing persistence first and **match it**. The database, stores and the offline-first repository don't depend on any state management package. Only the consumer at the end does, and there's a bloc version and a Riverpod version.

```yaml
# Dart >= 3.13 / no freezed 3: latest
dependencies:
  drift: ^2.35.2
  drift_flutter: ^0.3.1      # opens the database (native isolate + web worker)
  path_provider: ^2.1.6
dev_dependencies:
  drift_dev: ^2.35.1
  build_runner: ^2.15.1
```

**Version note (verified Oct 2026):** every drift_dev after 2.34.0 needs `analyzer` ≥ 13, and **freezed 3.x** (the line for Dart < 3.13) caps `analyzer` below that. So with freezed 3, pub can only pick `drift_dev 2.34.0`. That version's `make-migrations` **fails to compile against drift 2.34.4** (`allSchemaEntities` isn't defined). Pin both exactly:

```yaml
dependencies:
  drift: 2.34.0          # matches drift_dev 2.34.0 (freezed 3 projects)
dev_dependencies:
  drift_dev: 2.34.0
```

Move both to the latest together once the project is on freezed 4.

## Fit the project first

| The project has | Do this |
|---|---|
| `flutter_bloc` | Consume `watchTodos()` with `emit.forEach` (**With bloc/cubit**) |
| `flutter_riverpod` | A `StreamProvider` over `watchTodos()` (**With Riverpod**) |
| `provider` / plain widgets | `StreamProvider` from provider, or a `StreamBuilder` in the Page that owns the subscription. Never in leaf widgets |
| An HTTP client | The repository needs `get`/`patch`/`delete` returning decoded JSON and throwing one typed error with a "connectivity" check. Adapt the `on ApiException` blocks to the project's error type |
| `get_it` | `registerLazySingleton<AppDatabase>(AppDatabase.new, dispose: (db) => db.close())`, then stores and repositories as lazy singletons |
| Other DI | Create **one** `AppDatabase` at startup and pass it to the stores |

## When to use a database

| Data | Store |
|---|---|
| Settings, flags, the install marker | `SharedPreferencesAsync` |
| Tokens, secrets | flutter_secure_storage |
| One small object shared live in memory (the current user) | a repository holding it in a `BehaviorSubject` (rxdart) or similar, optionally cached as JSON |
| Lists the user browses offline, edits that must survive restarts, anything queried/sorted/filtered | **drift** |
| A screen's UI state across restarts (draft form, selected tab) | the state-management's persistence (`HydratedCubit`), or shared_preferences |

## Layering

```
data/db/
  app_database.dart      tables + AppDatabase (schemaVersion, migrations, how to open)
  todos_store.dart       all SQL for one feature: watch/insert/update/delete -> models
data/todos/
  todos_repository.dart  offline-first: watches the store, syncs with ApiClient
```

- **Drift row classes (`TodoRow`) never leave `data/`.** The store maps them to models (`Todo`), so the presentation layer doesn't depend on the schema.
- **One `AppDatabase` per app**, created once by the project's DI and closed when the app shuts down (`db.close()`). Opening several connections to the same file causes "database is locked" errors.
- **Stores hold the queries; repositories hold the policy** (when to sync, who wins a conflict). Don't put `select(...)` in repositories, or HTTP in stores.

## Rules

1. **The database is the source of truth for offline data.** The presentation layer watches `repository.watchTodos()`. Network responses are written **into** the database, and the UI updates through the watch stream. They are never emitted directly.
2. **Writes are local first.** Update the row, set `pendingSync`, return, then call `sync()` without awaiting it. The UI reacts instantly, and the change survives a kill or an offline period.
3. **Deletes are tombstones** (`deleted = true`, `pendingSync = true`) until the server confirms. Queries filter `deleted.not()`.
4. **A pull never overwrites unsynced local edits.** `replaceFromServer` skips pending ids and removes only synced rows the server no longer has. Push before pull (`refresh()` calls `sync()` first).
5. **Confirm only what was sent.** After a successful push, clear `pendingSync` **only if `updatedAt` didn't change** since the row was read. An edit made while the request was in flight stays pending (tested).
6. **`sync()` is single-flight** (a shared `Future`). Triggers (app resume, connectivity back, after login, after a write) can fire together safely.
7. **Conflict policy is explicit.** The default here is "server wins on rejection, last write wins otherwise". Connectivity errors leave rows pending. A 4xx rejection drops the local change (the next pull restores server state). If the domain needs merging, add a `version` column and handle 409 explicitly.
8. **Multi-row writes run in `transaction`/`batch`.** One transaction per server snapshot means watchers see one update, not N.
9. **Open with `drift_flutter`'s `driftDatabase`**, in `getApplicationSupportDirectory` (not Documents, which is user-visible on iOS with file sharing). It runs SQLite on a background isolate, so queries don't jank the UI.
10. **Every schema change bumps `schemaVersion` and adds a migration step.** Generate the schema snapshots with `make-migrations`, and commit them along with the generated migration tests (see references/migrations-and-testing.md).
11. **Logout deletes local user data**: wherever the app reacts to the session ending, call `await database.wipe()` (see Logout).
12. **Don't watch in leaf widgets or recreate the stream in `build()`.** The watch belongs to the screen's state holder (a bloc with `emit.forEach` under `restartable()`, or an autoDispose provider), which cancels it when the screen goes away.

## Database

```dart
// data/db/app_database.dart
import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:path_provider/path_provider.dart';

part 'app_database.g.dart';

@DataClassName('TodoRow')
class TodoEntries extends Table {
  TextColumn get id => text()();
  TextColumn get title => text()();
  BoolColumn get done => boolean().withDefault(const Constant(false))();
  DateTimeColumn get updatedAt => dateTime()();

  /// Changed locally, not yet confirmed by the server.
  BoolColumn get pendingSync => boolean().withDefault(const Constant(false))();

  /// Deleted locally; the row stays until the server confirms (tombstone).
  BoolColumn get deleted => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {id};
}

@DriftDatabase(tables: [TodoEntries])
class AppDatabase extends _$AppDatabase {
  AppDatabase([QueryExecutor? executor]) : super(executor ?? _open());

  @override
  int get schemaVersion => 1;

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: (m) => m.createAll(),
        beforeOpen: (details) async {
          await customStatement('PRAGMA foreign_keys = ON');
        },
      );

  static QueryExecutor _open() => driftDatabase(
        name: 'app',
        // Support dir: not user-visible (Documents is, on iOS with file sharing) and not a cache.
        native: const DriftNativeOptions(databaseDirectory: getApplicationSupportDirectory),
        web: DriftWebOptions(
          sqlite3Wasm: Uri.parse('sqlite3.wasm'),
          driftWorker: Uri.parse('drift_worker.js'),
        ),
      );
}
```

Run `dart run build_runner build -d` to generate `app_database.g.dart` (`TodoRow`, `TodoEntriesCompanion`).

## Store

```dart
// data/db/todos_store.dart
/// All SQL for todos. Repositories use this, never the tables directly.
class TodosStore {
  TodosStore(this._db);
  final AppDatabase _db;

  Stream<List<Todo>> watchAll() {
    final query = _db.select(_db.todoEntries)
      ..where((t) => t.deleted.not())
      ..orderBy([(t) => OrderingTerm.desc(t.updatedAt), (t) => OrderingTerm.asc(t.id)]);
    return query.watch().map((rows) => rows.map(_toModel).toList());
  }

  Future<List<TodoRow>> pending() =>
      (_db.select(_db.todoEntries)..where((t) => t.pendingSync)).get();

  /// Server snapshot -> local. Rows with unsynced local changes are left alone;
  /// rows the server no longer has are removed (unless pending).
  Future<void> replaceFromServer(List<Todo> remote, DateTime now) => _db.transaction(() async {
        final pendingIds = {for (final r in await pending()) r.id};
        await _db.batch((b) {
          b.insertAllOnConflictUpdate(_db.todoEntries, [
            for (final t in remote)
              if (!pendingIds.contains(t.id))
                TodoEntriesCompanion.insert(id: t.id, title: t.title, done: Value(t.done), updatedAt: now),
          ]);
        });
        final remoteIds = remote.map((t) => t.id).toList();
        await (_db.delete(_db.todoEntries)
              ..where((t) => t.id.isNotIn(remoteIds) & t.pendingSync.not()))
            .go();
      });

  Future<void> setDone(String id, {required bool done, required DateTime now}) =>
      (_db.update(_db.todoEntries)..where((t) => t.id.equals(id))).write(
        TodoEntriesCompanion(done: Value(done), updatedAt: Value(now), pendingSync: const Value(true)),
      );

  Future<void> markDeleted(String id, DateTime now) =>
      (_db.update(_db.todoEntries)..where((t) => t.id.equals(id))).write(
        TodoEntriesCompanion(deleted: const Value(true), pendingSync: const Value(true), updatedAt: Value(now)),
      );

  /// Server confirmed [row]. Only clear the flag if nothing changed since we read it.
  Future<void> confirm(TodoRow row) => _db.transaction(() async {
        final current = await (_db.select(_db.todoEntries)..where((t) => t.id.equals(row.id))).getSingleOrNull();
        if (current == null || current.updatedAt != row.updatedAt) return; // edited again: keep pending
        if (current.deleted) {
          await (_db.delete(_db.todoEntries)..where((t) => t.id.equals(row.id))).go();
        } else {
          await (_db.update(_db.todoEntries)..where((t) => t.id.equals(row.id)))
              .write(const TodoEntriesCompanion(pendingSync: Value(false)));
        }
      });

  Future<void> clear() => _db.delete(_db.todoEntries).go();

  static Todo _toModel(TodoRow r) => Todo(id: r.id, title: r.title, done: r.done);
}
```

## Offline-first repository

```dart
// data/todos/todos_repository.dart
/// Offline-first: the database is the source of truth, the network only feeds it.
class OfflineTodosRepository {
  OfflineTodosRepository({required ApiClient client, required TodosStore store, DateTime Function()? clock})
      : _client = client,
        _store = store,
        _clock = clock ?? DateTime.now;

  final ApiClient _client;
  final TodosStore _store;
  final DateTime Function() _clock;
  Future<void>? _syncing;

  /// Emits immediately from disk, then again after every local or remote change.
  Stream<List<Todo>> watchTodos() => _store.watchAll();

  /// Pull. Pushes pending changes first so the snapshot already contains them.
  Future<void> refresh() async {
    await sync();
    try {
      final json = await _client.get('/todos');
      final remote = (json as List).map((e) => Todo.fromJson(e as Map<String, dynamic>)).toList();
      await _store.replaceFromServer(remote, _clock());
    } on ApiException catch (e) {
      throw TodosException(_failure(e), e);
    }
  }

  /// Local first: the UI updates from the database immediately, sync happens after.
  Future<void> toggle(Todo todo) async {
    await _store.setDone(todo.id, done: !todo.done, now: _clock());
    unawaited(sync());
  }

  Future<void> delete(String id) async {
    await _store.markDeleted(id, _clock());
    unawaited(sync());
  }

  /// Push pending rows. Single-flight; offline just leaves them pending for next time.
  Future<void> sync() => _syncing ??= _push().whenComplete(() => _syncing = null);

  Future<void> _push() async {
    for (final row in await _store.pending()) {
      try {
        if (row.deleted) {
          await _client.delete('/todos/${row.id}');
        } else {
          await _client.patch('/todos/${row.id}', body: {'done': row.done});
        }
        await _store.confirm(row);
      } on ApiException catch (e) {
        if (e.isConnectivity) return; // try again on the next sync trigger
        if (e.type == ApiErrorType.notFound && row.deleted) {
          await _store.confirm(row); // already gone on the server
          continue;
        }
        // Rejected (validation/conflict): server wins. The next refresh overwrites it.
        await _store.confirm(row);
      }
    }
  }

  Future<void> clear() => _store.clear();

  static TodosFailure _failure(ApiException e) => switch (e.type) {
        ApiErrorType.network || ApiErrorType.timeout => TodosFailure.network,
        ApiErrorType.unauthorized => TodosFailure.unauthorized,
        _ => TodosFailure.unknown,
      };
}
```

The repository uses an `ApiClient` whose methods return decoded JSON and throw `ApiException`, with a `type` (`ApiErrorType.notFound`, ...) and `isConnectivity` (true for network and timeout errors). With a different client, keep the policy and swap the `on ApiException` checks for the project's equivalents.

## With bloc/cubit

```dart
// presentation/todos/bloc (excerpt)
@freezed
sealed class TodosEvent with _$TodosEvent {
  const factory TodosEvent.subscriptionRequested() = TodosSubscriptionRequested;
  const factory TodosEvent.refreshRequested() = TodosRefreshRequested;
  const factory TodosEvent.toggled(Todo todo) = TodosToggled;
}

enum TodosSyncStatus { idle, refreshing, offline }

@freezed
sealed class TodosState with _$TodosState {
  // `sync` is on both variants, so `state.copyWith(sync: ...)` works on any state.
  const factory TodosState.loading({@Default(TodosSyncStatus.idle) TodosSyncStatus sync}) = TodosStateLoading;
  const factory TodosState.loaded({
    required List<Todo> todos,
    @Default(TodosSyncStatus.idle) TodosSyncStatus sync,
  }) = TodosStateLoaded;
}

class TodosBloc extends Bloc<TodosEvent, TodosState> {
  TodosBloc({required OfflineTodosRepository repository})
      : _repository = repository,
        super(const TodosState.loading()) {
    on<TodosSubscriptionRequested>(
      (event, emit) => emit.forEach<List<Todo>>(
        _repository.watchTodos(),
        onData: (todos) => TodosState.loaded(todos: todos, sync: state.sync),
      ),
      transformer: restartable(),
    );
    on<TodosRefreshRequested>(_onRefresh, transformer: droppable());
    on<TodosToggled>((event, emit) => _repository.toggle(event.todo));
  }

  final OfflineTodosRepository _repository;

  Future<void> _onRefresh(TodosRefreshRequested event, Emitter<TodosState> emit) async {
    emit(state.copyWith(sync: TodosSyncStatus.refreshing));
    try {
      await _repository.refresh();
      emit(state.copyWith(sync: TodosSyncStatus.idle));
    } on TodosException catch (e) {
      // Cached data stays on screen; only the sync indicator changes.
      emit(state.copyWith(sync: e.failure == TodosFailure.network ? TodosSyncStatus.offline : TodosSyncStatus.idle));
    }
  }
}
```

- States and events are freezed sealed unions (`part 'todos_bloc.freezed.dart';`, freezed's `map`/`when` off in `build.yaml`). Without codegen, write the same variants as `sealed class` + `final class` with `==`/`hashCode`.
- `TodosStateLoading` vs `TodosStateLoaded(todos: [])` distinguishes "no rows yet" (spinner until the first emission from disk) from "empty list" (empty state). The first emission arrives within milliseconds, even offline.
- `sync` is declared on both variants, so `state.copyWith(sync: ...)` and `state.sync` work before the first rows arrive, and the first `loaded` keeps a refresh that already started.
- A failed refresh doesn't replace the list with an error screen. Cached data stays, and only `sync` changes (show a small "offline" banner).

## With Riverpod

```dart
// drift watch -> Riverpod
final offlineTodosRepositoryProvider =
    Provider<OfflineTodosRepository>((ref) => throw UnimplementedError('override in main'));
final todosProvider = StreamProvider.autoDispose<List<Todo>>(
  (ref) => ref.watch(offlineTodosRepositoryProvider).watchTodos(),
);

class TodosView extends ConsumerWidget {
  const TodosView({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) => switch (ref.watch(todosProvider)) {
        AsyncData(:final value) => Text('${value.length}'),
        AsyncError() => const Text('error'),
        _ => const CircularProgressIndicator(),
      };
}
```

`StreamProvider` starts as `AsyncLoading` until the first emission from disk, which is the same moment the bloc version moves from `TodosStateLoading` to `TodosStateLoaded`. Trigger `refresh()` from the Page (e.g. `ref.read(offlineTodosRepositoryProvider).refresh()` in `initState`, or a `RefreshIndicator`) and keep the sync status in a separate notifier.

## Sync triggers (app layer)

```dart
// app/sync/sync_triggers.dart: started at the app root after login, disposed on logout
// (locator<...>() = however the project reaches its singletons)
final _lifecycle = AppLifecycleListener(onResume: () => unawaited(locator<OfflineTodosRepository>().sync()));
// connectivity_plus ^7.3.2:
final _connectivity = Connectivity().onConnectivityChanged.listen((results) {
  if (!results.contains(ConnectivityResult.none)) unawaited(locator<OfflineTodosRepository>().sync());
});
```

Connectivity events only *hint* that the network is back, so sync failures still have to be handled. For sync while the app is closed, use `workmanager` (Android) or BGTaskScheduler. Keep it optional: on-resume sync covers most apps.

## Logout

```dart
extension WipeAll on AppDatabase {
  Future<void> wipe() => transaction(() async {
        for (final table in allTables) {
          await delete(table).go();
        }
      });
}
```

## Pitfalls checklist

- Emitting network responses directly instead of writing them to the database, so two sources of truth flicker.
- `replaceFromServer` overwriting pending local edits, or deleting rows that only exist locally.
- Clearing `pendingSync` without checking `updatedAt`, which loses the edit made mid-request.
- Concurrent `sync()` runs, which double-POST.
- Drift row classes in bloc state.
- Several `AppDatabase` instances.
- Forgetting a migration, so users upgrading crash with "no such column".
- Opening the database in Documents (iOS) or in a temp/cache directory.
- Watch streams subscribed in widgets.

## References

- `references/migrations-and-testing.md`: `make-migrations` setup, writing `stepByStep` migrations, generated schema tests, in-memory database tests for stores and repositories, and the web setup (`sqlite3.wasm`, `drift_worker.js`).

Optional, if installed: `dio-networking-skill` (the `ApiClient`/`ApiException` used here), `auth-session-skill` (where the logout wipe is called), `bloc-skill` (Page-owned blocs).
