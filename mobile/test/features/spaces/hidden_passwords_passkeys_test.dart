import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/spaces/hidden_passwords.dart';
import 'package:kemlock/features/spaces/space_types.dart';
import 'package:kemlock/features/sync/sync.dart';
import 'package:kemlock/features/sync/webdav.dart';
import 'package:kemlock/models/passkey.dart';

import 'chain_kit.dart';

// Who may sign in with a passkey of a space and who may be given its key (Klavidor-core's docs/space-passkeys.md), as
// `HiddenPasswords.canUsePasskey`, `canExportPasskeyKey` and `canEdit` answer for the open vault. They fail closed like `hides`.
void main() {
  final space = uuid(0x5a);
  final everyone = uuid(0xe0);
  final alice = Person(1);
  final bob = Person(2);

  Passkey passkey({String? spaceId, String id = 'p1'}) => Passkey(
    id: id,
    credentialId: 'AAECAwQFBgcICQoLDA0ODw',
    rpId: 'github.com',
    userHandle: 'dXNlcg',
    userName: 'octocat',
    privateKey: 'KEY',
    spaceId: spaceId,
    addedAt: 0,
  );

  HiddenPasswords heldWith(CollectionPermission permission, {Map<String, Object?> policies = const {}}) {
    final chain = ChainBuilder(space)
      ..create(alice, collection: everyone)
      ..invite(alice, bob, grants: {everyone: permission})
      ..confirm(alice, bob);
    if (policies.isNotEmpty) chain.policies(alice, policies);
    return const HiddenPasswords().remembering(space, SpaceHold(chain: chain.state, account: bob.id, collections: {'p1': everyone}));
  }

  Space webDav(String id) => Space(
    id: id,
    name: 'Family',
    target: const SyncTarget(
      dav: DavAccount(url: 'https://dav.example/', username: 'u', password: 'p'),
      file: 'f.json',
      key: 'k',
    ),
    joinedAt: 0,
  );

  test('the vault’s own passkeys are always usable, exportable and editable', () {
    for (final id in [null, '']) {
      expect(const HiddenPasswords().canUsePasskey(passkey(spaceId: id)), isTrue);
      expect(const HiddenPasswords().canExportPasskeyKey(passkey(spaceId: id)), isTrue);
      expect(const HiddenPasswords().canEdit(passkey(spaceId: id)), isTrue);
    }
  });

  test('a passkey of a space whose chain is not reported is offered to no one, and its key goes to no one', () {
    expect(const HiddenPasswords().canUsePasskey(passkey(spaceId: space)), isFalse);
    expect(const HiddenPasswords().canExportPasskeyKey(passkey(spaceId: space)), isFalse);
    expect(const HiddenPasswords().withSettings(const SyncSettings()).canUsePasskey(passkey(spaceId: space)), isFalse);
    expect(const HiddenPasswords().canEdit(passkey(spaceId: space)), isFalse);
  });

  test('a passkey of a WebDAV space, which has no roles and no policies, follows the settings', () {
    final hidden = const HiddenPasswords().withSettings(SyncSettings(spaces: [webDav('family')]));

    expect(hidden.canUsePasskey(passkey(spaceId: 'family')), isTrue);
    expect(hidden.canExportPasskeyKey(passkey(spaceId: 'family')), isTrue);
    expect(hidden.canUsePasskey(passkey(spaceId: space)), isFalse);
  });

  test('a read-only member signs in with a shared passkey and can neither change it nor lose it', () {
    final held = heldWith(CollectionPermission.view);
    final shared = passkey(spaceId: space);

    expect(held.canUsePasskey(shared), isTrue);
    expect(held.canEdit(shared), isFalse);
    expect(held.canExportPasskeyKey(shared), isTrue, reason: 'no grant hides passwords');
  });

  test('an editor changes it', () {
    expect(heldWith(CollectionPermission.edit).canEdit(passkey(spaceId: space)), isTrue);
  });

  test('a member whose passwords are hidden signs in and is never given the key', () {
    for (final permission in [CollectionPermission.viewHidePasswords, CollectionPermission.editHidePasswords]) {
      final held = heldWith(permission);
      final shared = passkey(spaceId: space);

      expect(held.canUsePasskey(shared), isTrue, reason: permission.name);
      expect(held.canExportPasskeyKey(shared), isFalse, reason: permission.name);
      expect(held.hides(shared), isTrue, reason: permission.name);
      expect(held.withoutHiddenKeys([shared, passkey(id: 'own')]).map((p) => p.id), ['own']);
    }
  });

  test('with the space’s noPasskeyUse policy on nobody signs in with its passkeys, and the key stays in', () {
    final held = heldWith(CollectionPermission.edit, policies: {'noPasskeyUse': true});
    final shared = passkey(spaceId: space);

    expect(held.canUsePasskey(shared), isFalse);
    expect(held.canExportPasskeyKey(shared), isFalse);
    expect(held.withoutHiddenKeys([shared]), isEmpty);
    // Its own are not affected
    expect(held.canUsePasskey(passkey()), isTrue);
  });

  test('a space that forbids export keeps the key in but still lets a member sign in', () {
    final held = heldWith(CollectionPermission.edit, policies: {'disableExport': true});
    final shared = passkey(spaceId: space);

    expect(held.canUsePasskey(shared), isTrue);
    expect(held.canExportPasskeyKey(shared), isFalse);
  });

  test('a member the chain gives no access to is offered nothing', () {
    final held = heldWith(CollectionPermission.view);
    final stranger = const HiddenPasswords().remembering(
      space,
      SpaceHold(chain: held.spaces[space]!.chain, account: uuid(0x99), collections: {'p1': everyone}),
    );

    expect(stranger.canUsePasskey(passkey(spaceId: space)), isFalse);
    expect(stranger.canExportPasskeyKey(passkey(spaceId: space)), isFalse);
  });
}
