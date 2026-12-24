// The live socket against a server that wants a DPoP nonce, as Klavidor Server does: the first upgrade is refused
// with one, and the second carries it.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/sync/kemlock/km_device_key.dart';
import 'package:kemlock/features/sync/kemlock/km_live.dart';
import 'package:kemlock/features/sync/kemlock_nonces.dart';
import 'package:kemlock/platform/network.dart';

String? _nonceOf(String? proof) {
  if (proof == null) return null;
  final claims = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(proof.split('.')[1])))) as Map<String, Object?>;
  return claims['nonce'] as String?;
}

void main() {
  late HttpServer server;
  final asked = <String?>[];
  var wanted = 'n-1';

  setUp(() async {
    asked.clear();
    wanted = 'n-1';
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final nonce = _nonceOf(request.headers.value('dpop'));
      asked.add(nonce);
      if (nonce != wanted) {
        request.response
          ..statusCode = 401
          ..headers.set('DPoP-Nonce', wanted)
          ..headers.set('WWW-Authenticate', 'DPoP error="use_dpop_nonce"');
        await request.response.close();
        return;
      }
      final socket = await WebSocketTransformer.upgrade(request);
      socket.add('{"type":"approval"}');
      await socket.close();
    });
  });

  tearDown(() => server.close(force: true));

  test('is opened again with the server’s nonce, which later proofs keep, and with the next one too', () async {
    final nonces = KmServerNonces();
    final key = SoftwareDeviceKey.generate();
    final url = Uri.parse('ws://127.0.0.1:${server.port}/kem/v1/live');
    Future<KmLiveUpgrade> sign() async => KmLiveUpgrade(
      url: url,
      headers: {'DPoP': await nonces.proofs(key).proof('GET', url.replace(scheme: 'http'))},
    );
    Future<List<String>> open() async {
      final first = await sign();
      final socket = await connectWithServerNonce(
        (url, {headers = const {}, pin}) => connectLiveSocket(NetworkGate(() => false), url, headers: headers, pin: pin, allowPlain: true),
        first.url,
        headers: first.headers,
        resign: sign,
        nonces: nonces,
      );
      return socket.frames.toList().timeout(const Duration(seconds: 10));
    }

    expect(await open(), ['{"type":"approval"}']);
    expect(asked, [null, 'n-1']);

    asked.clear();
    expect(await open(), hasLength(1));
    expect(asked, ['n-1']);

    // The server moved on, as it does with time and after a token is renewed
    asked.clear();
    wanted = 'n-2';
    expect(await open(), hasLength(1));
    expect(asked, ['n-1', 'n-2']);
  });
}
