// Every request is sent with the certificate trusted for its own server, and no other.
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kemlock/platform/pinned_http.dart';
import 'package:kemlock_core/core/storage/key_value_store.dart';

void main() {
  test('each server is reached with its own certificate, one trusted later over the saved one', () async {
    final pins = CertificatePins(KeyValueStore.memory());
    final used = <String?>[];
    final client = OriginPinnedClient(pins, (pin) => MockClient((request) async {
      used.add(pin);
      return http.Response('', 200);
    }), fallback: 'OLD');
    final server = Uri.parse('https://Dav.example.com/files/');

    await client.get(server);
    pins.trust(server, 'NEW');
    await client.get(Uri.parse('https://dav.example.com:443/other'));
    await client.get(Uri.parse('https://dav.example.com:8443/'));

    expect(used, ['OLD', 'NEW', 'OLD']);
  });
}
