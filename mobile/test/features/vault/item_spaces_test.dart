import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/crypto/keys/keys.dart' as crypto;
import 'package:kemlock/features/keys/key_bridge.dart';
import 'package:kemlock/features/sync/space_picker.dart';
import 'package:kemlock/features/sync/sync.dart';
import 'package:kemlock/features/sync/sync_store.dart';
import 'package:kemlock/features/sync/webdav.dart';
import 'package:kemlock/models/passkey.dart';
import 'package:kemlock/models/secure_note.dart';
import 'package:kemlock/models/vault_key.dart';
import 'package:material_ui/material_ui.dart';

import '../../flows/flow_kit.dart';
import '../../helpers/app_harness.dart';
import '../../helpers/test_app.dart';
import '../keys/keys_kit.dart' show keyFixture;
import '../sync/sync_screen_kit.dart' show FakeSyncNotifier, fakeSync;
import 'vault_kit.dart';

/// Sync with one shared space, "Family".
final _family = SyncSettings(
  spaces: [
    Space(
      id: 'fam',
      name: 'Family',
      target: SyncTarget(
        dav: const DavAccount(url: 'https://dav.example.com/files/me/Shared/', username: 'me', password: 'pw'),
        file: spaceFile('fam'),
        key: 'a2V5',
      ),
      joinedAt: 1,
    ),
  ],
);

final _picker = find.text(t('spaces.picker.label'));

void main() {
  Future<TestApp> open(WidgetTester tester) async {
    final app = await startApp(tester, TestApp(), overrides: [fakeSync(const SyncSnapshot())]);
    await createVault(tester);
    // After the unlock, which loads the vault's own settings
    (app.container.read(syncProvider.notifier) as FakeSyncNotifier).setSettings(_family);
    await tester.pumpAndSettle();
    return app;
  }

  /// Picks [name] in the space menu.
  Future<void> pick(WidgetTester tester, String name) async {
    await tester.ensureVisible(find.text(t('spaces.picker.mine')));
    await tapOn(tester, find.text(t('spaces.picker.mine')));
    await tapOn(tester, find.text(name).last);
  }

  testWidgets('a new note goes in the space picked for it', (tester) async {
    final app = await open(tester);
    await goTo(tester, app, '/vault/notes/new');
    await tester.enterText(field(t('notes.field.title')), 'Flat');

    await pick(tester, 'Family');
    await tapOn(tester, find.widgetWithText(FilledButton, t('notes.save')));

    expect(app.state.notes.single.spaceId, 'fam');
  });

  testWidgets('a note can be taken out of its space', (tester) async {
    final app = await open(tester);
    await app.controller.addNote(const SecureNote(id: 'shared', title: 'Shared', spaceId: 'fam', addedAt: 0));
    await tester.pump(const Duration(seconds: 10));

    await goTo(tester, app, '/vault/notes/shared');
    await tester.ensureVisible(find.text('Family'));
    await tapOn(tester, find.text('Family'));
    await tapOn(tester, find.text(t('spaces.picker.mine')).last);
    await tapOn(tester, find.widgetWithText(FilledButton, t('notes.save')));

    expect(app.state.notes.firstWhere((note) => note.id == 'shared').spaceId, isNull);
  });

  testWidgets('a key moves into a space, and its halves stay as they were', (tester) async {
    final app = await open(tester);
    final parsed = await tester.runAsync(() => crypto.readPrivateKey(keyFixture('openssh/ed25519').readAsBytesSync()));
    final key = vaultKeyOf(parsed!, id: 'k1', name: 'laptop', origin: KeyOrigin.imported);
    await app.controller.addKey(key);
    await tester.pump(const Duration(seconds: 10));
    await tapOn(tester, tab('nav.vault'));
    await showKinds(tester);
    await tapOn(tester, find.text('laptop'));

    await pick(tester, 'Family');
    await tester.ensureVisible(find.widgetWithText(FilledButton, t('passkeys.save')));
    await tapOn(tester, find.widgetWithText(FilledButton, t('passkeys.save')));

    final saved = app.state.keys.single;
    expect(saved.spaceId, 'fam');
    expect((saved.privateKey, saved.publicKey), (key.privateKey, key.publicKey));
  });

  const github = Passkey(
    id: 'p1',
    credentialId: 'AAECAwQFBgcICQoLDA0ODw',
    rpId: 'github.com',
    rpName: 'GitHub',
    userHandle: 'dXNlcg',
    userName: 'octocat@example.com',
    privateKey: 'AA==',
    addedAt: 0,
  );

  Future<TestApp> openPasskey(WidgetTester tester, Passkey passkey) async {
    final app = await open(tester);
    await app.controller.addPasskeys([passkey]);
    await tester.pump(const Duration(seconds: 10));
    await tapOn(tester, tab('nav.vault'));
    await showKinds(tester);
    await tapOn(tester, find.text('GitHub'));
    return app;
  }

  testWidgets('a passkey is offered the spaces to move into, and is not moved before the warning is answered', (tester) async {
    final app = await openPasskey(tester, github);

    expect(_picker, findsOneWidget);
    await pick(tester, 'Family');
    await tester.ensureVisible(find.widgetWithText(FilledButton, t('passkeys.save')));
    await tapOn(tester, find.widgetWithText(FilledButton, t('passkeys.save')));

    // The warning names the space and the site, and says that everyone who can see the passkey can sign in as the person
    expect(find.text(t('passkeys.share.title')), findsOneWidget);
    expect(find.textContaining('Everyone in Family who can see this item can sign in as you on github.com'), findsOneWidget);
    await tapOn(tester, find.text(t('export.cancel')));
    expect(app.state.passkeys.single.spaceId, isNull);

    await tapOn(tester, find.widgetWithText(FilledButton, t('passkeys.save')));
    await tapOn(tester, find.text(t('passkeys.share.confirm')));

    final saved = app.state.passkeys.single;
    expect(saved.spaceId, 'fam');
    expect((saved.privateKey, saved.credentialId, saved.userHandle), (github.privateKey, github.credentialId, github.userHandle));
  });

  testWidgets('a passkey of a space says who can use it, and can be taken back out without a warning', (tester) async {
    final app = await openPasskey(tester, github.inSpace('fam'));

    expect(find.byKey(const ValueKey('passkey-shared')), findsOneWidget);
    expect(find.byKey(const ValueKey('passkey-read-only')), findsNothing);
    // The Vault tab under the sheet has a chip for the space too, so the menu's own value is the one in the picker
    final space = find.descendant(of: find.byType(SpacePicker), matching: find.text('Family'));
    await tester.ensureVisible(space);
    await tapOn(tester, space);
    await tapOn(tester, find.text(t('spaces.picker.mine')).last);
    await tester.ensureVisible(find.widgetWithText(FilledButton, t('passkeys.save')));
    await tapOn(tester, find.widgetWithText(FilledButton, t('passkeys.save')));

    expect(find.text(t('passkeys.share.title')), findsNothing);
    expect(app.state.passkeys.single.spaceId, isNull);
  });
}
