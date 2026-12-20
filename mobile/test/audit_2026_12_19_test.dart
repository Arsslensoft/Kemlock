import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/core/providers.dart';
import 'package:kemlock/core/storage/key_value_store.dart';
import 'package:kemlock/features/settings/auto_lock.dart';
import 'package:kemlock/platform/device_keys.dart';
import 'package:kemlock/platform/push.dart';
import 'package:kemlock/platform/secret_clipboard.dart';
import 'package:kemlock/vault/attachment_store.dart';
import 'package:kemlock/vault/vault_controller.dart';
import 'package:kemlock/vault/vault_providers.dart';
import 'package:kemlock/vault/vault_registry.dart';
import 'package:kemlock/vault/vault_store.dart';

import 'fakes/fake_attachments.dart';
import 'fakes/fake_autofill.dart';
import 'fakes/fake_clipboard.dart';
import 'fakes/fake_credential_exchange.dart';
import 'fakes/fake_device_keys.dart';
import 'fakes/fake_push_tokens.dart';
import 'fakes/fake_reminders.dart';
import 'fakes/fake_shared_items.dart';
import 'fakes/fake_unlock_keys.dart';
import 'vault/fast_kdf.dart';

void main() {
  group('APP-3: the clipboard survives the lock that hiding the app causes', () {
    late FakeSensitiveClipboard sensitiveClipboard;
    late FakePushTokens pushTokens;
    late VaultStore vaultStore;
    late ProviderContainer container;

    setUp(() {
      final store = KeyValueStore.memory();
      final vaults = VaultRegistry(store);
      final unlockKeys = FakeUnlockKeys();
      vaultStore = VaultStore(store, vaults, deriveKey: fastKdf, unlockKeys: unlockKeys);
      sensitiveClipboard = FakeSensitiveClipboard();
      pushTokens = FakePushTokens.apns();
      container = ProviderContainer(
        overrides: [
          keyValueStoreProvider.overrideWithValue(store),
          vaultRegistryProvider.overrideWithValue(vaults),
          vaultStoreProvider.overrideWithValue(vaultStore),
          deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
          pushTokensProvider.overrideWithValue(pushTokens),
          FakeCredentialExport().asOverride,
          sensitiveClipboard.asOverride,
          FakeAutofill().asOverride,
          unlockKeys.asOverride,
          attachmentStoreProvider.overrideWithValue(FakeAttachmentStore()),
          FakeReminders().asOverride,
          FakeSharedItems().asOverride,
        ],
      );
      addTearDown(() async {
        container.dispose();
        await pushTokens.close();
      });
    });

    test('lock when hidden leaves the copy for the person to paste', () async {
      final session = await vaultStore.setupVault('pw');
      final vault = container.read(vaultControllerProvider.notifier);
      await vault.open(session);
      await container.read(secretClipboardProvider).copy('s3cr3t-pass');

      final autoLock = AutoLock(holds: AutoLockHolds(), lock: vault.lock, lockWhenHidden: vault.lockAutomatically)
        ..update(active: true, minutes: 5, lockOnHide: true);
      addTearDown(autoLock.dispose);
      autoLock.lifecycleChanged(AppLifecycleState.hidden);
      await pumpEventQueue();

      expect(container.read(vaultControllerProvider).isUnlocked, isFalse);
      expect(session.secretKey.every((b) => b == 0), isTrue);
      expect(sensitiveClipboard.clears, isEmpty);
    });

    test('the idle lock of an app on screen clears the copy', () async {
      final session = await vaultStore.setupVault('pw');
      final vault = container.read(vaultControllerProvider.notifier);
      await vault.open(session);
      await container.read(secretClipboardProvider).copy('s3cr3t-pass');

      var time = DateTime(2026, 12, 19, 9);
      final autoLock = AutoLock(holds: AutoLockHolds(), lock: vault.lock, lockWhenHidden: vault.lockAutomatically, now: () => time)
        ..update(active: true, minutes: 1, lockOnHide: true);
      addTearDown(autoLock.dispose);
      time = time.add(const Duration(minutes: 2));
      autoLock.lifecycleChanged(AppLifecycleState.resumed);
      await pumpEventQueue();

      expect(container.read(vaultControllerProvider).isUnlocked, isFalse);
      expect(sensitiveClipboard.clears, ['copy-1']);
    });

    test('a manual lock clears the copy', () async {
      final session = await vaultStore.setupVault('pw');
      final vault = container.read(vaultControllerProvider.notifier);
      await vault.open(session);
      await container.read(secretClipboardProvider).copy('s3cr3t-pass');

      vault.lock();
      await pumpEventQueue();

      expect(sensitiveClipboard.clears, ['copy-1']);
    });
  });
}
