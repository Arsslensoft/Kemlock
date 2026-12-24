/// Klavidor Server's DPoP nonces (RFC 9449, section 9), for the requests core's `KmApi` doesn't make: the live socket's
/// upgrade. Core makes a new [KmDpop] for each connection, which knows no nonce, so what a server last said is kept
/// here, and a socket refused for want of one is opened once more with a proof that carries it.
library;

import 'dart:io' show HttpDate;

import '../../core/network/answers.dart' show LiveSocket, LiveSocketConnector;
import '../../platform/network.dart' show LiveSocketRefused;
import 'kemlock/km_device_key.dart';
import 'kemlock/km_dpop.dart';
import 'kemlock/km_live.dart' show KmLiveUpgrade;

/// The nonce, and how far the clock is off, per server. Neither is a secret.
class KmServerNonces {
  final _nonces = <String, ({Uri url, String nonce, int offset})>{};

  /// Proofs by [key] that start with what each server last said.
  KmDpop proofs(DeviceKey key, {DateTime Function() clock = DateTime.now}) {
    final proofs = _NoncedDpop(key, this, clock);
    for (final seen in _nonces.values) {
      proofs.seed(seen.url, {
        'dpop-nonce': seen.nonce,
        if (seen.offset != 0) 'date': HttpDate.format(clock().add(Duration(seconds: seen.offset))),
      });
    }
    return proofs;
  }

  void _keep(Uri url, String nonce, int offset) => _nonces['${url.host}:${url.port}'] = (url: url, nonce: nonce, offset: offset);

  /// Takes the nonce of an answer from the server at [url], which proofs made from now on carry.
  void observe(Uri url, Map<String, String> headers) {
    final nonce = headers['dpop-nonce'];
    if (nonce == null || nonce.isEmpty) return;
    _keep(url, nonce, _nonces['${url.host}:${url.port}']?.offset ?? 0);
  }
}

class _NoncedDpop extends KmDpop {
  _NoncedDpop(super.key, this._kept, DateTime Function() clock) : super(clock: clock);

  final KmServerNonces _kept;

  void seed(Uri url, Map<String, String> headers) => super.observe(url, headers);

  @override
  void observe(Uri url, Map<String, String> headers) {
    super.observe(url, headers);
    final nonce = nonceFor(url);
    if (nonce != null) _kept._keep(url, nonce, offsetFor(url));
  }
}

/// The app's one, for the whole run.
final kmServerNonces = KmServerNonces();

/// Opens the live socket with [connect]. A server that refuses it for want of the current nonce is asked once more,
/// with what [resign] makes now that the nonce is known.
Future<LiveSocket> connectWithServerNonce(
  LiveSocketConnector connect,
  Uri url, {
  Map<String, String> headers = const {},
  String? pin,
  required Future<KmLiveUpgrade> Function() resign,
  KmServerNonces? nonces,
}) async {
  try {
    return await connect(url, headers: headers, pin: pin);
  } on LiveSocketRefused catch (refused) {
    if (refused.status != 401 || refused.headers['dpop-nonce'] == null) rethrow;
    // The proof names the https address, which is what the server sees
    (nonces ?? kmServerNonces).observe(url.replace(scheme: url.scheme == 'wss' ? 'https' : 'http'), refused.headers);
    final again = await resign();
    return connect(again.url, headers: again.headers, pin: again.pin);
  }
}
