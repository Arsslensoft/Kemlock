/// The Secret Key of a Klavidor Server account on this phone (`km_secret_key_store.dart`), kept as a sealed value of the
/// open vault, beside the account's own keys (`keyKemlockAccount`): the vault's key protects both, and both go with the
/// vault. The server never has the Secret Key, so a phone that signs in again needs it, and the Emergency Sheet is how a
/// person keeps a copy of their own.
///
/// "Turn off" removes the keys ([keyKemlockSecretKeys]) but leaves the downgrade pins ([keyKemlockPins]), so a server that
/// later answers with a weaker protocol than this phone saw for the account is still refused. The pins include the `sig2`
/// identity key of the server's `opaque2` handshake, which the first verified sign-in leaves ([pinOpaque2ServerKey]): a server
/// that later advertises another identity is refused as a downgrade, in a sign-in and in a password change alike.
library;

import 'dart:typed_data';

import '../../../crypto/account/encoding.dart';
import '../../../crypto/account/secret_key.dart';
import '../kemlock/km_account_changes.dart' show KmHeldSecretKey;
import '../kemlock/km_host.dart' show KmVaultValues;
import '../kemlock/km_secret_key_store.dart';

/// Where the Secret Keys are kept.
const keyKemlockSecretKeys = 'backmycodes_kemlock_secret_keys';

/// Where the downgrade pins are kept.
const keyKemlockPins = 'backmycodes_kemlock_pins';

/// [KmSecretKeyStore] over the open vault's sealed values.
class VaultKmSecretKeyStore implements KmSecretKeyStore {
  VaultKmSecretKeyStore(this.values);

  final KmVaultValues values;

  String _slot(Uri server, String id) => '${server.origin}|$id';
  String _pinSlot(Uri server, String email) => '${server.origin}|${email.trim().toLowerCase()}';

  Future<Map<String, Object?>> _read(String key) async {
    final stored = await values.load(key);
    return stored is Map<String, Object?> ? Map<String, Object?>.of(stored) : <String, Object?>{};
  }

  Map<String, Object?> _section(Map<String, Object?> record, String name) {
    final section = record[name];
    return section is Map<String, Object?> ? Map<String, Object?>.of(section) : <String, Object?>{};
  }

  Future<String?> _loadText(String section, Uri server, String userId) async {
    final value = _section(await _read(keyKemlockSecretKeys), section)[_slot(server, userId)];
    return value is String ? value : null;
  }

  Future<void> _saveText(String section, Uri server, String userId, String text) async {
    final record = await _read(keyKemlockSecretKeys);
    record[section] = {..._section(record, section), _slot(server, userId): text};
    await values.save(keyKemlockSecretKeys, record);
  }

  Future<void> _deleteText(String section, Uri server, String userId) async {
    final record = await _read(keyKemlockSecretKeys);
    record[section] = _section(record, section)..remove(_slot(server, userId));
    await values.save(keyKemlockSecretKeys, record);
  }

  @override
  Future<KmSecretKey?> loadSecretKey(Uri server, String userId) async {
    final text = await _loadText('v1', server, userId);
    if (text == null) return null;
    try {
      return KmSecretKey.parse(text);
    } on Sk1Exception {
      return null;
    }
  }

  @override
  Future<void> saveSecretKey(Uri server, String userId, KmSecretKey key) => _saveText('v1', server, userId, key.format());

  @override
  Future<void> deleteSecretKey(Uri server, String userId) => _deleteText('v1', server, userId);

  @override
  Future<KmSecretKeyV2?> loadSecretKeyV2(Uri server, String userId) async {
    final text = await _loadText('v2', server, userId);
    if (text == null) return null;
    try {
      return KmSecretKeyV2.parse(text);
    } on Sk2Exception {
      return null;
    }
  }

  @override
  Future<void> saveSecretKeyV2(Uri server, String userId, KmSecretKeyV2 key) => _saveText('v2', server, userId, key.format());

  @override
  Future<void> deleteSecretKeyV2(Uri server, String userId) => _deleteText('v2', server, userId);

  Future<int> _pin(String section, Uri server, String email, int fallback) async =>
      switch (_section(await _read(keyKemlockPins), section)[_pinSlot(server, email)]) {
        final int version => version,
        _ => fallback,
      };

  Future<void> _setPin(String section, Uri server, String email, int version, int fallback) async {
    final record = await _read(keyKemlockPins);
    final pins = _section(record, section);
    final current = switch (pins[_pinSlot(server, email)]) {
      final int known => known,
      _ => fallback,
    };
    if (version <= current) return;
    pins[_pinSlot(server, email)] = version;
    record[section] = pins;
    await values.save(keyKemlockPins, record);
  }

  @override
  Future<int> minSecretKeyVersion(Uri server, String email) => _pin('secretKey', server, email, 0);

  @override
  Future<void> pinSecretKeyVersion(Uri server, String email, int version) => _setPin('secretKey', server, email, version, 0);

  @override
  Future<int> minAuthProtocolVersion(Uri server, String email) => _pin('auth', server, email, 1);

  @override
  Future<void> pinAuthProtocolVersion(Uri server, String email, int version) => _setPin('auth', server, email, version, 1);

  /// The server's `opaque2` identity key (2,624 bytes) the first verified sign-in saw, or null when none was seen.
  Future<Uint8List?> opaque2ServerKey(Uri server) async {
    final text = _section(await _read(keyKemlockPins), 'opaque2Key')[server.origin];
    if (text is! String) return null;
    try {
      return b64urlDecode(text);
    } on FormatException {
      return null;
    }
  }

  /// Keeps [key] as the server's `opaque2` identity key. The first one stays: another is a changed identity, which a sign-in
  /// refuses, never a key to replace the pin with.
  Future<void> pinOpaque2ServerKey(Uri server, Uint8List key) async {
    final record = await _read(keyKemlockPins);
    final keys = _section(record, 'opaque2Key');
    if (keys.containsKey(server.origin)) return;
    keys[server.origin] = b64urlEncode(key);
    record['opaque2Key'] = keys;
    await values.save(keyKemlockPins, record);
  }

  /// Both versions of the key held for the account, for the work that needs it (a password proof, the Emergency Sheet).
  Future<KmHeldSecretKey> held(Uri server, String userId) async =>
      KmHeldSecretKey(v1: await loadSecretKey(server, userId), v2: await loadSecretKeyV2(server, userId));

  /// Forgets every Secret Key, as "Turn off" does; the pins stay.
  void clearKeys() => values.remove(keyKemlockSecretKeys);
}
