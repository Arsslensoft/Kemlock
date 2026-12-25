import 'dart:async';

// An item of a space this account may only view offers nothing that would change it: the vault would refuse, and its sheet says
// why. The same while the space hasn't said yet what the account may do.
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/accounts/account_sheet.dart';
import 'package:kemlock/features/cards/card_sheet.dart';
import 'package:kemlock/features/identities/identity_sheet.dart';
import 'package:kemlock/features/logins/login_sheet.dart';
import 'package:kemlock/features/spaces/hidden_passwords.dart';
import 'package:kemlock/features/spaces/space_types.dart';
import 'package:kemlock/features/sync/sync_store.dart';
import 'package:kemlock/models/identity.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock/models/otp_account.dart';
import 'package:kemlock/models/payment_card.dart';
import 'package:kemlock/models/secure_note.dart';
import 'package:kemlock/vault/vault_controller.dart';
import 'package:material_ui/material_ui.dart';

import '../../flows/flow_kit.dart';
import '../../helpers/app_harness.dart';
import '../../helpers/test_app.dart';
import '../backup/backup_test_kit.dart' show realDirectory;
import 'chain_kit.dart';

void main() {
  final space = uuid(0x5a);
  final everyone = uuid(0xe0);
  final alice = Person(1);
  final bob = Person(2);

  /// What a run of the space reports for Bob, who holds [permission] on everything in it.
  SpaceHold holdFor(CollectionPermission permission) {
    final chain = ChainBuilder(space)
      ..create(alice, collection: everyone)
      ..invite(alice, bob, grants: {everyone: permission});
    return SpaceHold(
      chain: chain.state,
      account: bob.id,
      collections: {
        for (final id in ['c1', 'i1', 'l1', 'n1', 'a1']) id: everyone,
      },
    );
  }

  Future<TestApp> open(WidgetTester tester) async {
    final app = await startApp(tester, TestApp());
    await createVault(tester);
    final vault = app.container.read(vaultControllerProvider.notifier);
    await vault.addCard(PaymentCard(id: 'c1', name: 'Shared Visa', spaceId: space, addedAt: 0));
    await vault.addIdentity(Identity(id: 'i1', name: 'Shared me', spaceId: space, addedAt: 0));
    await vault.addLogin(Login(id: 'l1', name: 'Shared login', password: 'kT9#vq2L', spaceId: space, addedAt: 0));
    await vault.addNote(SecureNote(id: 'n1', title: 'Shared note', spaceId: space, addedAt: 0));
    await vault.addAccount(OtpAccount(id: 'a1', issuer: 'Larkspur', label: 'ada', secret: 'JBSWY3DPEHPK3PXP', spaceId: space, addedAt: 0));
    // The toasts of what was just added would sit over what comes next
    await tester.pump(const Duration(seconds: 10));
    return app;
  }

  void report(TestApp app, CollectionPermission permission) =>
      app.container.read(hiddenPasswordsProvider.notifier).remember(space, holdFor(permission));

  final notice = find.byKey(const ValueKey('space-read-only'));

  /// Opens the sheet [show] gives, and expects [actions] only once the space says the account may edit: not before it says
  /// anything, and not while it says view.
  Future<void> expectGated(WidgetTester tester, TestApp app, void Function(BuildContext context) show, List<String> actions) async {
    show(tester.element(find.byType(Scaffold).first));
    await tester.pumpAndSettle();

    for (final permission in [null, CollectionPermission.view, CollectionPermission.edit]) {
      if (permission != null) {
        report(app, permission);
        await tester.pumpAndSettle();
      }
      final may = permission == CollectionPermission.edit;
      expect(notice, may ? findsNothing : findsOneWidget, reason: '$permission');
      for (final action in actions) {
        expect(find.text(t(action)), may ? findsOneWidget : findsNothing, reason: '$action, $permission');
      }
    }
  }

  testWidgets('a card', (tester) async {
    final app = await open(tester);
    final card = app.state.cards.single;
    await expectGated(tester, app, (context) => showCardSheet(context, card), ['cards.edit', 'cards.delete']);
  });

  testWidgets('an identity', (tester) async {
    final app = await open(tester);
    final identity = app.state.identities.single;
    await expectGated(tester, app, (context) => showIdentitySheet(context, identity), ['identities.edit', 'identities.delete']);
  });

  testWidgets('a login', (tester) async {
    final app = await open(tester);
    final login = app.state.logins.single;
    // The last says to give it a website, which only someone who may edit it can
    await expectGated(tester, app, (context) => showLoginSheet(context, login), [
      'logins.edit',
      'logins.delete',
      'logins.linkCode',
      'logins.autofill.none',
    ]);
  });

  testWidgets('a login with no code offers to add one only where the space takes the link', (tester) async {
    final app = await startApp(tester, TestApp(), overrides: [realDirectory]);
    await createVault(tester);
    final login = Login(id: 'l1', name: 'GitHub', password: 'kT9#vq2L', websites: const ['github.com'], spaceId: space, addedAt: 0);
    await app.container.read(vaultControllerProvider.notifier).addLogin(login);
    await tester.pump(const Duration(seconds: 10));

    await expectGated(tester, app, (context) => showLoginSheet(context, app.state.logins.single), ['health.login.addCode']);
  });

  testWidgets('a login with nothing to say of a second step has no heading for it', (tester) async {
    final app = await open(tester);
    unawaited(showLoginSheet(tester.element(find.byType(Scaffold).first), app.state.logins.single));
    await tester.pumpAndSettle();
    final heading = find.text(t('logins.twoStep').toUpperCase());
    expect(heading, findsNothing, reason: 'the space says nothing yet, so it can only be viewed');
    report(app, CollectionPermission.edit);
    await tester.pumpAndSettle();
    expect(heading, findsOneWidget);
  });

  testWidgets('a code', (tester) async {
    final app = await open(tester);
    final account = app.state.accounts.single;
    await expectGated(
      tester,
      app,
      (context) => showAccountSheet(context, account: account, onDelete: (_) {}, onUpdate: (_, {collection, from}) {}),
      ['accountSheet.edit', 'accountSheet.pin', 'accountCard.tooltip.remove', 'accountWebsites.add'],
    );
  });

  testWidgets('a card of a space that is gone says so, and can be taken home', (tester) async {
    final app = await open(tester);
    // The server listed the account's spaces, and this one is not among them
    await app.container.read(syncProvider.notifier).keepListedSpaces(const [], app.state.session!);
    unawaited(showCardSheet(tester.element(find.byType(Scaffold).first), app.state.cards.single));
    await tester.pumpAndSettle();

    expect(notice, findsNothing);
    expect(find.text(t('cards.edit')), findsOneWidget);
    final old = app.state.cards.single.id;
    await tapOn(tester, find.byKey(const ValueKey('space-gone-home')));

    expect(app.state.cards.single.spaceId, isNull);
    expect(app.state.cards.single.id, old, reason: 'its item id is made for each owner');
    expect(find.byKey(const ValueKey('space-gone')), findsNothing);
    expect(find.text(t('cards.edit')), findsOneWidget, reason: 'the sheet shows the item, now the person’s own');
  });

  testWidgets('a code taken home while its form is open is not saved back into the gone space', (tester) async {
    final app = await open(tester);
    await app.container.read(syncProvider.notifier).keepListedSpaces(const [], app.state.session!);
    final vault = app.container.read(vaultControllerProvider.notifier);
    unawaited(
      showAccountSheet(
        tester.element(find.byType(Scaffold).first),
        account: app.state.accounts.single,
        onDelete: (_) {},
        onUpdate: (changed, {collection, from}) => unawaited(vault.updateAccount(changed, collection: collection, from: from)),
      ),
    );
    await tester.pumpAndSettle();
    await tapOn(tester, find.text(t('accountSheet.edit')));
    await tester.enterText(find.widgetWithText(TextField, t('addAccount.field.label')), 'grace');

    await tapOn(tester, find.byKey(const ValueKey('space-gone-home')));
    await tapOn(tester, find.text(t('accountSheet.save')));

    expect(app.state.accounts.single.spaceId, isNull);
    expect(app.state.accounts.single.label, 'grace');
  });

  testWidgets('a sheet stays on an item that is given a new id', (tester) async {
    final app = await open(tester);
    final vault = app.container.read(vaultControllerProvider.notifier);
    final id = uuid(0xc2);
    await vault.addCard(PaymentCard(id: id, name: 'Own Visa', addedAt: 0));
    await tester.pump(const Duration(seconds: 10));
    unawaited(showCardSheet(tester.element(find.byType(Scaffold).first), app.state.cards.firstWhere((card) => card.id == id)));
    await tester.pumpAndSettle();

    expect(await vault.giveNewIds([id]), isTrue);
    await tester.pumpAndSettle();

    expect(app.state.cards.map((card) => card.id), isNot(contains(id)));
    expect(find.text(t('cards.edit')), findsOneWidget);
  });

  testWidgets('a note, which also can’t be typed in', (tester) async {
    final app = await open(tester);
    await goTo(tester, app, '/vault/notes/n1');
    bool typable() => tester.widgetList<EditableText>(find.byType(EditableText)).any((input) => !input.readOnly);

    expect(notice, findsOneWidget);
    expect(typable(), isFalse);
    expect(find.text(t('notes.save')), findsNothing);
    expect(find.text(t('notes.delete')), findsNothing);
    expect(find.text(t('notes.attach')), findsNothing);

    report(app, CollectionPermission.edit);
    await tester.pumpAndSettle();

    expect(notice, findsNothing);
    expect(typable(), isTrue);
    expect(find.text(t('notes.save')), findsOneWidget);
    expect(find.text(t('notes.delete')), findsOneWidget);
  });
}
