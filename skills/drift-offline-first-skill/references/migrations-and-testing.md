# Migrations, tests, web

## Migrations

1. Point drift_dev at the database in `build.yaml`:

```yaml
targets:
  $default:
    builders:
      drift_dev:
        options:
          databases:
            app_database: lib/data/db/app_database.dart
```

2. **Before** the first release, and after every schema change, run:

```bash
dart run drift_dev make-migrations
```

It snapshots the schema into `drift_schemas/app_database/drift_schema_vN.json`. From version 2 on, it also generates `app_database.steps.dart` next to the database (typed per-version schemas plus `stepByStep`) and `test/drift/app_database/migration_test.dart` with `generated/` helpers. Commit all of it. The snapshots are what make future migrations testable.

3. Change the tables, bump `schemaVersion`, run `make-migrations` again, `import 'app_database.steps.dart';` in the database file, and write the step:

```dart
@override
MigrationStrategy get migration => MigrationStrategy(
      onCreate: (m) => m.createAll(),
      onUpgrade: stepByStep(
        from1To2: (m, schema) async {
          await m.addColumn(schema.todoEntries, schema.todoEntries.priority);
        },
      ),
      beforeOpen: (details) async => customStatement('PRAGMA foreign_keys = ON'),
    );
```

`stepByStep` is generated in `app_database.steps.dart`, and `schema` gives each step the tables **as they were at that version**, so old steps keep compiling after later changes.

4. Run the generated migration tests (`flutter test test/drift`). They migrate from every old version, validate the result against the snapshot, and check that data survives. A step that forgets the `addColumn` fails them with `comparing priority` (verified).

Rules:
- **Never edit a released step**, only add new ones.
- New non-null columns need a default (`withDefault(...)`) or a data migration, otherwise `addColumn` fails on existing rows.
- Renames and type changes go through `m.alterTable(TableMigration(...))`.
- If the schema of a **cache-only** table changed, it's fine to drop and refetch it in the step. Never do that for tables with pending local edits.

## Testing stores and repositories

Use a real in-memory SQLite. Don't mock the database.

```dart
// import 'package:drift/native.dart'; import 'package:drift/drift.dart' hide isNull;
void main() {
  late AppDatabase db;
  late TodosStore store;
  late _MockApiClient client;
  late OfflineTodosRepository repository;
  var now = DateTime(2026, 1, 1);

  setUp(() {
    db = AppDatabase(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    store = TodosStore(db);
    client = _MockApiClient();
    now = DateTime(2026, 1, 1);
    repository = OfflineTodosRepository(client: client, store: store, clock: () => now = now.add(const Duration(seconds: 1)));
    when(() => client.patch(any(), body: any(named: 'body'))).thenAnswer((_) async => null);
    when(() => client.delete(any())).thenAnswer((_) async => null);
  });
  tearDown(() => db.close());

  Future<void> seed() async {
    when(() => client.get('/todos')).thenAnswer((_) async => [
          {'id': '1', 'title': 'a', 'done': false},
          {'id': '2', 'title': 'b', 'done': true},
        ]);
    await repository.refresh();
  }
```

- `closeStreamsSynchronously: true` avoids pending-timer failures in widget tests that use the database.
- `hide isNull` (and `isNotNull`): drift exports query helpers that clash with matcher names.
- The `clock` parameter makes `updatedAt` deterministic, so the "edited mid-sync" rule can be tested.

```dart
  test('offline: change stays pending, refresh keeps it', () async {
    await seed();
    when(() => client.patch(any(), body: any(named: 'body'))).thenThrow(const ApiException(ApiErrorType.network));
    await repository.toggle(const Todo(id: '1', title: 'a', done: false));
    await repository.sync();
    expect(await store.pending(), hasLength(1));
    // server still says done:false; the local unsynced edit must survive the pull
    when(() => client.get('/todos')).thenAnswer((_) async => [
          {'id': '1', 'title': 'a', 'done': false},
        ]);
    await store.replaceFromServer([const Todo(id: '1', title: 'a', done: false)], now);
    expect((await repository.watchTodos().first).single.done, isTrue);
  });
```

```dart
  test('edited again while syncing: stays pending', () async {
    await seed();
    final gate = Completer<Object?>();
    when(() => client.patch(any(), body: any(named: 'body'))).thenAnswer((_) => gate.future);
    await store.setDone('1', done: true, now: DateTime(2026, 2));
    final syncing = repository.sync();
    await Future<void>.delayed(Duration.zero);
    await store.setDone('1', done: false, now: DateTime(2026, 3)); // user toggles back mid-flight
    gate.complete(null);
    await syncing;
    expect((await store.pending()).single.done, isFalse);
  });
```

Also cover: the first watch emission comes from disk before any network call, deletes are tombstoned and then removed after confirm, `sync()` is single-flight, an empty server snapshot clears synced rows, and refresh errors map to the feature failure.

Bloc tests mock the repository (`watchTodos()` returns a `StreamController` or `BehaviorSubject` stream you control), as in bloc-skill. They don't need a database.

Host tests use the `sqlite3` package (3.x bundles SQLite through build hooks), so no system library has to be installed. CI runners need a working C toolchain or the prebuilt download that the hook performs.

## Web

`drift_flutter` on web needs two files in `web/`, which must match your drift and sqlite3 versions:

- `sqlite3.wasm`, from the [sqlite3.dart releases](https://github.com/simolus3/sqlite3.dart/releases) for the resolved `sqlite3` version
- `drift_worker.js`, from the [drift releases](https://github.com/simolus3/drift/releases) for the resolved `drift` version

`DriftWebOptions(sqlite3Wasm: Uri.parse('sqlite3.wasm'), driftWorker: Uri.parse('drift_worker.js'))` picks the best available storage (OPFS, then IndexedDB). For full OPFS support, serve with COOP/COEP headers.
