import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/passkeys/passkey_sheet.dart';
import 'package:kemlock/features/spaces/hidden_passwords.dart';
import 'package:kemlock/features/spaces/space_policies_provider.dart';
import 'package:kemlock/features/spaces/space_types.dart';
import 'package:kemlock/features/sync/space_picker.dart';
import 'package:kemlock/features/sync/sync.dart';
import 'package:kemlock/features/sync/sync_store.dart';
import 'package:kemlock/features/sync/webdav.dart';
import 'package:kemlock/models/passkey.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/test_app.dart';
import '../export/transfer_harness.dart';
import '../spaces/chain_kit.dart';
import '../sync/sync_screen_kit.dart';

// Moving a passkey between the vault and the spaces (Klavidor-core's docs/space-passkeys.md): a key this member may not be given can't
// leave its space, and a space that closed its passkeys to sign-in takes none.
class _Vault extends RecordingVault {
  _Vault({super.passkeys});

  final List<Passkey> updated = [];

  @override
  Future<bool> updatePasskey(Passkey passkey, {Passkey? from, Passkey? opened, CollectionPick? collection}) async {
    updated.add(passkey);
    return true;
  }
}

Passkey _passkey({String? spaceId}) => Passkey(
  id: 'p1',
  credentialId: 'AAECAwQFBgcICQoLDA0ODw',
  rpId: 'github.com',
  userHandle: 'dXNlcg',
  userName: 'octocat',
  privateKey: 'KEY',
  spaceId: spaceId,
  addedAt: 0,
);

final _family = Space(
  id: 'fam',
  name: 'Family',
  target: const SyncTarget(
    dav: DavAccount(url: 'https://dav.example/', username: 'u', password: 'p'),
    file: 'f.json',
    key: 'k',
  ),
  joinedAt: 0,
);

void main() {
  final space = uuid(0x5a);
  final everyone = uuid(0xe0);
  final alice = Person(1);
  final bob = Person(2);

  ChainBuilder shared(CollectionPermission permission) => ChainBuilder(space)
    ..create(alice, collection: everyone)
    ..invite(alice, bob, grants: {everyone: permission})
    ..confirm(alice, bob);

  testWidgets('a passkey whose key a grant hides from the member has no space to move to, and says why', (tester) async {
    final vault = _Vault(passkeys: [_passkey(spaceId: space)]);
    final container = await openSheet(
      tester,
      (context) => showPasskeySheet(context, _passkey(spaceId: space)),
      vault: vault,
      overrides: [
        fakeSync(SyncSnapshot(settings: SyncSettings(spaces: [_family]))),
      ],
    );
    container
        .read(hiddenPasswordsProvider.notifier)
        .report(space, bob.id, shared(CollectionPermission.editHidePasswords).state, collections: {'p1': everyone});
    await tester.pumpAndSettle();

    expect(find.byType(SpacePicker), findsNothing);
    expect(find.byKey(const ValueKey('passkey-key-kept')), findsOneWidget);
  });

  testWidgets('a member who may be given the key can move the passkey', (tester) async {
    final vault = _Vault(passkeys: [_passkey(spaceId: space)]);
    final container = await openSheet(
      tester,
      (context) => showPasskeySheet(context, _passkey(spaceId: space)),
      vault: vault,
      overrides: [
        fakeSync(SyncSnapshot(settings: SyncSettings(spaces: [_family]))),
      ],
    );
    container
        .read(hiddenPasswordsProvider.notifier)
        .report(space, bob.id, shared(CollectionPermission.edit).state, collections: {'p1': everyone});
    await tester.pumpAndSettle();

    expect(find.byType(SpacePicker), findsOneWidget);
    expect(find.byKey(const ValueKey('passkey-key-kept')), findsNothing);
  });

  Future<_Vault> moveIntoFamily(WidgetTester tester, {required bool closed}) async {
    final vault = _Vault(passkeys: [_passkey()]);
    final container = await openSheet(
      tester,
      (context) => showPasskeySheet(context, _passkey()),
      vault: vault,
      overrides: [
        fakeSync(SyncSnapshot(settings: SyncSettings(spaces: [_family]))),
      ],
    );
    final chain = ChainBuilder(space)..create(alice, collection: everyone);
    if (closed) chain.policies(alice, {'noPasskeyUse': true});
    container.read(spacePoliciesProvider.notifier).report('fam', alice.id, chain.state);
    await tester.pumpAndSettle();

    await tapOn(tester, find.byType(DropdownButtonFormField<String>));
    await tapOn(tester, find.text('Family').last);
    await tapOn(tester, find.widgetWithText(FilledButton, t('passkeys.save')));
    return vault;
  }

  testWidgets('a space that closed its passkeys takes none: nothing is saved and the sheet says so', (tester) async {
    final vault = await moveIntoFamily(tester, closed: true);

    expect(vault.updated, isEmpty);
    expect(find.byKey(const ValueKey('passkey-move-error')), findsOneWidget);
    expect(find.text(t('passkeys.move.closed', {'space': 'Family'})), findsOneWidget);
    expect(find.text(t('passkeys.share.title')), findsNothing);
  });

  testWidgets('a space that allows passkeys is asked about first, as before', (tester) async {
    final vault = await moveIntoFamily(tester, closed: false);

    expect(find.text(t('passkeys.share.title')), findsOneWidget);
    expect(vault.updated, isEmpty);
    expect(find.byKey(const ValueKey('passkey-move-error')), findsNothing);
  });
}
