/// Offline mode and the one gate every network request of the app's own
/// code passes (openspec: add-offline-mode). While the switch is on, the
/// gate refuses each request before it is made.
///
/// Read [offlineProvider] to show that a feature is paused; make a client
/// with [gatedClientProvider] or [gatedClientFactory], or call
/// [NetworkGate.check] before opening a connection any other way; read an
/// answer with [readAnswer], which stops at a limit:
///
/// ```dart
/// final client = ref.watch(gatedClientProvider);
/// ref.read(networkGateProvider).check(server);
/// ref.read(offlineProvider.notifier).set(true);
/// ```
///
/// `test/platform/network_callers_test.dart` fails when a file other than
/// this one and the three it names makes a client, a socket, a browser
/// launch or a store call.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart' as hash;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../core/network/answers.dart';
import '../core/providers.dart';
import '../core/storage/key_value_store.dart';
import '../vault/vault_registry.dart';

export '../core/network/answers.dart';

/// Whether [store] says offline mode is on: [keyOffline] holds `{"on": true}`.
/// Absent, or anything else, is off.
bool readOffline(KeyValueStore store) {
  final raw = store.getItem(keyOffline);
  if (raw == null) return false;
  try {
    final json = jsonDecode(raw);
    return json is Map<String, Object?> && json['on'] == true;
  } on FormatException {
    return false;
  }
}

/// Offline mode: one switch for the phone, off until turned on, kept
/// across restarts and through a reset.
class Offline extends Notifier<bool> {
  @override
  bool build() {
    watchKeys(ref, [keyOffline]);
    return readOffline(ref.watch(keyValueStoreProvider));
  }

  /// Turns offline mode on or off. Off removes the key.
  void set(bool on) {
    final store = ref.read(keyValueStoreProvider);
    if (on) {
      store.setItem(keyOffline, jsonEncode({'on': true}));
    } else {
      store.removeItem(keyOffline);
    }
  }
}

/// Whether offline mode is on.
final offlineProvider = NotifierProvider<Offline, bool>(Offline.new);

/// What the gate throws in place of making a request while offline mode is
/// on. It is an [http.ClientException], so code that already handles a
/// failed request handles it.
class OfflineException extends http.ClientException {
  OfflineException([Uri? uri]) : super('Offline mode is on.', uri);
}

/// Decides whether a request may be made.
class NetworkGate {
  const NetworkGate(this._offline);

  final bool Function() _offline;

  /// Whether offline mode is on now.
  bool get offline => _offline();

  /// Throws an [OfflineException] while offline mode is on. Call it before
  /// anything that opens a connection; [uri] is where it would have gone.
  void check([Uri? uri]) {
    if (offline) throw OfflineException(uri);
  }
}

/// The gate. It reads the stored switch each time, so it is right from the
/// moment the switch is written.
final networkGateProvider = Provider<NetworkGate>((ref) {
  final store = ref.watch(keyValueStoreProvider);
  return NetworkGate(() => readOffline(store));
});

/// A client whose every request passes the gate first. The client it wraps
/// is made on the first request the gate lets through, so making a
/// [GatedClient] opens nothing.
class GatedClient extends http.BaseClient {
  GatedClient(this._make, this._gate);

  final http.Client Function() _make;
  final NetworkGate _gate;
  http.Client? _inner;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    _gate.check(request.url);
    return (_inner ??= _make()).send(request);
  }

  @override
  void close() {
    _inner?.close();
    _inner = null;
  }
}

/// Makes the plain client [gatedClientProvider] wraps. Tests override it
/// with a `MockClient` to see what the gate lets through.
final plainClientProvider = Provider<http.Client Function()>(
  (ref) =>
      () => http.Client(),
);

/// A gated client over a plain one, for requests that need no pinned
/// certificate.
final gatedClientProvider = Provider<http.Client>((ref) {
  final client = GatedClient(ref.watch(plainClientProvider), ref.watch(networkGateProvider));
  ref.onDispose(client.close);
  return client;
});

/// A factory of gated clients over [make], for the servers, which makes a
/// client per pinned certificate.
http.Client Function(String? pin) gatedClientFactory(NetworkGate gate, http.Client Function(String? pin) make) =>
    (pin) => GatedClient(() => make(pin), gate);

class _IoLiveSocket implements LiveSocket {
  _IoLiveSocket(this._socket, this._client)
    : frames = _socket.where((frame) => frame is String && frame.length <= maxLiveFrameBytes).cast<String>() {
    unawaited(_socket.done.then<void>((_) => _closeClient(), onError: (Object _) => _closeClient()));
  }

  final WebSocket _socket;
  final HttpClient _client;
  var _clientClosed = false;

