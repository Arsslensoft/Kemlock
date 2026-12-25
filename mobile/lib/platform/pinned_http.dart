/// The HTTP client the servers are talked to through: the system's trust for
/// certificates, plus, for a server with a self-signed certificate, the one
/// certificate the user compared and pinned at setup.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:kemlock_core/core/storage/key_value_store.dart';

/// The SHA-256 of a certificate's DER bytes, as pairs of upper-case hex
/// digits joined by colons, the way browsers and `openssl` show it.
String certificateFingerprint(List<int> der) =>
    sha256.convert(der).bytes.map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase()).join(':');

/// A fingerprint however it was written or pasted: hex digits only, upper case.
String normalizeFingerprint(String fingerprint) => fingerprint.replaceAll(RegExp('[^0-9A-Fa-f]'), '').toUpperCase();

/// A client that trusts what the system trusts and, when [pin] is set, a
/// certificate the system doesn't trust but whose fingerprint is [pin].
/// Nothing else is accepted: never "any certificate".
http.Client pinnedHttpClient({String? pin}) {
  final io = HttpClient()..connectionTimeout = const Duration(seconds: 30);
  if (pin != null) {
    final wanted = normalizeFingerprint(pin);
    io.badCertificateCallback = (certificate, host, port) => normalizeFingerprint(certificateFingerprint(certificate.der)) == wanted;
  }
  return _FreshConnections(IOClient(io));
}

/// Lets the app notice a connection the far end closed before it picks one for the next request. While the phone is busy, as
/// when it checks the signatures of many spaces, it hears nothing, and a proxy that keeps an idle connection for 5 seconds
/// (Apache's default) has closed the one the last request used. The next one would be sent over it and fail.
class _FreshConnections extends http.BaseClient {
  _FreshConnections(this._inner);

  final http.Client _inner;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    // One turn of the event loop: what came in meanwhile is dealt with first
    await Future<void>.delayed(Duration.zero);
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}

/// The fingerprint of the certificate [server] shows, when the system
/// doesn't trust it; null when it does, or when nothing answers. Nothing is
/// sent but the TLS handshake.
Future<String?> untrustedCertificate(Uri server, {Duration timeout = const Duration(seconds: 15)}) async {
  X509Certificate? seen;
  try {
    final socket = await SecureSocket.connect(
      server.host,
      server.hasPort ? server.port : 443,
      timeout: timeout,
      onBadCertificate: (certificate) {
        seen = certificate;
        return false;
      },
    );
    socket.destroy();
  } catch (_) {
    // A refused certificate ends the handshake; anything else means no answer
  }
  final certificate = seen;
  return certificate == null ? null : certificateFingerprint(certificate.der);
}

/// The certificates the person compared and trusted on this phone, one for each server by host and port, each with the
/// vaults whose settings use that server. A certificate goes when the last of them stops using it, or when the person
/// takes it back. That it was taken back is kept while the server is used, since a vault's settings may name the
/// certificate too. An erase of the app removes everything here.
class CertificatePins {
  CertificatePins(this._store);

  /// With `::` and no vault's id after it, the key is no vault's (`VaultRegistry.keysOf`): the pins are the phone's, and
  /// deleting one vault leaves them to the others.
  static const _key = 'backmycodes_cert_pins::phone';

  final KeyValueStore _store;

  final _listeners = <void Function(String origin)>{};

  /// The server [server] is on, as certificates are trusted: by host and port.
  static String originOf(Uri server) => '${server.host.toLowerCase()}:${server.hasPort ? server.port : 443}';

  /// By server: `pin`, absent once taken back, and `vaults`, the ids of those that use it.
  Map<String, Map<String, Object?>> _read() {
    try {
      final held = jsonDecode(_store.getItem(_key) ?? '{}');
      if (held is Map<String, Object?>) {
        return {
          for (final MapEntry(:key, :value) in held.entries)
            if (value is Map<String, Object?>) key: value,
        };
      }
    } on FormatException {
      // Read as none
    }
    return {};
  }

