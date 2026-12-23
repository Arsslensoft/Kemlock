// Every request is sent with the certificate trusted for its own server, and no other.
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kemlock/platform/pinned_http.dart';
import 'package:kemlock/vault/vault_registry.dart';
import 'package:kemlock_core/core/storage/key_value_store.dart';

void main() {
  test('each server is reached with its own certificate, one trusted later over the saved one', () async {
    final pins = CertificatePins(KeyValueStore.memory());
    final used = <String?>[];
    final client = OriginPinnedClient(
      pins,
      (pin) => MockClient((request) async {
        used.add(pin);
        return http.Response('', 200);
      }),
      fallback: 'OLD',
    );
    final server = Uri.parse('https://Dav.example.com/files/');

    await client.get(server);
    pins.trust(server, 'NEW');
    await client.get(Uri.parse('https://dav.example.com:443/other'));
    await client.get(Uri.parse('https://dav.example.com:8443/'));

    // The saved certificate was confirmed for the first server alone: another port is another server
    expect(used, ['OLD', 'NEW', null]);
  });

  test('the saved certificate of one server is never accepted from another', () async {
    final used = <String?>[];
    final client = OriginPinnedClient(
      CertificatePins(KeyValueStore.memory()),
      (pin) => MockClient((request) async {
        used.add(pin);
        return http.Response('', 200);
      }),
      fallback: 'SAVED',
    );

    await client.get(Uri.parse('https://kem.example.com/kem/v1/config'));
    await client.get(Uri.parse('https://id.example.com/.well-known/assetlinks.json'));
    await client.get(Uri.parse('https://kem.example.com/kem/v1/config'));

    expect(used, ['SAVED', null, 'SAVED']);
  });

  test('deleting a vault leaves the phone’s trusted certificates, and an erase of every vault removes them', () {
    final store = KeyValueStore.memory();
    final vaults = VaultRegistry(store);
    final server = Uri.parse('https://kem.example.com');
    CertificatePins(store).trust(server, 'AB12');

    vaults.removeVaultData(mainVault);
    expect(CertificatePins(store).pinFor(server), 'AB12');

    vaults.removeAllVaults();
    expect(CertificatePins(store).pinFor(server), isNull);
  });
}
