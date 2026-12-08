import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/vault/last_used.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock/vault/vault_controller.dart';

import '../../helpers/app_harness.dart';

Login _login(String id) => Login(id: id, name: id, password: 'p', addedAt: 0);

void main() {
  var now = DateTime.utc(2026, 12, 7, 12);

  /// The app with a vault of the logins [ids], whose last-used value is [stored] (as an older version wrote it) when given, open.
  Future<TestApp> open(WidgetTester tester, {List<String> ids = const ['l1'], Map<String, int>? stored}) async {
    now = DateTime.utc(2026, 12, 7, 12);
    final app = TestApp()..now = () => now;
    final session = await app.createVault('pw');
    await app.vaultStore.saveLogins([for (final id in ids) _login(id)], session);
    if (stored != null) app.store.setItem(app.vaults.vaultKey(keyLastUsed), jsonEncode(stored));
    await app.pump(tester);
    await app.unlock(tester, 'pw');
    await app.container.read(lastUsedProvider.notifier).ready;
    return app;
  }

  testWidgets('starts with no time', (tester) async {
    final app = await open(tester);

    expect(app.container.read(lastUsedProvider), isEmpty);
  });

  testWidgets('records when an item was used, sealed to the vault and on this phone only', (tester) async {
    final app = await open(tester, ids: ['login-one']);
    final notifier = app.container.read(lastUsedProvider.notifier);

    notifier.record('login-one');
    await notifier.idle;

    expect(app.container.read(lastUsedProvider), {'login-one': now.millisecondsSinceEpoch});
    final stored = app.store.getItem(app.vaults.vaultKey(keyLastUsed))!;
    expect(stored, isNot(contains('login-one')));
    // Sealed to the vault's key, not a plain value (the first vault's key is the base key itself)
    expect(jsonDecode(stored), containsPair('kemCT', isA<String>()));
  });

  testWidgets('writes an item again only after a little while, so two copies in a row write once', (tester) async {
    final app = await open(tester);
    final notifier = app.container.read(lastUsedProvider.notifier);
    notifier.record('l1');
    await notifier.idle;
    final first = now.millisecondsSinceEpoch;

    now = now.add(const Duration(seconds: 5));
    notifier.record('l1');
    await notifier.idle;
    expect(app.container.read(lastUsedProvider)['l1'], first);

    now = now.add(const Duration(minutes: 2));
    notifier.record('l1');
    await notifier.idle;
    expect(app.container.read(lastUsedProvider)['l1'], now.millisecondsSinceEpoch);
  });

  testWidgets('reads the times back when the vault is opened again', (tester) async {
    final app = await open(tester);
    final notifier = app.container.read(lastUsedProvider.notifier);
    notifier.record('l1');
    await notifier.idle;
    final at = now.millisecondsSinceEpoch;

    final again = await app.restart(tester);
    await again.unlock(tester, 'pw');
    await again.container.read(lastUsedProvider.notifier).ready;

    expect(again.container.read(lastUsedProvider), {'l1': at});
  });

  testWidgets('seals a plain value an older version wrote, and forgets the items the vault no longer holds', (tester) async {
    final app = await open(tester, stored: {'l1': 100, 'gone': 200});

    expect(app.container.read(lastUsedProvider), {'l1': 100});
    final stored = app.store.getItem(app.vaults.vaultKey(keyLastUsed))!;
    expect(stored, isNot(contains('"l1"')));
    expect(jsonDecode(stored), containsPair('kemCT', isA<String>()));
  });

  testWidgets('forgets the least recently used past the most it keeps', (tester) async {
    final ids = [for (var i = 0; i < lastUsedKept; i++) 'old$i', 'new'];
    final app = await open(tester, ids: ids, stored: {for (var i = 0; i < lastUsedKept; i++) 'old$i': i + 1});
    final notifier = app.container.read(lastUsedProvider.notifier);

    notifier.record('new');
    await notifier.idle;

    final times = app.container.read(lastUsedProvider);
    expect(times.length, lastUsedKept);
    expect(times.containsKey('new'), isTrue);
    expect(times.containsKey('old0'), isFalse, reason: 'the oldest went');
  });

  testWidgets('records nothing in a hidden vault, which leaves no trace on the phone', (tester) async {
    final app = await open(tester);
    app.vaults.setListed(app.container.read(vaultControllerProvider).vault.id, false);
    app.container.read(vaultControllerProvider.notifier).vaultChanged();
    final before = {for (final key in app.store.storedKeys()) key: app.store.getItem(key)};
    final notifier = app.container.read(lastUsedProvider.notifier);

    notifier.record('l1');
    await notifier.idle;

    expect(app.container.read(lastUsedProvider), isEmpty);
    expect({for (final key in app.store.storedKeys()) key: app.store.getItem(key)}, before);
  });

  testWidgets('clears every time', (tester) async {
    final app = await open(tester);
    final notifier = app.container.read(lastUsedProvider.notifier);
    notifier.record('l1');
    await notifier.idle;

    notifier.clear();
    await notifier.idle;

    expect(app.container.read(lastUsedProvider), isEmpty);
    expect(app.store.getItem(app.vaults.vaultKey(keyLastUsed)), isNull);
  });

  test('passes over a stored value it cannot read', () {
    expect(parseLastUsed(null), isEmpty);
    expect(parseLastUsed('not json'), isEmpty);
    expect(parseLastUsed('[1,2]'), isEmpty);
    expect(parseLastUsed('{"a": 5, "b": "x", "c": null}'), {'a': 5});
  });

  testWidgets('ignores an empty id', (tester) async {
    final app = await open(tester);
    final notifier = app.container.read(lastUsedProvider.notifier);

    notifier.record('');
    await notifier.idle;

    expect(app.container.read(lastUsedProvider), isEmpty);
  });
}
