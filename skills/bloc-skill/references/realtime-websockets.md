# Real-time / WebSockets with Bloc

The architecture puts each concern in its own layer:

```
RealtimeClient (core, singleton)    owns the socket: connect, auth, reconnect with backoff, heartbeat, topic refcounts
   ↓ Stream<Map<String, dynamic>> / Stream<ConnectionStatus>
ChatRepository (data)               maps raw frames → models, merges REST history + live updates
   ↓ Stream<ChatMessage>
ChatBloc (presentation)             emit.forEach under restartable(); no socket code
```

Blocs never see `WebSocketChannel`. One socket is shared app-wide, and features subscribe to topics.

## RealtimeClient

```dart
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:web_socket_channel/status.dart' as ws_status;
import 'package:web_socket_channel/web_socket_channel.dart';

enum ConnectionStatus { disconnected, connecting, connected, reconnecting }

typedef ChannelFactory = WebSocketChannel Function(Uri uri);

class RealtimeClient {
  RealtimeClient({
    required Uri uri,
    required Future<String?> Function() tokenProvider,
    ChannelFactory? channelFactory,
    this.initialBackoff = const Duration(seconds: 1),
    this.maxBackoff = const Duration(seconds: 30),
  })  : _uri = uri,
        _tokenProvider = tokenProvider,
        _channelFactory = channelFactory ?? WebSocketChannel.connect;

  final Uri _uri;
  final Future<String?> Function() _tokenProvider;
  final ChannelFactory _channelFactory;
  final Duration initialBackoff;
  final Duration maxBackoff;

  final _messages = StreamController<Map<String, dynamic>>.broadcast();
  final _statusController = StreamController<ConnectionStatus>.broadcast();
  final _topicRefs = <String, int>{};
  final _random = Random();

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _subscription;
  Timer? _reconnectTimer;
  int _attempt = 0;
  bool _wantConnected = false;
  ConnectionStatus _status = ConnectionStatus.disconnected;

  ConnectionStatus get status => _status;
  Stream<ConnectionStatus> get statusStream => _statusController.stream;

  Future<void> connect() async {
    if (_wantConnected) return;
    _wantConnected = true;
    await _open();
  }

  Future<void> disconnect() async {
    _wantConnected = false;
    _reconnectTimer?.cancel();
    await _subscription?.cancel();
    await _channel?.sink.close(ws_status.normalClosure);
    _subscription = null;
    _channel = null;
    _attempt = 0;
    _setStatus(ConnectionStatus.disconnected);
  }

  /// A per-topic stream. Subscribes on the server on first listener,
  /// unsubscribes when the last listener cancels, and resubscribes after reconnects.
  Stream<Map<String, dynamic>> topic(String name) {
    StreamSubscription<Map<String, dynamic>>? inner;
    late final StreamController<Map<String, dynamic>> controller;
    controller = StreamController<Map<String, dynamic>>(
      onListen: () {
        final refs = (_topicRefs[name] ?? 0) + 1;
        _topicRefs[name] = refs;
        if (refs == 1) _trySend({'type': 'subscribe', 'topic': name});
        inner = _messages.stream
            .where((m) => m['topic'] == name)
            .listen(controller.add, onError: controller.addError);
      },
      onCancel: () async {
        await inner?.cancel();
        final refs = (_topicRefs[name] ?? 1) - 1;
        if (refs <= 0) {
          _topicRefs.remove(name);
          _trySend({'type': 'unsubscribe', 'topic': name});
        } else {
          _topicRefs[name] = refs;
        }
      },
    );
    return controller.stream;
  }

  /// Throws [RealtimeNotConnectedException] when offline, so callers can queue or fail fast.
  void send(Map<String, dynamic> message) {
    final channel = _channel;
    if (channel == null || _status != ConnectionStatus.connected) {
      throw const RealtimeNotConnectedException();
    }
    channel.sink.add(jsonEncode(message));
  }

  Future<void> dispose() async {
    await disconnect();
    await _messages.close();
    await _statusController.close();
  }

  Future<void> _open() async {
    _setStatus(_attempt == 0 ? ConnectionStatus.connecting : ConnectionStatus.reconnecting);
    try {
      final token = await _tokenProvider();
      final uri = _uri.replace(queryParameters: {
        ..._uri.queryParameters,
        if (token != null) 'token': token,
      });
      final channel = _channelFactory(uri);
      await channel.ready; // throws on handshake failure
      if (!_wantConnected) {
        await channel.sink.close(ws_status.normalClosure);
        return;
      }
      _channel = channel;
      _attempt = 0;
      _subscription = channel.stream.listen(
        _onFrame,
        onError: (Object _) => _scheduleReconnect(),
        onDone: _scheduleReconnect,
        cancelOnError: true,
      );
      _setStatus(ConnectionStatus.connected);
      for (final topic in _topicRefs.keys) {
        _trySend({'type': 'subscribe', 'topic': topic});
      }
    } on Object {
      _scheduleReconnect();
    }
  }

  void _onFrame(dynamic frame) {
    if (frame is! String) return;
    try {
      final decoded = jsonDecode(frame);
      if (decoded is Map<String, dynamic>) {
        if (decoded['type'] == 'ping') return _trySend({'type': 'pong'});
        _messages.add(decoded);
      }
    } on FormatException catch (e, st) {
      _messages.addError(e, st);
    }
  }

  void _scheduleReconnect() {
    _subscription?.cancel();
    _subscription = null;
    _channel = null;
    if (!_wantConnected) return _setStatus(ConnectionStatus.disconnected);
    if (_reconnectTimer?.isActive ?? false) return;
    _setStatus(ConnectionStatus.reconnecting);
    _reconnectTimer = Timer(_nextBackoff(), _open);
  }

  /// Exponential backoff with full jitter, capped at [maxBackoff].
  Duration _nextBackoff() {
    final exp = initialBackoff.inMilliseconds * pow(2, _attempt++);
    final capped = min(exp, maxBackoff.inMilliseconds).toInt();
    return Duration(milliseconds: _random.nextInt(capped + 1));
  }

  void _trySend(Map<String, dynamic> message) {
    if (_status == ConnectionStatus.connected) _channel?.sink.add(jsonEncode(message));
  }

  void _setStatus(ConnectionStatus status) {
    if (_status == status) return;
    _status = status;
    if (!_statusController.isClosed) _statusController.add(status);
  }
}

class RealtimeNotConnectedException implements Exception {
  const RealtimeNotConnectedException();
}
```