  void _write(Map<String, Map<String, Object?>> pins) => _store.setItem(_key, jsonEncode(pins));

  static List<String> _vaultsOf(Map<String, Object?>? entry) => [
    if (entry?['vaults'] case final List<Object?> ids) ...ids.whereType<String>(),
  ];

  /// The fingerprint trusted for [server], or null.
  String? pinFor(Uri server) => switch (_read()[originOf(server)]?['pin']) {
    final String pin => pin,
    _ => null,
  };

  /// The certificate to accept from [server]: the one trusted here, else [saved], the one a vault's settings name,
  /// unless what was trusted for this server has been taken back.
  String? trustedFor(Uri server, String? saved) => switch (_read()[originOf(server)]) {
    null => saved,
    final entry => entry['pin'] as String?,
  };

  /// Trusts [fingerprint] for [server], in place of any earlier one. Only for the person's own explicit choice.
  void trust(Uri server, String fingerprint) {
    final pins = _read();
    final origin = originOf(server);
    pins[origin] = {'pin': fingerprint, 'vaults': _vaultsOf(pins[origin])};
    _write(pins);
  }

  /// Takes back what was trusted for [server], whatever a vault's settings name, and closes the connections to it.
  void takeBack(Uri server) {
    final pins = _read();
    final origin = originOf(server);
    pins[origin] = {'vaults': _vaultsOf(pins[origin])};
    _write(pins);
    for (final listener in [..._listeners]) {
      listener(origin);
    }
  }

  /// The settings of the vault [vault] use [servers], and [vaults] are the phone's: what the last vault to use a server
  /// stopped using goes.
  void keep(String vault, Iterable<Uri> servers, {required Iterable<String> vaults}) {
    final pins = _read();
    if (pins.isEmpty) return;
    final before = jsonEncode(pins);
    final used = {for (final server in servers) originOf(server)};
    final there = vaults.toSet();
    pins.removeWhere((origin, entry) {
      final held = _vaultsOf(entry);
      final users = held.where(there.contains).toSet();
      used.contains(origin) ? users.add(vault) : users.remove(vault);
      entry['vaults'] = [...users];
      return held.isNotEmpty && users.isEmpty;
    });
    if (jsonEncode(pins) != before) _write(pins);
  }

  /// Drops the certificates no vault's settings ever used, trusted in a setup that was left. Only for a time when no
  /// setup can be under way: the start of the app.
  void sweep() {
    final pins = _read();
    final left = pins.length;
    pins.removeWhere((_, entry) => entry['pin'] != null && _vaultsOf(entry).isEmpty);
    if (pins.length != left) _write(pins);
  }

  /// Calls [listener] with each server whose certificate is taken back.
  void listen(void Function(String origin) listener) => _listeners.add(listener);

  void unlisten(void Function(String origin) listener) => _listeners.remove(listener);
}

/// Sends each request with the certificate trusted for its own server: the one in [pins], else [fallback], the one a
/// saved target carries, for the server this client is made for alone: the first it is used with. Without either, only
/// what the system trusts is accepted. No redirect is followed by what sends through it (WebDAV, the Klavidor API).
class OriginPinnedClient extends http.BaseClient {
  OriginPinnedClient(this.pins, this.make, {this.fallback});

  final CertificatePins pins;
  final http.Client Function(String? pin) make;
  final String? fallback;
  final _clients = <(String origin, String? pin), http.Client>{};
  String? _home;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final origin = CertificatePins.originOf(request.url);
    final pin = pins.trustedFor(request.url, origin == (_home ??= origin) ? fallback : null);
    pins.listen(_takenBack);
    return (_clients[(origin, pin)] ??= make(pin)).send(request);
  }

  /// A connection made with the certificate that was taken back ends now, whatever it is doing.
  void _takenBack(String origin) => _clients.removeWhere((key, client) {
    if (key.$1 != origin) return false;
    client.close();
    return true;
  });

  @override
  void close() {
    pins.unlisten(_takenBack);
    for (final client in _clients.values) {
      client.close();
    }
    _clients.clear();
  }
}
