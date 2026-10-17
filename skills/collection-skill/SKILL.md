---
name: collection-skill
description: Idiomatic collection handling in Dart/Flutter with package:collection 1.19 plus Dart 3 core (records, `indexed`, `nonNulls`, `firstOrNull`). Use when looking up, sorting, grouping, deduplicating, chunking, merging or aggregating lists/maps/sets; when comparing collections for equality (ListEquality, DeepCollectionEquality, Equatable/freezed list fields, hashCode); when updating immutable lists in bloc state (upsert by id, pagination merge, sections by day); or when you need a priority queue, case-insensitive map, or custom-equality set. Trigger on firstWhereOrNull, sortedBy, groupListsBy, groupBy, lastBy, mapIndexed, slices, sum, maxBy, ListEquality, DeepCollectionEquality, HeapPriorityQueue, `orElse: () => null`, or "list/collection utilities" in a Dart project.
---

# Collections in Dart with package:collection

Before writing code, read `pubspec.yaml` and how the project already handles lists. **Match existing conventions.** Then prefer, in this order:

1. **Dart core and collection literals** (`for`/`if` in literals, spreads, records, `indexed`, `nonNulls`, `firstOrNull`).
2. **`package:collection`** for what core lacks: OrNull lookups by predicate, stable key sorts, grouping, aggregates, equality, chunking, and specialized structures.
3. Hand-written loops only when they're clearly simpler or measurably faster.

## Package baseline (verified Oct 2026)

```yaml
dependencies:
  collection: ^1.19.1   # latest; Flutter pins this exact version, so stay on ^1.19.x
```

- Add it as a **direct** dependency even though Flutter already depends on it, so `depend_on_referenced_packages` stays quiet and the version is explicit. Don't constrain it above what the Flutter SDK pins, or `pub get` fails.
- Import **only** `import 'package:collection/collection.dart';`. It re-exports equality, wrappers, `PriorityQueue`, the main algorithms and every extension. The sub-libraries (`package:collection/equality.dart`, `algorithms.dart`, `priority_queue.dart`, `wrappers.dart`, `iterable_zip.dart`) are **deprecated** and will be removed in 2.0.
- Also deprecated: `whereNotNull()` (use `.nonNulls`), `mapMap` (use a map literal with `for`) and `transitiveClosure` (use `package:graphs`).

### Core vs package: who owns what

| Need | Use | Source |
|---|---|---|
| First/last/single or null | `.firstOrNull`, `.lastOrNull`, `.singleOrNull` | core (Dart 3) |
| Element at index or null | `.elementAtOrNull(i)` | core |
| Drop nulls | `.nonNulls` | core. `whereNotNull()` is **deprecated** |
| Index while iterating | `for (final (i, x) in list.indexed)` | core (records) |
| Map/transform with index | `.mapIndexed((i, x) => ...)`, `.whereIndexed`, `.forEachIndexed`, `.expandIndexed`, `.foldIndexed` | package |
| First/last/single **matching** or null | `.firstWhereOrNull(test)`, `.lastWhereOrNull`, `.singleWhereOrNull` | package |
| Sorted copy | `.sorted(cmp)`, `.sortedBy(key)`, `.sortedByCompare(key, cmp)` | package |
| Group | `.groupListsBy(key)`, `.groupSetsBy`, `.groupFoldBy`, or `groupBy(xs, key)` | package |
| Index by key (last wins) | `.lastBy(key)` or `{for (final x in xs) x.id: x}` | package / core literal |
| Sum, average, min, max | `.sum`, `.average`, `.min`, `.max`, `.minOrNull`, `.maxOrNull` | package |
| Min/max by key | `minBy(xs, key)`, `maxBy(xs, key)` | package (top-level) |
| Chunk, split | `.slices(n)`, `.splitBefore`, `.splitAfter`, `.splitBetween` | package |
| Flatten | `.flattened`, `.flattenedToList`, `.flattenedToSet` | package |
| Negated filter, "none" | `.whereNot(test)`, `.none(test)` | package |
| Compare collections | `ListEquality`, `SetEquality`, `MapEquality`, `DeepCollectionEquality`, `list.equals(other)` | package |
| Read-only view | `UnmodifiableListView` / `List.unmodifiable` | `dart:collection` / core |

