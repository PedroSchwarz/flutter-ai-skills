# Structures and algorithms

Reach for these only when a plain `List`/`Map`/`Set` makes the code awkward or slow.

## Data structures

| Type | Use for | Notes |
|---|---|---|
| `HeapPriorityQueue<E>([cmp])` | always taking the smallest item next: upload/retry queues, scheduling by due date | `add`/`removeFirst()` are O(log n) and `first` (peek) is O(1). It isn't an `Iterable`: `toList()` returns priority order, while `unorderedElements` and `toUnorderedList()` don't |
| `QueueList<E>` | a queue you also index into (`queue[i]`), e.g. a bounded recent-items buffer | O(1) at both ends plus random access |
| `CanonicalizedMap<C, K, V>(canon)` | keys that are "equal" after normalization: case-insensitive headers, trimmed emails | `CanonicalizedMap<String, String, V>((k) => k.toLowerCase())` |
| `EqualitySet` / `EqualityMap` | sets/maps with custom equality (by id) | see equality.md |
| `BoolList(n)` | dense flags (bitset), e.g. a visited/selected mask for a large grid | 1 bit per entry |
| `UnionSet` / `UnionSetController` | a live read-only union of several sets without copying | |
| `CombinedListView`, `CombinedIterableView`, `CombinedMapView` | concatenated read-only views without copying | the views reflect later changes to the sources |
| `UnmodifiableSetView`, `UnmodifiableMapView` (core), `NonGrowableListView` | read-only or fixed-length exposure | prefer `List.unmodifiable(...)` when copying is fine |
| `DelegatingList`/`DelegatingMap`/`DelegatingSet` | wrapper base classes that forward to an inner collection | rarely needed in apps |

```dart
// Retry queue: soonest due first.
final queue = HeapPriorityQueue<Job>((a, b) => a.dueAt.compareTo(b.dueAt))..addAll(jobs);
while (queue.isNotEmpty && !queue.first.dueAt.isAfter(now)) {
  await run(queue.removeFirst());
}

// Case-insensitive headers.
final headers = CanonicalizedMap<String, String, String>((k) => k.toLowerCase())
  ..['Content-Type'] = 'application/json';
headers['content-type']; // 'application/json'
```

Don't mutate the sort key of an item while it's inside a `HeapPriorityQueue`. Remove it, change it, then re-add it.

## Algorithms on sorted lists

```dart
final i = sortedIds.binarySearch(id, (a, b) => a.compareTo(b)); // index or -1
final insertAt = sorted.lowerBound(item, cmp);                   // first index >= item
```

- **The list must already be sorted by the same comparator.** Otherwise the results are silently wrong. Prefer the extension forms (`list.binarySearch`, `list.lowerBound`), which also avoid the `flutter/foundation.dart` name clash.
- `lowerBound` gives the insertion point that keeps a long list sorted when inserting one item: `[...list]..insert(list.lowerBound(x, cmp), x)`. That's O(n), not O(n log n).
- In-place sorts exported by `collection.dart`: `mergeSort(list, compare: ...)` (stable) and `insertionSort` (stable, tiny lists). Only use them on lists you own (not state). In other code use `sortedBy`. `quickSort`, `mergeSortBy` and `binarySearchBy` are only reachable through the deprecated `package:collection/algorithms.dart`, so don't use them.
- Range helpers on `List`: `sortRange`, `shuffleRange`, `reverseRange`, `swap`, and `slice(start, end)` (a live `ListSlice` view, not a copy).

## Map helpers

```dart
mergeMaps({'a': 1, 'b': 2}, {'b': 3}, value: (x, y) => x + y); // {a: 1, b: 5}; without `value`, map2 wins
final cents = {for (final MapEntry(:key, :value) in prices.entries) key.toUpperCase(): value * 100};
```

`mapMap` is **deprecated**: use a map literal with `for`, as above, or `map.map((k, v) => MapEntry(...))`. `{...a, ...b}` merges with the right side winning.

## Graphs

`transitiveClosure` is **deprecated** ("consider using package:graphs"). `stronglyConnectedComponents` still works for cycle detection on a `Map<T, Iterable<T>>` adjacency map, where every vertex must be a key. For new graph code (dependency ordering, cycles, shortest paths), use `package:graphs` (`topologicalSort`, `stronglyConnectedComponents`).
