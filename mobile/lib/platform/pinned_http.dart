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
  return IOClient(io);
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

/// The certificates the person compared and trusted on this phone, one for each server by host and port. An erase of the
/// app removes them with everything else.
class CertificatePins {
  CertificatePins(this._store);

  /// With `::` and no vault's id after it, the key is no vault's (`VaultRegistry.keysOf`): the pins are the phone's, and
  /// deleting one vault leaves them to the others.
  static const _key = 'backmycodes_cert_pins::phone';

  final KeyValueStore _store;

  static String _origin(Uri server) => '${server.host.toLowerCase()}:${server.hasPort ? server.port : 443}';

  Map<String, Object?> _read() {
    try {
      final held = jsonDecode(_store.getItem(_key) ?? '{}');
      return held is Map<String, Object?> ? held : {};
    } on FormatException {
      return {};
    }
  }

  /// The fingerprint trusted for [server], or null.
  String? pinFor(Uri server) => switch (_read()[_origin(server)]) {
    final String pin => pin,
    _ => null,
  };

  /// Trusts [fingerprint] for [server], in place of any earlier one. Only for the person's own explicit choice.
  void trust(Uri server, String fingerprint) => _store.setItem(_key, jsonEncode({..._read(), _origin(server): fingerprint}));
}

/// Sends each request with the certificate trusted for its own server: the one in [pins], else [fallback], the one a
/// saved target carries, for the server this client is made for alone: the first it is used with. Without either, only
/// what the system trusts is accepted. No redirect is followed by what sends through it (WebDAV, the Kemlock API).
class OriginPinnedClient extends http.BaseClient {
  OriginPinnedClient(this.pins, this.make, {this.fallback});

  final CertificatePins pins;
  final http.Client Function(String? pin) make;
  final String? fallback;
  final _clients = <String?, http.Client>{};
  String? _home;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final origin = CertificatePins._origin(request.url);
    final pin = pins.pinFor(request.url) ?? (origin == (_home ??= origin) ? fallback : null);
    return (_clients[pin] ??= make(pin)).send(request);
  }

  @override
  void close() {
    for (final client in _clients.values) {
      client.close();
    }
  }
}