## Rules

1. **Never `firstWhere(..., orElse: () => null)`.** It doesn't compile for non-nullable lists, and the casting workarounds hide bugs. Use `firstWhereOrNull`.
2. **`firstWhere` / `single` / `reduce` / `.min` / `.average` throw on no match or an empty list.** Use them only when "missing" is a bug. Otherwise use the `OrNull` variant and handle `null`.
3. **Sorting in state: copy, don't mutate.** Use `sorted`/`sortedBy`, which return a new list, instead of `list..sort()` on a list that's already in bloc state or came from a repository. In-place `sort()` on shared data changes it for everyone and makes `previous == current` comparisons lie.
4. **Use `sortedBy` / `sortedByCompare` when ties must keep their order.** They use a stable merge sort. `List.sort` and `.sorted(cmp)` are **not guaranteed stable**, so equal items can be reordered, and list rows jump around on refresh.
5. **`sortedBy` needs a non-null `Comparable` key.** For nullable or custom keys, use `sortedByCompare(key, comparator)`. For user-visible strings, use `compareAsciiLowerCase` or `compareNatural` (`file2` < `file10`). For combined orders, use `cmp.then(other)`, `cmp.inverse` and `compareFn.compareBy(key)`.
6. **Build an index for repeated lookups.** `firstWhereOrNull` inside a loop is O(n²). Build `final byId = {for (final x in xs) x.id: x};` (or `xs.lastBy((x) => x.id)`) once, then look up in O(1).
7. **Collection fields need deep equality.** `[1] == [1]` is `false` in Dart.
   - Equatable and freezed already compare list, map and set fields deeply.
   - A hand-written `==` must use `ListEquality`/`DeepCollectionEquality` for both `==` **and** `hashCode`.

   See `references/equality.md`.
8. **Keep state collections immutable.** Build new lists with literals (`[...a, x]`, `[for (...) if (...) x]`). Expose `List.unmodifiable(...)` from repositories when callers must not mutate them.
9. **Lazy vs eager.** Most extensions (`whereNot`, `mapIndexed`, `slices`, `flattened`) return **lazy** `Iterable`s, re-evaluated on every iteration. Call `.toList()` before storing one in state, iterating it twice, or crossing an `await`. `sorted*`, `group*`, `lastBy` and `flattenedToList` are eager.
10. **`groupListsBy` doesn't sort.** Map keys keep insertion (first-seen) order. Sort keys explicitly for display.
11. **Import clash with Flutter.** `package:flutter/foundation.dart` also exports `binarySearch` and `mergeSort`, so using either with `package:collection` imported is an `ambiguous_import` error. Add `hide binarySearch, mergeSort` to the foundation import, or use the extension form (`list.binarySearch(...)`). Prefer `package:collection` over foundation's `listEquals`/`setEquals`/`mapEquals`, which are shallow and only exist in Flutter (no use in pure-Dart `data/`).
12. **Don't add a dependency for it.** `package:collection` is already in every Flutter app. Avoid `dartx`/`kt_dart`-style extension packages unless the project already uses them, because their extensions conflict with core and collection names.

## Recipes for bloc state and repositories

These fit typical immutable state (lists of models with an `id`), whatever holds the state.

