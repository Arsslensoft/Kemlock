import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/core/providers.dart';
import 'package:kemlock/core/storage/key_value_store.dart';
import 'package:kemlock/i18n/messages.dart';
import 'package:kemlock/models/generated_password.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock/vault/biometrics.dart';
import 'package:kemlock/vault/vault_controller.dart';
import 'package:kemlock/vault/vault_providers.dart';
import 'package:kemlock/vault/vault_registry.dart';
import 'package:kemlock/vault/vault_store.dart';

import '../fakes/fake_unlock_keys.dart';
import 'fast_kdf.dart';

class _NoBiometrics implements Biometrics {
  @override
  Future<bool> isAvailable() async => false;

  @override
  Future<bool> authenticate(String reason) async => false;
}

void main() {
  late MessageCatalog catalog;
  late KeyValueStore store;
  late VaultStore vaultStore;
  late ProviderContainer container;
  var now = DateTime.utc(2026, 12, 7, 12);

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    catalog = await MessageCatalog.load();
  });

  setUp(() {
    store = KeyValueStore.memory();
    final vaults = VaultRegistry(store);
    vaultStore = VaultStore(store, vaults, deriveKey: fastKdf);
    now = DateTime.utc(2026, 12, 7, 12);
    container = ProviderContainer(
      overrides: [
        keyValueStoreProvider.overrideWithValue(store),
        messageCatalogProvider.overrideWithValue(catalog),
        vaultRegistryProvider.overrideWithValue(vaults),
        vaultStoreProvider.overrideWithValue(vaultStore),
        biometricsProvider.overrideWithValue(_NoBiometrics()),
        FakeUnlockKeys(available: false).asOverride,
        clockProvider.overrideWithValue(() => now),
      ],
    );
    addTearDown(container.dispose);
  });

  VaultController controller() => container.read(vaultControllerProvider.notifier);
  VaultState state() => container.read(vaultControllerProvider);

  Future<VaultSession> openNew() async {
    final session = await vaultStore.setupVault('pw');
    await controller().open(session);
    return session;
  }

  group('the generator history of the app\'s own generator', () {
    test('keeps a password made here, encrypted, with no site and never synced', () async {
      final session = await openNew();

      expect(await controller().recordGenerated('Xk9-made-here'), isTrue);

      expect(state().generated, [GeneratedPassword(password: 'Xk9-made-here', at: now.millisecondsSinceEpoch)]);
      expect(state().revision, 0, reason: 'never synced, so no sync is due');
      expect(store.getItem('backmycodes_generated_data'), isNot(contains('Xk9-made-here')));
      expect(await vaultStore.loadGenerated(session), state().generated);
    });

    test('keeps a password once, however often it is copied or used', () async {
      await openNew();

      await controller().recordGenerated('same-one');
      now = now.add(const Duration(minutes: 5));
      await controller().recordGenerated('same-one');

      expect(state().generated, hasLength(1));
      expect(state().generated.single.at, DateTime.utc(2026, 12, 7, 12).millisecondsSinceEpoch);
    });

    test('does not keep a password a saved login holds', () async {
      await openNew();
      await controller().addLogin(const Login(id: 'l1', name: 'Mail', password: 'held-pass', addedAt: 0));

      await controller().recordGenerated('held-pass');

      expect(state().generated, isEmpty);
    });

    test('does not keep a password a saved login holds, whichever way it is remembered, but keeps a username like it', () async {
      await openNew();
      await controller().addLogin(const Login(id: 'l1', name: 'Mail', password: 'held-pass', addedAt: 0));

      await controller().rememberGenerated(GeneratedPassword(password: 'held-pass', at: now.millisecondsSinceEpoch));
      expect(state().generated, isEmpty);

      final username = GeneratedPassword(password: 'held-pass', at: now.millisecondsSinceEpoch, kind: GeneratedKind.username);
      await controller().rememberGenerated(username);
      expect(state().generated.single.isUsername, isTrue);
    });

    test('keeps the newest ${VaultController.generatedKept} and drops the oldest', () async {
      await openNew();

      for (var i = 0; i < VaultController.generatedKept + 3; i++) {
        await controller().recordGenerated('password-$i');
      }

      expect(state().generated, hasLength(VaultController.generatedKept));
      expect(state().generated.first.password, 'password-3');
      expect(state().generated.last.password, 'password-${VaultController.generatedKept + 2}');
    });

    test('is gone after 30 days, as the vault opens', () async {
      final session = await openNew();
      await controller().recordGenerated('old-one');
      controller().lock();
      now = now.add(const Duration(days: generatedPasswordDays + 1));

      await controller().open(await vaultStore.unlockVault('pw'));

      expect(state().generated, isEmpty);
      expect(await vaultStore.loadGenerated(session), isEmpty);
    });

    test('is emptied by clearing the history, and stays empty at the next opening', () async {
      await openNew();
      await controller().recordGenerated('one');
      await controller().recordGenerated('two');

      expect(await controller().clearGenerated(), isTrue);

      expect(state().generated, isEmpty);
      controller().lock();
      await controller().open(await vaultStore.unlockVault('pw'));
      expect(state().generated, isEmpty);
    });

    test('records nothing while the vault is locked', () async {
      expect(await controller().recordGenerated('nowhere'), isFalse);
      expect(await controller().clearGenerated(), isFalse);
    });
  });
}