Notes:
- **Auth:** browsers can't set WebSocket headers, so a token in a query param (or a first "auth" frame) works on every platform. On mobile/desktop you can instead inject a factory using `IOWebSocketChannel.connect(uri, headers: {...}, pingInterval: Duration(seconds: 20))` from `package:web_socket_channel/io.dart`. Fetch a fresh token on every reconnect, because tokens expire.
- **Close codes:** if the server closes with an auth error code (e.g. 4401), stop reconnecting and signal logout instead of retrying forever. Inspect `channel.closeCode` in `onDone`.
- **Adapt the protocol:** the `subscribe`/`unsubscribe`/`ping` frames above are placeholders. Match the backend's (Phoenix channels, Socket.IO, GraphQL subscriptions and Pusher each have their own client package. Wrap that package behind the same `RealtimeClient` API instead).

## Owning the connection lifecycle

Register `RealtimeClient` as a lazy singleton with `dispose:`. Connect and disconnect in response to the auth session, in the app layer (the `App` widget's `State`, see ui-integration.md → Scoping), not inside feature blocs:

```dart
BlocListener<AuthBloc, AuthState>(
  bloc: _authBloc, // locator<AuthBloc>(), app-scoped
  listener: (context, state) => switch (state) {
    AuthStateAuthenticated() => locator<RealtimeClient>().connect(),
    _ => locator<RealtimeClient>().disconnect(),
  },
  child: ...,
)
```

Optionally pause when the app is backgrounded, which saves battery and avoids OS kills:

```dart
// in the App widget's State; call _lifecycle.dispose() in dispose()
late final AppLifecycleListener _lifecycle = AppLifecycleListener(
  onHide: () => locator<RealtimeClient>().disconnect(),
  onShow: () {
    if (_authBloc.state is AuthStateAuthenticated) locator<RealtimeClient>().connect();
  },
);
```

After resuming, refetch via REST anything that may have been missed while disconnected (see `ChatStarted` below).

## Repository

```dart
class ChatRepository {
  ChatRepository({required ApiClient api, required RealtimeClient realtime})
      : _api = api,
        _realtime = realtime;

  final ApiClient _api;
  final RealtimeClient _realtime;

  Future<List<ChatMessage>> fetchHistory(String roomId) async { ... } // REST

  Stream<ChatMessage> watchMessages(String roomId) => _realtime
      .topic('room:$roomId')
      .where((frame) => frame['event'] == 'message')
      .map((frame) => ChatMessage.fromJson(frame['payload'] as Map<String, dynamic>));

  Stream<ConnectionStatus> get connectionStatus => _realtime.statusStream;
  ConnectionStatus get currentConnectionStatus => _realtime.status;

  Future<void> send(String roomId, String clientId, String text) async {
    try {
      _realtime.send({'type': 'message', 'topic': 'room:$roomId', 'clientId': clientId, 'text': text});
    } on RealtimeNotConnectedException {
      await _api.post('/rooms/$roomId/messages', {'clientId': clientId, 'text': text}); // REST fallback
    }
  }
}
```

## Chat bloc

The message model, events and state (one `chat_bloc.freezed.dart` part, as in the bloc skill):

```dart
@freezed
abstract class ChatMessage with _$ChatMessage {
  const factory ChatMessage({
    String? id, // null until the server confirms it
    required String clientId,
    required String text,
    @Default(false) bool failed,
  }) = _ChatMessage;

  factory ChatMessage.pending({required String clientId, required String text}) =>
      ChatMessage(clientId: clientId, text: text);

  factory ChatMessage.fromJson(Map<String, dynamic> json) => _$ChatMessageFromJson(json);
}

@freezed
sealed class ChatEvent with _$ChatEvent {
  const factory ChatEvent.started() = ChatStarted;
  const factory ChatEvent.messageSent({required String clientId, required String text}) = ChatMessageSent;
}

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

```dart
class ChatBloc extends Bloc<ChatEvent, ChatState> {
  ChatBloc({required ChatRepository repository, required String roomId})
      : _repository = repository,
        _roomId = roomId,
        super(ChatState.loading(connection: repository.currentConnectionStatus)) {
    on<ChatStarted>(_onStarted, transformer: restartable());
    on<ChatMessageSent>(_onMessageSent, transformer: sequential());
  }

  final ChatRepository _repository;
  final String _roomId;

  Future<void> _onStarted(ChatStarted event, Emitter<ChatState> emit) async {
    emit(ChatState.loading(connection: state.connection));
    try {
      final history = await _repository.fetchHistory(_roomId);
      emit(ChatState.success(connection: state.connection, messages: history));
    } on ChatException catch (e, st) {
      addError(e, st);
      emit(ChatState.failure(connection: state.connection));
      return; // the retry button dispatches ChatStarted again
    }

    await Future.wait([
      emit.forEach<ChatMessage>(
        _repository.watchMessages(_roomId),
        onData: (m) => _withMessage(state, m),
        onError: (e, st) {
          addError(e, st);
          return state;
        },
      ),
      emit.forEach<ConnectionStatus>(
        _repository.connectionStatus,
        onData: (c) => state.copyWith(connection: c),
      ),
    ]);
  }

  Future<void> _onMessageSent(ChatMessageSent event, Emitter<ChatState> emit) async {
    if (state is! ChatStateSuccess) return;
    final pending = ChatMessage.pending(clientId: event.clientId, text: event.text);
    emit(_withMessage(state, pending));
    try {
      await _repository.send(_roomId, event.clientId, event.text);
    } on Object catch (e, st) {
      addError(e, st);
      emit(_withMessage(state, pending.copyWith(failed: true)));
    }
  }

  static ChatState _withMessage(ChatState state, ChatMessage m) => switch (state) {
        final ChatStateSuccess s => s.copyWith(messages: _upsert(s.messages, m)),
        _ => state,
      };

  /// Dedupe by server id or client id: history and live updates overlap,
  /// and the server echoes our own messages back with the same clientId.
  static List<ChatMessage> _upsert(List<ChatMessage> list, ChatMessage m) {
    final i = list.indexWhere((x) => (m.id != null && x.id == m.id) || x.clientId == m.clientId);
    if (i == -1) return [...list, m];
    return [...list]..[i] = m;
  }
}
```

Why it's built this way:
- `restartable()` on `ChatStarted` means dispatching it again (pull-to-refresh, resume after background) cancels the old subscriptions and starts fresh. Leaving the page disposes `ChatPage`, which closes the bloc, which cancels the `forEach` and unsubscribes the topic through `onCancel`.
- Sends are `sequential()` so messages keep their order.
- Optimistic `pending` messages get reconciled when the server echo arrives with the same `clientId`.
- If the history fails, the handler stops at `failure` without subscribing. The Page's retry dispatches `ChatEvent.started()` again, and `restartable()` makes that safe.
- Messages only exist on `ChatStateSuccess`, so `_withMessage` ignores live messages and sends in any other variant.
- `connection` is declared on every variant, so `state.connection` and `state.copyWith(connection: c)` work without narrowing. It drives an "offline / reconnecting…" banner. The `ChatPage` wraps the banner slot in `BlocSelector<ChatBloc, ChatState, ConnectionStatus>(bloc: _bloc, selector: (s) => s.connection, ...)` and passes the status to a plain `ConnectionBanner(status: ...)` widget.

## Chat cubit (variant)

The same feature as a Cubit. With no `emit.forEach` and no `restartable()`, the cubit has to manage subscriptions and restarts itself:

```dart
class ChatCubit extends Cubit<ChatState> {
  ChatCubit({required ChatRepository repository, required String roomId})
      : _repository = repository,
        _roomId = roomId,
        super(ChatState.loading(connection: repository.currentConnectionStatus));

  final ChatRepository _repository;
  final String _roomId;

  StreamSubscription<ChatMessage>? _messagesSubscription;
  StreamSubscription<ConnectionStatus>? _connectionSubscription;
  int _generation = 0;

  /// Safe to call again (refresh/resume): the latest call wins, like restartable().
  Future<void> start() async {
    final generation = ++_generation;
    await _cancelSubscriptions();
    emit(ChatState.loading(connection: state.connection));
    try {
      final history = await _repository.fetchHistory(_roomId);
      if (isClosed || generation != _generation) return;
      emit(ChatState.success(connection: state.connection, messages: history));
    } on ChatException catch (e, st) {
      addError(e, st);
      if (isClosed || generation != _generation) return;
      emit(ChatState.failure(connection: state.connection));
      return;
    }

    _messagesSubscription = _repository.watchMessages(_roomId).listen(
      (m) => emit(_withMessage(state, m)),
      onError: addError,
    );
    _connectionSubscription = _repository.connectionStatus.listen(
      (c) => emit(state.copyWith(connection: c)),
    );
  }

  Future<void> send(String clientId, String text) async {
    if (state is! ChatStateSuccess) return;
    final pending = ChatMessage.pending(clientId: clientId, text: text);
    emit(_withMessage(state, pending));
    try {
      await _repository.send(_roomId, clientId, text);
    } on Object catch (e, st) {
      addError(e, st);
      if (isClosed) return;
      emit(_withMessage(state, pending.copyWith(failed: true)));
    }
  }

  Future<void> _cancelSubscriptions() async {
    await _messagesSubscription?.cancel();
    await _connectionSubscription?.cancel();
    _messagesSubscription = null;
    _connectionSubscription = null;
  }

  @override
  Future<void> close() async {
    await _cancelSubscriptions();
    return super.close();
  }

  static ChatState _withMessage(ChatState state, ChatMessage m) => switch (state) {
        final ChatStateSuccess s => s.copyWith(messages: _upsert(s.messages, m)),
        _ => state,
      };

  // _withMessage and _upsert: same as ChatBloc
}
```

- The `_generation` check is what `restartable()` gives a Bloc for free. Without it, two overlapping `start()` calls (a quick refresh) both subscribe, and the first subscription is overwritten without being tracked. It then **leaks past `close()`**: the topic stays subscribed on the server and the cubit tries to emit after it was closed. The id-based dedup hides the duplicate messages, so the bug doesn't show up on screen.
- `close()` must cancel both subscriptions, otherwise the topic stays subscribed on the server after leaving the page.
- Cubit calls run concurrently, so two quick `send`s can reach the socket out of order if `send` awaits anything before writing. If ordering must be strict, use the Bloc variant with `sequential()`.
- **Rule of thumb:** a screen with one or two streams and simple actions works fine as a Cubit. Once you need restart + ordering + debounce together, the Bloc version is less code and harder to get wrong.

For high-frequency streams (prices, cursors, typing indicators), throttle at the repository (`stream.throttle(...)` / `sample`) so you don't emit 60 states per second.

## Testing real-time code

- **Bloc:** mock `ChatRepository`. Back `watchMessages` with a `StreamController` you control in the test (see testing.md, "stream-driven blocs").
- **RealtimeClient:** inject `channelFactory` returning a fake. A simple fake implements `WebSocketChannel` with a `StreamController` for incoming frames and a recording sink. Test reconnect timing with `fakeAsync` from `package:fake_async`.
