# Advanced dio patterns

## Cancellation from blocs

`restartable()`/`debounceRestartable` stop a superseded handler from emitting, but **the HTTP request keeps running**. Cancel it explicitly, and also in `close()` for screens that are popped mid-request.

```dart
class ProductRepository {
  ProductRepository({required ApiClient client}) : _client = client;
  final ApiClient _client;

  Future<List<String>> search(String query, {CancelToken? cancelToken}) async {
    try {
      final json = await _client.get('/products', query: {'q': query}, cancelToken: cancelToken);
      return (json as List).cast<String>();
    } on ApiException catch (e) {
      if (e.type == ApiErrorType.cancelled) rethrow; // callers ignore it
      throw SearchException(e.isConnectivity ? SearchFailure.network : SearchFailure.unknown);
    }
  }
}
```

```dart
@freezed
sealed class ProductSearchEvent with _$ProductSearchEvent {
  const factory ProductSearchEvent.queryChanged(String query) = ProductSearchQueryChanged;
}

@freezed
sealed class ProductSearchState with _$ProductSearchState {
  const factory ProductSearchState.idle() = ProductSearchStateIdle;
  const factory ProductSearchState.loading() = ProductSearchStateLoading;
  const factory ProductSearchState.success(List<String> results) = ProductSearchStateSuccess;
  const factory ProductSearchState.failure(SearchFailure failure) = ProductSearchStateFailure;
}

class ProductSearchBloc extends Bloc<ProductSearchEvent, ProductSearchState> {
  ProductSearchBloc({required ProductRepository repository})
      : _repository = repository,
        super(const ProductSearchState.idle()) {
    on<ProductSearchQueryChanged>(
      _onQueryChanged,
      transformer: debounceRestartable(const Duration(milliseconds: 300)),
    );
  }

  final ProductRepository _repository;
  CancelToken? _cancelToken;

  Future<void> _onQueryChanged(ProductSearchQueryChanged event, Emitter<ProductSearchState> emit) async {
    // restartable() stops the previous handler from emitting, but its HTTP request keeps
    // running. Cancel it so the server and the radio stop working on a stale query.
    _cancelToken?.cancel();
    if (event.query.trim().isEmpty) return emit(const ProductSearchState.idle());
    final token = _cancelToken = CancelToken();
    emit(const ProductSearchState.loading());
    try {
      emit(ProductSearchState.success(await _repository.search(event.query, cancelToken: token)));
    } on SearchException catch (e) {
      emit(ProductSearchState.failure(e.failure));
    } on ApiException catch (e) {
      if (e.type != ApiErrorType.cancelled) rethrow;
    }
  }

  @override
  Future<void> close() {
    _cancelToken?.cancel();
    return super.close();
  }
}
```

- The repository **rethrows** `ApiErrorType.cancelled` instead of mapping it to a failure, and the bloc swallows it. A cancel is never shown as an error.
- With a debounce, the previous request is cancelled when the **debounced** event starts, not on every keystroke (verified).
- Cubit variant: keep the same `_cancelToken` field, and add an `int _generation` that each call increments. After the `await`, ignore the result if `_generation` changed (a newer call is running) or `isClosed`.
- Riverpod: let the provider's lifetime cancel the request:

```dart
// dio cancellation in Riverpod
final productRepositoryProvider = Provider<ProductRepository>((ref) => throw UnimplementedError());
final searchProvider = FutureProvider.autoDispose.family<List<String>, String>((ref, query) async {
  final token = CancelToken();
  ref.onDispose(token.cancel); // query changed or screen left -> request cancelled
  return ref.watch(productRepositoryProvider).search(query, cancelToken: token);
});
```

  When the query changes or the screen stops listening, the autoDispose provider is disposed and the request is cancelled (verified).
- `CancelToken` is the one dio type allowed outside `data/`. Blocs create it and pass it down. Everything else (`Dio`, `Response`, `FormData`, `DioException`) stays in `data/`.

## Uploads, downloads, idempotent POSTs

Add these to `ApiClient`, so repositories never touch `FormData` or `Options`:

