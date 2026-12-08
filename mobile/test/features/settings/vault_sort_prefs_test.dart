import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/core/providers.dart';
import 'package:kemlock/core/storage/key_value_store.dart';
import 'package:kemlock/features/settings/prefs.dart';

void main() {
  late KeyValueStore store;
  late ProviderContainer container;

  setUp(() {
    store = KeyValueStore.memory();
    container = ProviderContainer(overrides: [keyValueStoreProvider.overrideWithValue(store)]);
    addTearDown(container.dispose);
  });

  test('the Vault tab sorts by name until another order is chosen, and writes nothing for it', () {
    expect(container.read(prefsProvider).vaultSort, VaultSort.name);
    expect(container.read(prefsProvider).toJson().containsKey('vaultSort'), isFalse);
  });

  for (final sort in VaultSort.values) {
    test('keeps ${sort.name} for the next opening', () {
      container.read(prefsProvider.notifier).update((prefs) => prefs.copyWith(vaultSort: sort));

      expect(container.read(prefsProvider).vaultSort, sort);
      expect(Prefs.parse(store.getItem(prefsKey)).vaultSort, sort);
    });
  }

  test('reads a sort it does not know as the default, and keeps the other settings', () {
    final prefs = Prefs.fromJson(jsonDecode('{"vaultSort": "shuffled", "lockOnHide": true}') as Map<String, Object?>);

    expect(prefs.vaultSort, VaultSort.name);
    expect(prefs.lockOnHide, isTrue);
  });
}
