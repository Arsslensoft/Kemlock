import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/core/providers.dart';
import 'package:kemlock/core/storage/key_value_store.dart';
import 'package:kemlock/features/vault/last_used.dart';
import 'package:kemlock/vault/vault_providers.dart';

void main() {
  late KeyValueStore store;
  late ProviderContainer container;
  var now = DateTime.utc(2026, 12, 7, 12);

  setUp(() {
    store = KeyValueStore.memory();
    now = DateTime.utc(2026, 12, 7, 12);
    container = ProviderContainer(overrides: [keyValueStoreProvider.overrideWithValue(store), clockProvider.overrideWithValue(() => now)]);
    addTearDown(container.dispose);
  });

  LastUsedNotifier notifier() => container.read(lastUsedProvider.notifier);
  Map<String, int> times() => container.read(lastUsedProvider);

  test('starts with no time', () {
    expect(times(), isEmpty);
  });

  test('records when an item was used, on this phone only', () {
    notifier().record('l1');

    expect(times(), {'l1': now.millisecondsSinceEpoch});
    expect(jsonDecode(store.getItem(keyLastUsed)!), {'l1': now.millisecondsSinceEpoch});
  });

  test('writes an item again only after a little while, so two copies in a row write once', () {
    notifier().record('l1');
    final first = now.millisecondsSinceEpoch;
    now = now.add(const Duration(seconds: 5));
    notifier().record('l1');
    expect(times()['l1'], first);

    now = now.add(const Duration(minutes: 2));
    notifier().record('l1');
    expect(times()['l1'], now.millisecondsSinceEpoch);
  });

  test('keeps each vault its own', () {
    final vaults = container.read(vaultRegistryProvider);
    notifier().record('l1');
    expect(store.getItem(vaults.vaultKey(keyLastUsed)), isNotNull);
    expect(store.getItem('$keyLastUsed::other'), isNull);
  });

  test('forgets the least recently used past the most it keeps', () {
    store.setItem(keyLastUsed, jsonEncode({for (var i = 0; i < lastUsedKept; i++) 'old$i': i + 1}));
    container.invalidate(lastUsedProvider);

    notifier().record('new');

    expect(times().length, lastUsedKept);
    expect(times().containsKey('new'), isTrue);
    expect(times().containsKey('old0'), isFalse, reason: 'the oldest went');
  });

  test('clears every time', () {
    notifier().record('l1');

    notifier().clear();

    expect(times(), isEmpty);
    expect(store.getItem(keyLastUsed), isNull);
  });

  test('passes over a stored value it cannot read', () {
    expect(parseLastUsed(null), isEmpty);
    expect(parseLastUsed('not json'), isEmpty);
    expect(parseLastUsed('[1,2]'), isEmpty);
    expect(parseLastUsed('{"a": 5, "b": "x", "c": null}'), {'a': 5});
  });

  test('ignores an empty id', () {
    notifier().record('');

    expect(times(), isEmpty);
  });
}