```dart
  /// Multipart upload. [fields] go next to the file; progress is (sent, total) bytes.
  Future<Object?> upload(
    String path, {
    required String filePath,
    String fileField = 'file',
    Map<String, Object?> fields = const {},
    void Function(int sent, int total)? onProgress,
    CancelToken? cancelToken,
  }) async {
    final form = FormData.fromMap({...fields, fileField: await MultipartFile.fromFile(filePath)});
    return _send(() => _dio.post<Object?>(
          path,
          data: form,
          onSendProgress: onProgress,
          cancelToken: cancelToken,
          options: Options(sendTimeout: const Duration(minutes: 5)),
        ));
  }

  /// Streams to [savePath]; a partial file is deleted on error or cancel.
  Future<void> download(
    String url,
    String savePath, {
    void Function(int received, int total)? onProgress,
    CancelToken? cancelToken,
  }) =>
      _send(() => _dio.download(url, savePath, onReceiveProgress: onProgress, cancelToken: cancelToken));

  /// POST that is safe to retry: the server deduplicates by [idempotencyKey].
  /// Create the key once per user action (e.g. in the bloc) and reuse it for every attempt.
  Future<Object?> postIdempotent(String path, {required String idempotencyKey, Object? body}) => _send(
        () => _dio.post<Object?>(
          path,
          data: body,
          options: Options(
            headers: {'Idempotency-Key': idempotencyKey},
            extra: {RetryInterceptor.force: true},
          ),
        ),
      );
```

- **Upload progress in a bloc:** inside the handler, `onProgress: (sent, total) { if (total > 0) emit(state.copyWith(progress: sent / total)); }`. That's fine while the handler is running. Throttle it if it rebuilds too much (progress fires per chunk).
- **Idempotency key:** generate it in the bloc when the user taps "Pay" (`const Uuid().v4()` from `uuid: ^4.6.0`), keep it in state, and reuse it if the user retries. The `RetryInterceptor` retries it like a GET (verified: same key on every attempt).
- `download` writes to disk. Use `path_provider` for the directory. dio's `deleteOnError` (the default is `true`) removes a partial file after a cancel or failure.

## Field errors from 422 / 400

```dart
Map<String, String> fieldErrors(ApiException e) {
  if (e.type != ApiErrorType.validation) return const {};
  final errors = switch (e.data) {
    {'errors': final Map<String, dynamic> errors} => errors,
    _ => const <String, dynamic>{},
  };
  return {
    for (final MapEntry(:key, :value) in errors.entries)
      key: switch (value) {
        final List<dynamic> l when l.isNotEmpty => '${l.first}',
        _ => '$value',
      },
  };
}
```

The repository throws a form failure carrying `fieldErrors(e)`. The form cubit maps field keys to its inputs. Show server field messages only if the backend localizes them. Otherwise map known codes.

## Certificate pinning (mobile/desktop)

```dart
// import 'package:dio/io.dart'; import 'package:crypto/crypto.dart';
void pinCertificate(Dio dio, {required Set<String> sha256Fingerprints}) {
  dio.httpClientAdapter = IOHttpClientAdapter(
    validateCertificate: (cert, host, port) =>
        cert != null && sha256Fingerprints.contains(sha256.convert(cert.der).toString()),
  );
}
```

- Pin the **leaf or intermediate SHA-256**, ship **at least two** fingerprints (current + next), and have a rotation plan. A wrong pin bricks networking for every installed version.
- `dio/io.dart` doesn't exist on web. Guard with a conditional import, or skip pinning on web.
- Only pin when the threat model requires it (banking, health). For most apps, platform TLS is the right default.

## More

- **HTTP QUERY (dio 5.11+):** `_dio.query(path, data: ...)` for safe, idempotent queries that need a body. Only use it if the server supports it.
- **A second backend:** call `createDio` again with that backend's `baseUrl` and its own auth (or none). Give it a distinct client type (`class CmsClient { CmsClient(this._api); final ApiClient _api; }`) so DI stays type-safe, instead of a get_it `instanceName` string.
- **Don't pre-check connectivity before requests.** Send the request and map `network`/`timeout`. A `ConnectivityCubit` is only for a UI banner.
- **Offline-first reads** belong in the repository (a local database the repository writes server data into, e.g. drift), not in an HTTP cache interceptor.
