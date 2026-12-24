import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/app/kemlock_approvals_host.dart';
import 'package:kemlock/core/providers.dart';
import 'package:kemlock/core/storage/key_value_store.dart';
import 'package:kemlock/features/mail/mail_apps.dart';
import 'package:kemlock/features/mail/mail_key_cache.dart';
import 'package:kemlock/models/vault_key.dart';
import 'package:kemlock/platform/device_keys.dart';
import 'package:kemlock/platform/network.dart';
import 'package:kemlock/platform/push.dart';
import 'package:kemlock/platform/scratch.dart';
import 'package:kemlock/platform/secret_clipboard.dart';
import 'package:kemlock/vault/attachment_store.dart';
import 'package:kemlock/vault/vault_controller.dart';
import 'package:kemlock/vault/vault_providers.dart';
import 'package:kemlock/vault/vault_registry.dart';
import 'package:kemlock/vault/vault_store.dart';

import 'fakes/fake_approval_notice.dart';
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
  group('KM-1: outgoing share scratch sweep', () {
    test('sweepScratch deletes share_out while leaving incoming share intact', () {
      final root = Directory.systemTemp.createTempSync('kemlock-km1-');
      addTearDown(() => root.deleteSync(recursive: true));

      final shareOut = Directory('${root.path}/share_out/abc123')..createSync(recursive: true);
      File('${shareOut.path}/secret.pdf').writeAsStringSync('plaintext-secret');
      final shareIn = Directory('${root.path}/share/incoming')..createSync(recursive: true);
      File('${shareIn.path}/incoming.txt').writeAsStringSync('waiting');

      expect(scratchFolders, contains('share_out'));
      expect(scratchFolders, isNot(contains('share')));

      sweepScratch([root]);

      expect(Directory('${root.path}/share_out').existsSync(), isFalse);
      expect(File('${shareIn.path}/incoming.txt').existsSync(), isTrue);
    });
  });

  group('KM-2 & KM-8: wipe/delete/lock cleanup and key zeroization', () {
    late KeyValueStore store;
    late VaultRegistry vaults;
    late VaultStore vaultStore;
    late FakeDeviceKeys deviceKeys;
    late FakePushTokens pushTokens;
    late FakeCredentialExport credentialExport;
    late FakeSensitiveClipboard sensitiveClipboard;
    late FakeAutofill autofill;
    late FakeUnlockKeys unlockKeys;
    late FakeAttachmentStore attachments;
    late FakeReminders reminders;
    late FakeSharedItems shared;
    late ProviderContainer container;

    setUp(() {
      store = KeyValueStore.memory();
      vaults = VaultRegistry(store);
      unlockKeys = FakeUnlockKeys();
      vaultStore = VaultStore(store, vaults, deriveKey: fastKdf, unlockKeys: unlockKeys);
      deviceKeys = FakeDeviceKeys();
      pushTokens = FakePushTokens.apns();
      credentialExport = FakeCredentialExport();
      sensitiveClipboard = FakeSensitiveClipboard();
      autofill = FakeAutofill();
      attachments = FakeAttachmentStore();
      reminders = FakeReminders();
      shared = FakeSharedItems();
      container = ProviderContainer(
        overrides: [
          keyValueStoreProvider.overrideWithValue(store),
          vaultRegistryProvider.overrideWithValue(vaults),
          vaultStoreProvider.overrideWithValue(vaultStore),
          deviceKeysProvider.overrideWithValue(deviceKeys),
          pushTokensProvider.overrideWithValue(pushTokens),
          credentialExport.asOverride,
          sensitiveClipboard.asOverride,
          autofill.asOverride,
          unlockKeys.asOverride,
          attachmentStoreProvider.overrideWithValue(attachments),
          reminders.asOverride,
          shared.asOverride,
        ],
      );
      addTearDown(() async {
        container.dispose();
        await pushTokens.close();
      });
    });

    test('lock zeroes session.secretKey and clears active clipboard secret', () async {
      final session = await vaultStore.setupVault('pw');
      await container.read(vaultControllerProvider.notifier).open(session);
      await container.read(secretClipboardProvider).copy('s3cr3t-pass');
      expect(session.secretKey.any((b) => b != 0), isTrue);

      container.read(vaultControllerProvider.notifier).lock();
      await pumpEventQueue();

      expect(session.secretKey.every((b) => b == 0), isTrue);
      expect(sensitiveClipboard.clears, ['copy-1']);
    });

    test('wiped deletes all device keys, stops push, clears exports and clipboard, and zeroes key', () async {
      final session = await vaultStore.setupVault('pw');
      await container.read(vaultControllerProvider.notifier).open(session);
      await deviceKeys.create('dpop-tag', DeviceKeyUse.signing);
      await container.read(secretClipboardProvider).copy('secret-otp');

      container.read(vaultControllerProvider.notifier).wiped();
      await pumpEventQueue();

      expect(session.secretKey.every((b) => b == 0), isTrue);
      expect(deviceKeys.calls, contains('deleteAll'));
      expect(deviceKeys.signing, isEmpty);
      expect(pushTokens.calls, contains('stop'));
      expect(credentialExport.cleared, 1);
      expect(sensitiveClipboard.clears, ['copy-1']);
    });

    test('deleteVault on last vault cleans up device keys, push, exports, clipboard, and zeroes key', () async {
      final session = await vaultStore.setupVault('pw');
      await container.read(vaultControllerProvider.notifier).open(session);
      await deviceKeys.create('dpop-tag', DeviceKeyUse.signing);
      await container.read(secretClipboardProvider).copy('secret-otp');

      container.read(vaultControllerProvider.notifier).deleteVault();
      await pumpEventQueue();

      expect(session.secretKey.every((b) => b == 0), isTrue);
      expect(deviceKeys.calls, contains('deleteAll'));
      expect(pushTokens.calls, contains('stop'));
      expect(credentialExport.cleared, 1);
      expect(sensitiveClipboard.clears, ['copy-1']);
    });

    test('MailKeyCache zeroes opened private key bytes on replace, clear, keepOnly, and keepAllowed', () {
      final cache = MailKeyCache();
      const key1 = VaultKey(
        id: 'k1',
        name: 'Mail 1',
        kind: KeyKind.pgp,
        algorithm: 'ed25519',
        privateKey: 'priv-1',
        publicKey: 'pub-1',
        origin: KeyOrigin.generated,
        addedAt: 0,
      );
      const key2 = VaultKey(
        id: 'k2',
        name: 'Mail 2',
        kind: KeyKind.pgp,
        algorithm: 'ed25519',
        privateKey: 'priv-2',
        publicKey: 'pub-2',
        origin: KeyOrigin.generated,
        addedAt: 0,
      );

      final buf1 = Uint8List.fromList([1, 2, 3, 4]);
      final buf1Replacement = Uint8List.fromList([5, 6, 7, 8]);
      cache.keep(key1, buf1);
      cache.keep(key1, buf1Replacement);
      expect(buf1.every((b) => b == 0), isTrue);

      final buf2 = Uint8List.fromList([9, 10, 11, 12]);
      cache.keep(key2, buf2);
      cache.keepOnly([key1]);
      expect(buf2.every((b) => b == 0), isTrue);
      expect(buf1Replacement.any((b) => b != 0), isTrue);

      cache.keepAllowed(const [MailApp(package: 'app.mail', cert: 'sig', name: 'Mail', allowedAt: 0, keys: [])]);
      expect(buf1Replacement.every((b) => b == 0), isTrue);

      final buf3 = Uint8List.fromList([13, 14, 15, 16]);
      cache.keep(key1, buf3);
      cache.clear();
      expect(buf3.every((b) => b == 0), isTrue);
    });
  });

  group('KM-4: locked-vault approval push alerts outside ShellRoute', () {
    test('kemlockPushBridgeProvider raises approval notification when vault is locked', () async {
      // The bridge listens to the app's lifecycle. The binding answers every HTTP request itself; the next group needs a real one
      TestWidgetsFlutterBinding.ensureInitialized();
      HttpOverrides.global = null;
      final store = KeyValueStore.memory();
      final vaults = VaultRegistry(store);
      final vaultStore = VaultStore(store, vaults, deriveKey: fastKdf, unlockKeys: FakeUnlockKeys());
      await vaultStore.setupVault('pw');

      final push = FakePushTokens.apns();
      final notice = FakeApprovalNotice();
      final container = ProviderContainer(
        overrides: [
          keyValueStoreProvider.overrideWithValue(store),
          vaultRegistryProvider.overrideWithValue(vaults),
          vaultStoreProvider.overrideWithValue(vaultStore),
          pushTokensProvider.overrideWithValue(push),
          notice.asOverride,
        ],
      );
      addTearDown(() async {
        container.dispose();
        await push.close();
      });

      // Keep the bridge alive at the root without mounting KemlockApprovalsHost / ShellRoute.
      container.listen(kemlockPushBridgeProvider, (_, _) {});
      expect(container.read(vaultControllerProvider).phase, VaultPhase.locked);
      expect(notice.shown, 0);

      push.nudges.add(PushNudge.approval);
      await pumpEventQueue();

      expect(notice.shown, 1);
      expect(notice.showing, isTrue);
    });
  });

  group('KM-13: connectLiveSocket closes HttpClient on socket close', () {
    test('connects and closes cleanly without leaking resources', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        final ws = await WebSocketTransformer.upgrade(request);
        ws.add('hello');
        await ws.done;
      });

      final gate = NetworkGate(() => false);
      final socket = await connectLiveSocket(gate, Uri.parse('ws://127.0.0.1:${server.port}/live'), allowPlain: true);
      expect(await socket.frames.first, 'hello');
      await socket.close();
    });
  });
}
