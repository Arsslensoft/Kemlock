// The Secret Keys and downgrade pins kept in the vault's sealed values.
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/crypto/account/secret_key.dart';
import 'package:kemlock/features/sync/account/kemlock_secret_keys.dart';

import '../kemlock/km_phone_kit.dart';

final _server = Uri.parse('https://kem.example.com');
const _user = '00000000-0000-4000-8000-000000000001';

void main() {
  test('keeps both versions of the key by server and account, and gives them back', () async {
    final values = KmMemoryValues();
    final store = VaultKmSecretKeyStore(values);
    final v1 = KmSecretKey.generate();
    final v2 = KmSecretKeyV2.generate();

    await store.saveSecretKey(_server, _user, v1);
    await store.saveSecretKeyV2(_server, _user, v2);

    expect((await store.loadSecretKey(_server, _user))!.format(), v1.format());
    expect((await store.loadSecretKeyV2(_server, _user))!.format(), v2.format());
    expect(await store.loadSecretKey(_server, '00000000-0000-4000-8000-000000000002'), isNull);
    expect(await store.loadSecretKey(Uri.parse('https://other.example.com'), _user), isNull);
    final held = await store.held(_server, _user);
    expect(held.v1, isNotNull);
    expect(held.v2, isNotNull);
  });

  test('a key is stored as text in one sealed value, never as raw bytes elsewhere', () async {
    final values = KmMemoryValues();
    final key = KmSecretKey.generate();
    await VaultKmSecretKeyStore(values).saveSecretKey(_server, _user, key);

    expect(values.values.keys, [keyKemlockSecretKeys]);
    expect(values.values.toString(), contains(key.format()));
  });

  test('deleting forgets one version and leaves the other', () async {
    final store = VaultKmSecretKeyStore(KmMemoryValues());
    await store.saveSecretKey(_server, _user, KmSecretKey.generate());
    await store.saveSecretKeyV2(_server, _user, KmSecretKeyV2.generate());

    await store.deleteSecretKey(_server, _user);

    expect(await store.loadSecretKey(_server, _user), isNull);
    expect(await store.loadSecretKeyV2(_server, _user), isNotNull);
  });

  test('a stored key that no longer parses reads as none', () async {
    final values = KmMemoryValues();
    await values.save(keyKemlockSecretKeys, {
      'v1': {'${_server.origin}|$_user': 'KL1-garbage'},
    });

    expect(await VaultKmSecretKeyStore(values).loadSecretKey(_server, _user), isNull);
  });

  test('pins only go up, and removing the keys leaves them', () async {
    final values = KmMemoryValues();
    final store = VaultKmSecretKeyStore(values);
    expect(await store.minSecretKeyVersion(_server, 'Me@Example.com'), 0);
    expect(await store.minAuthProtocolVersion(_server, 'me@example.com'), 1);

    await store.pinSecretKeyVersion(_server, 'me@example.com', 2);
    await store.pinSecretKeyVersion(_server, 'me@example.com', 1);
    await store.pinAuthProtocolVersion(_server, 'me@example.com', 2);
    await store.saveSecretKeyV2(_server, _user, KmSecretKeyV2.generate());
    store.clearKeys();

    expect(await store.minSecretKeyVersion(_server, 'ME@example.com'), 2);
    expect(await store.minAuthProtocolVersion(_server, 'me@example.com'), 2);
    expect(await store.loadSecretKeyV2(_server, _user), isNull);
  });
}
