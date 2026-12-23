import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/core/storage/key_value_store.dart';
import 'package:kemlock/vault/vault_deletion.dart';
import 'package:kemlock/vault/vault_registry.dart';

void main() {
  test('finishes at launch a deletion the app was killed in the middle of', () {
    // The config went before the kill, the entries did not
    final store = KeyValueStore.memory({keyDeletingVault: mainVault, 'backmycodes_data': 'sealed', 'backmycodes_locale': 'fr'});

    expect(finishCutShortDelete(store, VaultRegistry(store)), isTrue);

    expect(store.getItem('backmycodes_data'), isNull);
    expect(store.getItem(keyDeletingVault), isNull);
    expect(store.getItem('backmycodes_locale'), 'fr', reason: 'the phone’s own settings stay');
    expect(finishCutShortDelete(store, VaultRegistry(store)), isFalse);
  });

  test('leaves no mark behind a deletion that finished, and keeps the other vault', () {
    final store = KeyValueStore.memory({'backmycodes_data': 'first', 'backmycodes_data::0a0b0c0d0e0f': 'other'});

    removeVaultMarked(store, VaultRegistry(store), mainVault);

    expect(store.getItem('backmycodes_data'), isNull);
    expect(store.getItem('backmycodes_data::0a0b0c0d0e0f'), 'other');
    expect(store.getItem(keyDeletingVault), isNull);
  });
}
