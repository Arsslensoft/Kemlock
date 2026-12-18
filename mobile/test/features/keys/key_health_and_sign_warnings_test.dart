import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/crypto/keys/keys.dart' as crypto;
import 'package:kemlock/crypto/keys/pkcs8.dart';
import 'package:kemlock/crypto/keys/sshsig.dart';
import 'package:kemlock/features/keys/key_bridge.dart';
import 'package:kemlock/features/keys/key_health.dart';
import 'package:kemlock/features/keys/key_sheet.dart';
import 'package:kemlock/features/keys/sign_sheet.dart';
import 'package:kemlock/features/vault/vault_items.dart';
import 'package:kemlock/models/vault_key.dart';
import 'package:kemlock/platform/files.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/test_app.dart';
import '../pgp/pgp_kit.dart';
import 'keys_kit.dart';
import 'ssh_kit.dart';

void main() {
  group('KeyHealthRow and KeyHealthSheet', () {
    testWidgets('hides when all keys are post-quantum, and groups weak vs non-PQ keys when present', (tester) async {
      final app = SshApp(tester);
      final pqPgp = await tester.runAsync(
        () => crypto.makeKey(
          const crypto.PgpKeyRequest(name: 'Ada', email: 'ada@example.org', type: crypto.PgpKeyType.pqCat5, expiresInYears: 1),
        ),
      );
      await app.startWith([vaultKeyOf(pqPgp!, id: 'k-pq', name: 'Ada PQ', origin: KeyOrigin.generated)]);
      await app.choose<VaultFilter>('vault.filter.keys');
      expect(find.byKey(const ValueKey('key-health')), findsNothing);

      final weakParsed = await tester.runAsync(() => crypto.readPrivateKey(keyFixture('openssl/rsa2048.pkcs8.pem').readAsBytesSync()));
      final edSsh = await sshFixtureKey('ed25519', title: 'Laptop Ed25519');
      await app.app.controller.addKey(vaultKeyOf(weakParsed!, id: 'k-weak', name: 'Legacy RSA 2048', origin: KeyOrigin.imported));
      await app.app.controller.addKey(edSsh);
      await tester.pump(const Duration(seconds: 10));
      await app.settle();

      expect(find.byKey(const ValueKey('key-health')), findsOneWidget);
      expect(find.text('1 weak · 1 not post-quantum'), findsOneWidget);

      await app.tap(find.byKey(const ValueKey('key-health')));
      expect(find.byType(KeyHealthSheet), findsOneWidget);
      expect(find.byKey(const ValueKey('key-health:weak:k-weak')), findsOneWidget);
      expect(find.byKey(const ValueKey('key-health:not-pq:ssh-ed25519')), findsOneWidget);

      await app.tap(find.byKey(const ValueKey('key-health:weak:k-weak')));
      expect(find.byType(KeySheet), findsOneWidget);
    });
  });

  group('SSH SignSheet and VerifySheet warnings', () {
    testWidgets('warns on classical SSH signing/verifying, and shows no warning for hybrid PQ SSH', (tester) async {
      final ssh = SshApp(tester);
      final pqParsed = await tester.runAsync(
        () => crypto.makeKey(const crypto.NewKeyRequest(crypto.KeyKind.ssh, crypto.GeneratedAlgorithm.mldsa44Ed25519)),
      );
      final pqKey = vaultKeyOf(pqParsed!, id: 'ssh-pq', name: 'PQ Laptop', origin: KeyOrigin.generated);
      final edKey = await sshFixtureKey('ed25519', title: 'Old Laptop');
      await ssh.startWith([pqKey, edKey]);

      await ssh.openSign('Old Laptop');
      expect(find.byKey(const ValueKey('crypto-warning-line-notPostQuantum')), findsOneWidget);
      Navigator.of(tester.element(find.byType(SignSheet))).pop();
      await ssh.settle();
      Navigator.of(tester.element(find.byType(KeySheet))).pop();
      await ssh.settle();

      await ssh.openSign('PQ Laptop');
      expect(find.byKey(const ValueKey('crypto-warning-line-notPostQuantum')), findsNothing);
      Navigator.of(tester.element(find.byType(SignSheet))).pop();
      await ssh.settle();
      Navigator.of(tester.element(find.byType(KeySheet))).pop();
      await ssh.settle();

      final msg = Uint8List.fromList(utf8.encode('hello'));
      final pqSig = await tester.runAsync(() async => sshsigSign(await readPkcs8(pqParsed.private), 'file', msg));
      final edSig = sshsigFile('ed25519-file-hello.txt.sig').readAsStringSync();

      await ssh.openVerify();
      await tester.enterText(find.widgetWithText(TextField, t('keys.verify.signature')), edSig);
      ssh.files.nextPick = PickedFile(name: 'hello.txt', bytes: msg);
      await ssh.tap(find.byKey(const ValueKey('verify-file')));
      await ssh.tap(find.byKey(const ValueKey('verify-submit')));
      expect(find.byKey(const ValueKey('crypto-warning-line-notPostQuantum')), findsOneWidget);

      await tester.enterText(find.widgetWithText(TextField, t('keys.verify.signature')), pqSig!);
      await ssh.tap(find.byKey(const ValueKey('verify-submit')));
      expect(find.byKey(const ValueKey('crypto-warning-line-notPostQuantum')), findsNothing);
    });
  });

  group('PGP SignSheet and VerifySheet warnings', () {
    testWidgets('warns on classical PGP signing and verification, and stays silent for pqCat5', (tester) async {
      final pgpApp = PgpApp(tester);
      await pgpApp.start(keys: ['ed']);
      await pgpApp.open('sign');
      expect(find.byKey(const ValueKey('crypto-warning-line-notPostQuantum')), findsOneWidget);
      await pgpApp.closeSheet();

      await pgpApp.open('verify');
      await pgpApp.enter(t('pgp.verify.field'), fixtureText('pgp/gnupg/clearsigned.asc'));
      await pgpApp.tap(find.widgetWithText(FilledButton, t('pgp.verify.button')));
      expect(find.byKey(const ValueKey('pgp-sig-warning-notPostQuantum')), findsOneWidget);
    });
  });
}