```dart
/// Appends a page, replacing items that are already loaded (same id) in place.
List<Message> mergePage(List<Message> current, List<Message> page) =>
    [...current, ...page].lastBy((m) => m.id).values.toList();

/// Inserts or replaces by id, then keeps the list ordered by time (stable).
List<Message> upsert(List<Message> current, Message incoming) =>
    [...current.whereNot((m) => m.id == incoming.id), incoming].sortedBy((m) => m.sentAt);

/// Day sections for a chat list, newest day first.
List<({DateTime day, List<Message> messages})> sectionsByDay(List<Message> messages) {
  final groups = messages.groupListsBy((m) => DateTime(m.sentAt.year, m.sentAt.month, m.sentAt.day));
  return [
    for (final day in groups.keys.sorted((a, b) => b.compareTo(a)))
      (day: day, messages: groups[day]!.sortedBy((m) => m.sentAt)),
  ];
}

/// Uploads in batches the API accepts.
Future<void> uploadAll(List<Message> messages, Future<void> Function(List<Message>) upload) async {
  for (final batch in messages.slices(50)) {
    await upload(batch);
  }
}
```

`lastBy` keeps each key at the position where it **first** appeared, with the **last** value seen. That's exactly "merge a page without duplicates and keep the order".

Everyday one-liners:

```dart
final todo = state.todos.firstWhereOrNull((t) => t.id == id);       // lookup that may miss
final updated = [for (final t in state.todos) t.id == id ? t.copyWith(done: !t.done) : t]; // replace one
final byStatus = todos.groupListsBy((t) => t.done);                 // Map<bool, List<Todo>>
final doneCount = todos.groupFoldBy<bool, int>((t) => t.done, (n, _) => (n ?? 0) + 1);
final total = cart.items.map((i) => i.price * i.quantity).sum;       // 0 for an empty cart
final latest = maxBy(messages, (Message m) => m.sentAt);             // null if empty
final ordered = todos.sortedByCompare((t) => t.title, compareAsciiLowerCase);
final byDoneThenTitle = todos.sorted(
  ((Todo a, Todo b) => a.done == b.done ? 0 : (a.done ? 1 : -1))
      .then(compareAsciiLowerCase.compareBy((Todo t) => t.title)),
);
final runs = [1, 2, 6, 7, 9].splitBetween((a, b) => b - a > 1);     // [[1, 2], [6, 7], [9]]
```

Put these transformations in the **state holder (bloc, cubit, notifier) or repository**, not in `build()`. Grouping or sorting in `build()` reruns on every rebuild, and child widgets should receive ready-to-render data (bloc-skill rule 7). For an expensive derivation, compute it once when the source list changes and store it in state.

## Pitfalls checklist

- `firstWhere(..., orElse: () => null)` instead of `firstWhereOrNull`.
- `.average`, `.min` or `.max` on a possibly empty list throws `StateError`. Use `maxOrNull` and check the list is non-empty before calling `average`.
- `state.items.sort()` mutates state in place.
- `List.sort`/`.sorted` used where ties must stay in order: use `sortedBy`/`sortedByCompare`.
- A hand-written `==` on a class with a `List` field compares identity, and `hashCode` disagrees with `==`.
- A lazy `Iterable` stored in state or iterated repeatedly.
- Grouping or sorting in `build()`.
- The deprecated `whereNotNull()`: use `.nonNulls`.
- `binarySearch`/`mergeSort` ambiguous with `flutter/foundation.dart`.
- `firstWhereOrNull` in a loop over another list: build a map first.

## References

- `references/equality.md`: `Equality` classes, deep vs shallow vs unordered comparison, a correct `==`/`hashCode` with list fields, Equatable/freezed behavior, `EqualityBy`/`EqualitySet`/`EqualityMap` for "same id" semantics, and `CaseInsensitiveEquality`.
- `references/structures-and-algorithms.md`: `HeapPriorityQueue`, `QueueList`, `CanonicalizedMap`, `BoolList`, `UnionSet`, `CombinedListView`, unmodifiable wrappers, `binarySearch`/`lowerBound` on sorted lists, in-place sorts, `mergeMaps`, and graphs.
