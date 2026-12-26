import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/crypto/keys/keys.dart' as crypto;
import 'package:kemlock/features/keys/generate_key_sheet.dart';
import 'package:kemlock/models/vault_key.dart';
import 'package:kemlock/ui/ui.dart';
import 'package:kemlock/vault/vault_controller.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/test_app.dart';
import 'keys_kit.dart';

void main() {
  testWidgets('makes a hybrid post-quantum ML-DSA-44 + Ed25519 SSH key by default, with an ssh-mldsa44-ed25519 line', (tester) async {
    final keys = KeysApp(tester);
    await keys.start();
    await keys.openAdd('vault.add.generateKey');

    expect(find.text(t('keys.generate.default', {'name': 'ML-DSA-44 + Ed25519'})), findsOneWidget);
    expect(find.byKey(const ValueKey('key-crypto-warning-notPostQuantum')), findsNothing);
    await tester.enterText(find.widgetWithText(TextField, t('keys.generate.name')), 'laptop');
    await keys.tap(find.text(t('keys.generate.button')));
    expect(find.text(t('keys.generate.working')), findsOneWidget);
    final generation = keys.generations.single;
    expect((generation.request as crypto.NewKeyRequest).algorithm, crypto.GeneratedAlgorithm.mldsa44Ed25519);
    await tester.runAsync(generation.finish);
    await keys.settle();

    final key = keys.keys.single;
    expect(
      (key.name, key.kind, key.algorithm, key.origin),
      ('laptop', KeyKind.ssh, crypto.GeneratedAlgorithm.mldsa44Ed25519.id, KeyOrigin.generated),
    );
    await keys.tap(find.text('laptop'));
    expect(find.textContaining(RegExp(r'^ssh-mldsa44-ed25519 \S+ laptop$')), findsOneWidget);
  });

  testWidgets('warns when a classical non-post-quantum SSH algorithm is chosen', (tester) async {
    final keys = KeysApp(tester);
    await keys.start();
    await keys.openAdd('vault.add.generateKey');

    await keys.tap(find.text(t('keys.generate.default', {'name': 'ML-DSA-44 + Ed25519'})));
    await keys.tap(find.text('Ed25519').last);
    expect(find.byKey(const ValueKey('key-crypto-warning-notPostQuantum')), findsOneWidget);
    expect(find.text(t('keys.warning.notPostQuantum', {'detail': 'Ed25519'})), findsOneWidget);
  });

  testWidgets('a PGP key needs a name and an email, and says which is missing', (tester) async {
    final keys = KeysApp(tester);
    await keys.start();
    await keys.openAdd('vault.add.generateKey');

    await keys.tap(find.text(t('keys.generate.kind.pgp')));
    await tester.enterText(find.widgetWithText(TextField, t('keys.generate.pgp.name')), 'Ada Lovelace');
    await keys.tap(find.text(t('keys.generate.button')));

    expect(find.text(t('keys.generate.pgp.emailMissing')), findsOneWidget);
    expect(find.text(t('keys.generate.pgp.nameMissing')), findsNothing);
    expect(keys.generations, isEmpty);

    await tester.enterText(find.widgetWithText(TextField, t('keys.generate.pgp.email')), 'ada@example.org');
    await keys.tap(find.text(t('keys.generate.button')));
    final request = keys.generations.single.request as crypto.PgpKeyRequest;
    // The strongest Category 5 post-quantum key, chosen first
    expect((request.name, request.email, request.type), ('Ada Lovelace', 'ada@example.org', crypto.PgpKeyType.pqCat5));
  });

  testWidgets('a key ready while the discard question is open closes both, so it is not made twice', (tester) async {
    final keys = KeysApp(tester);
    await keys.start();
    await keys.openAdd('vault.add.generateKey');
    await tester.enterText(find.widgetWithText(TextField, t('keys.generate.name')), 'laptop');
    await keys.tap(find.text(t('keys.generate.button')));
    // Back, while the key is made
    await tester.binding.handlePopRoute();
    await keys.settle();
    expect(find.text(t('app.unsaved.title')), findsOneWidget);

    await tester.runAsync(keys.generations.single.finish);
    await keys.settle();

    expect(keys.keys, hasLength(1));
    expect(find.text(t('app.unsaved.title')), findsNothing);
    expect(find.byType(GenerateKeySheet), findsNothing);
  });

  testWidgets('a cancelled generation adds nothing', (tester) async {
    final keys = KeysApp(tester);
    await keys.start();
    await keys.openAdd('vault.add.generateKey');
    await tester.enterText(find.widgetWithText(TextField, t('keys.generate.name')), 'big');

    await keys.tap(find.text(t('keys.generate.button')));
    await keys.tap(find.text(t('keys.generate.cancel')));
    await tester.runAsync(keys.generations.single.finish);
    await keys.settle();

    expect(keys.generations.single.cancelled, isTrue);
    expect(keys.keys, isEmpty);
    // The sheet is ready to go again
    expect(find.text(t('keys.generate.button')), findsOneWidget);
  });

  testWidgets('a vault that locks while a key is made gets nothing of it', (tester) async {
    final keys = KeysApp(tester);
    await keys.start();
    await keys.openAdd('vault.add.generateKey');
    await tester.enterText(find.widgetWithText(TextField, t('keys.generate.name')), 'late');
    await keys.tap(find.text(t('keys.generate.button')));

    keys.app.container.read(vaultControllerProvider.notifier).lock();
    await tester.pump();
    await tester.runAsync(keys.generations.single.finish);
    await keys.settle();

    expect(keys.generations.single.cancelled, isTrue);
    expect(keys.app.container.read(vaultControllerProvider).keys, isEmpty);
    expect(keys.app.store.getItem('backmycodes_key_data'), isNull);
  });

  testWidgets('offers each kind its algorithms, default first', (tester) async {
    final keys = KeysApp(tester);
    await keys.start();
    await keys.openAdd('vault.add.generateKey');

    await keys.tap(find.text(t('keys.generate.kind.exchange')));
    expect(find.text(t('keys.generate.default', {'name': 'ML-KEM-1024'})), findsOneWidget);
    await keys.tap(find.text(t('keys.generate.default', {'name': 'ML-KEM-1024'})));
    expect(find.text('ML-KEM-768'), findsWidgets);
    expect(find.text('X25519'), findsWidgets);
  });

  // openspec: add-post-quantum-pgp, task 6.5
  testWidgets('the sheet keeps drawing frames while a long generation runs elsewhere', (tester) async {
    final keys = KeysApp(tester);
    await keys.start();
    await keys.openAdd('vault.add.generateKey');
    await tester.enterText(find.widgetWithText(TextField, t('keys.generate.name')), 'slow');
    await keys.tap(find.text(t('keys.generate.button')));
    // The fake generation stays unfinished, as a long one would
    // Each frame asked for is drawn: nothing holds the UI isolate
    var frames = 0;
    for (var i = 0; i < 60; i++) {
      tester.binding.scheduleFrameCallback((_) => frames++);
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(frames, greaterThanOrEqualTo(60));
    expect(find.text(t('keys.generate.working')), findsOneWidget);
    await keys.tap(find.text(t('keys.generate.cancel')));
    await tester.runAsync(keys.generations.single.finish);
    await keys.settle();
    expect(keys.keys, isEmpty);
  });

  // openspec: add-post-quantum-pgp, task 7.2
  group('the PGP key types', () {
    Future<KeysApp> openPgp(WidgetTester tester) async {
      final keys = KeysApp(tester);
      await keys.start();
      await keys.openAdd('vault.add.generateKey');
      await keys.tap(find.text(t('keys.generate.kind.pgp')));
      return keys;
    }

    Future<crypto.PgpKeyRequest> generate(KeysApp keys) async {
      await keys.tester.enterText(find.widgetWithText(TextField, t('keys.generate.pgp.name')), 'Ada Lovelace');
      await keys.tester.enterText(find.widgetWithText(TextField, t('keys.generate.pgp.email')), 'ada@example.org');
      await keys.tap(find.text(t('keys.generate.button')));
      return keys.generations.single.request as crypto.PgpKeyRequest;
    }

    testWidgets('five cards in order, each with its caption, the Category 5 PQ one chosen and recommended', (tester) async {
      await openPgp(tester);
      final cards = tester.widgetList<OptionCard>(find.byType(OptionCard)).toList();
      expect(
        [for (final card in cards) card.title],
        [
          t('keys.generate.pgp.pqCat5'),
          t('keys.generate.pgp.pqStandard'),
          t('keys.generate.pgp.pqGnupg'),
          t('keys.generate.pgp.ed25519'),
          t('keys.generate.pgp.rsa4096'),
        ],
      );
      expect(
        [for (final card in cards) card.caption],
        [
          t('keys.generate.pgp.pqCat5.caption'),
          t('keys.generate.pgp.pqStandard.caption'),
          t('keys.generate.pgp.pqGnupg.caption'),
          t('keys.generate.pgp.ed25519.caption'),
          t('keys.generate.pgp.rsa4096.caption'),
        ],
      );
      expect([for (final card in cards) card.selected], [true, false, false, false, false]);
      expect([for (final card in cards) card.tag], [t('keys.generate.pgp.recommended'), null, null, null, null]);
      expect(t('keys.generate.pgp.pqCat5.caption'), contains('ML-KEM-1024'));
      expect(t('keys.generate.pgp.pqStandard.caption'), contains('Sequoia and Proton, not by GnuPG'));
      expect(t('keys.generate.pgp.pqGnupg.caption'), contains('signatures stay Ed25519'));
      expect(t('keys.generate.pgp.ed25519.caption'), contains('Not quantum-safe'));
    });

    testWidgets('the request carries the chosen type and expiry', (tester) async {
      final keys = await openPgp(tester);
      await keys.tap(find.text(t('keys.generate.pgp.pqGnupg')));
      expect(tester.widget<OptionCard>(find.byKey(const ValueKey('pgp-type-pqGnupg'))).selected, isTrue);
      await keys.tap(find.byKey(const ValueKey('pgp-expiry')));
      await keys.tap(find.text(t('keys.generate.expires.in5')).last);
      expect(
        find.descendant(of: find.byKey(const ValueKey('pgp-expiry')), matching: find.text(t('keys.generate.expires.in5'))),
        findsOneWidget,
      );
      final request = await generate(keys);
      expect((request.type, request.expiresInYears), (crypto.PgpKeyType.pqGnupg, 5));
    });

    testWidgets('Ed25519 with "Never" makes the request it made before', (tester) async {
      final keys = await openPgp(tester);
      await keys.tap(find.text(t('keys.generate.pgp.ed25519')));
      await keys.tap(find.byKey(const ValueKey('pgp-expiry')));
      await keys.tap(find.text(t('keys.generate.expires.never')).last);
      final request = await generate(keys);
      expect(
        (request.name, request.email, request.type, request.expiresInYears),
        ('Ada Lovelace', 'ada@example.org', crypto.PgpKeyType.ed25519, null),
      );
    });

    // Task 9.4: key editing can push the date back, so design decision 11's two years
    testWidgets('the expiry is two years unless changed, and nothing says it cannot be moved later', (tester) async {
      final keys = await openPgp(tester);
      expect(
        find.descendant(of: find.byKey(const ValueKey('pgp-expiry')), matching: find.text(t('keys.generate.expires.in2'))),
        findsOneWidget,
      );
      expect(find.textContaining('cannot move this date'), findsNothing);
      expect((await generate(keys)).expiresInYears, 2);
    });

    testWidgets('a post-quantum key: the working row and Cancel, and a vault that locks adds nothing', (tester) async {
      final keys = await openPgp(tester);
      await generate(keys);
      expect(find.text(t('keys.generate.working')), findsOneWidget);
      expect(find.text(t('keys.generate.cancel')), findsOneWidget);
      // The cards cannot be changed meanwhile
      expect(tester.widget<OptionCard>(find.byKey(const ValueKey('pgp-type-ed25519'))).onTap, isNull);
      keys.app.container.read(vaultControllerProvider.notifier).lock();
      await tester.pump();
      await tester.runAsync(keys.generations.single.finish);
      await keys.settle();
      expect(keys.generations.single.cancelled, isTrue);
      expect(keys.app.container.read(vaultControllerProvider).keys, isEmpty);
    });

    testWidgets('a post-quantum key is made', (tester) async {
      final keys = await openPgp(tester);
      await generate(keys);
      await tester.runAsync(keys.generations.single.finish);
      await keys.settle();
      expect(keys.keys.single.kind, KeyKind.pgp);
    });
  });
}