  @override
  final Stream<String> frames;

  void _closeClient() {
    if (_clientClosed) return;
    _clientClosed = true;
    _client.close(force: true);
  }

  @override
  Future<void> close() async {
    try {
      await _socket.close(WebSocketStatus.normalClosure);
    } on Object {
      // Already closed, or the far end is gone
    } finally {
      _closeClient();
    }
  }
}

/// The server answered the upgrade of a live socket with something else: a 401 asking for a DPoP nonce, say.
class LiveSocketRefused extends WebSocketException {
  LiveSocketRefused(this.status, this.headers) : super('The server refused the upgrade with $status');

  final int status;

  /// The answer's headers, by their lower-case names.
  final Map<String, String> headers;
}

/// Opens a WebSocket through the gate, with dart:io's own: the only place the app makes one. The gate refuses it
/// while offline mode is on, an address that isn't `wss` is refused (`ws` only when [allowPlain], which tests use
/// on loopback), and a certificate the system doesn't trust is accepted only when its SHA-256 is [pin], as the
/// pinned HTTP client of Klavidor Server does. The upgrade follows no redirect, and it is made by hand since
/// `WebSocket.connect` keeps a refusal's headers to itself: a [LiveSocketRefused] carries them.
Future<LiveSocket> connectLiveSocket(
  NetworkGate gate,
  Uri url, {
  Map<String, String> headers = const {},
  String? pin,
  bool allowPlain = false,
  Duration timeout = const Duration(seconds: 30),
}) async {
  gate.check(url);
  if (url.scheme != 'wss' && !(allowPlain && url.scheme == 'ws')) {
    throw WebSocketException('The live socket needs wss.');
  }
  final client = HttpClient()
    ..connectionTimeout = timeout
    ..autoUncompress = false;
  if (pin != null) {
    final wanted = pin.replaceAll(RegExp('[^0-9A-Fa-f]'), '').toUpperCase();
    client.badCertificateCallback = (certificate, host, port) {
      final got = hash.sha256.convert(certificate.der).bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join().toUpperCase();
      return got == wanted;
    };
  }
  try {
    final socket = await _upgrade(client, url, headers).timeout(timeout);
    socket.pingInterval = liveSocketPing;
    return _IoLiveSocket(socket, client);
  } on Object {
    client.close(force: true);
    rethrow;
  }
}

/// The client's side of RFC 6455's opening handshake, as `WebSocket.connect` makes it.
Future<WebSocket> _upgrade(HttpClient client, Uri url, Map<String, String> headers) async {
  final request = await client.openUrl('GET', url.replace(scheme: url.scheme == 'wss' ? 'https' : 'http'));
  request.followRedirects = false;
  final random = Random.secure();
  final key = base64.encode(List<int>.generate(16, (_) => random.nextInt(256)));
  headers.forEach(request.headers.set);
  request.headers
    ..set(HttpHeaders.connectionHeader, 'Upgrade')
    ..set(HttpHeaders.upgradeHeader, 'websocket')
    ..set(HttpHeaders.cacheControlHeader, 'no-cache')
    ..set('sec-websocket-key', key)
    ..set('sec-websocket-version', '13');
  final response = await request.close();
  if (response.statusCode != HttpStatus.switchingProtocols) {
    final answered = <String, String>{};
    response.headers.forEach((name, values) => answered[name.toLowerCase()] = values.join(', '));
    throw LiveSocketRefused(response.statusCode, answered);
  }
  final accept = base64.encode(hash.sha1.convert(utf8.encode('${key}258EAFA5-E914-47DA-95CA-C5AB0DC85B11')).bytes);
  if (response.headers.value('sec-websocket-accept') != accept) throw const WebSocketException('The upgrade answered wrongly');
  return WebSocket.fromUpgradedSocket(await response.detachSocket(), serverSide: false);
}

/// Opens the live socket of the app, through the gate. Tests override it with a fake server.
final liveSocketConnectorProvider = Provider<LiveSocketConnector>((ref) {
  final gate = ref.watch(networkGateProvider);
  return (url, {headers = const {}, pin}) => connectLiveSocket(gate, url, headers: headers, pin: pin);
});

/// The backstop `main` installs as `HttpOverrides.global`: while offline
/// mode is on, no `dart:io` HTTP client can be made, by the app's code or a
/// package's. The gate is still what the app's own requests go through:
/// this sees neither raw sockets nor native code.
class GatedHttpOverrides extends HttpOverrides {
  GatedHttpOverrides(this._gate);

  final NetworkGate _gate;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    _gate.check();
    return super.createHttpClient(context);
  }
}
