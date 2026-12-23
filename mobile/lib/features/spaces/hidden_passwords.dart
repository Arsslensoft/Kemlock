// Hidden passwords of a server space (docs/plans/add-server-spaces.md, task 5.5; the space chain section of
// docs/crypto.md, "Grants"). A grant of "view, passwords hidden" or "edit, passwords hidden" hides the password of the
// space's logins in that collection from the member: the login sheet shows no password, no Show and no Copy for it.
// AutoFill still fills it, because it reads the login itself and never the sheet. The member holds the collection's key
// all the same, so this guards against shoulder-surfing and careless copying, not against the member (the words
// `space.collection.hidden` the grants section shows).
//
// What decides is the verified chain, never the server's list: the account's access to the login's collection is
// `SpaceState.accessOf`, where grants combine so that passwords stay hidden only when every grant hides them. The
// collection of an entry is the scope state's (`space_scope.dart`). The run of a space reports both through
// [HiddenPasswordsNotifier.report] each time it verifies the chain (`KmSpaceSync.onChain`), so a grant that changed
// follows the next read; the sync run adds the collection of each entry.
//
// It fails closed. The reports live in memory and start empty, and the list of the account's server spaces is only known
// after a network call (the settings hold the WebDAV spaces and the Kemlock account, not the server's spaces). So a login
// with a `spaceId` counts as hidden until its space has reported its chain, unless the vault's settings are loaded and
// list that id as a WebDAV space that has not moved, which has no grants and never hides; a moved space keeps its WebDAV id and
// reports under its UUID, so its logins stay hidden until its chain says otherwise. Between unlock and a space's first sync, or with no
// network at all, no password of a space is shown, copied, exported or sent. Only a reported chain whose grant for this
// account doesn't hide passwords releases a login. A login with no `spaceId` is the vault's own and is never hidden.
//
// An entry whose collection isn't known is hidden unless some collection the account has access to lets it read
// passwords, so a gap in the scope state never shows what a grant hides.
//
// Writing fails closed the same way, with one way out: once the server has listed the account's spaces, an item of a space
// that is neither listed nor on record in the vault is the person's own to change, delete and take home (`spaceGone`).

library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/login.dart';
import '../../models/passkey.dart';
import '../../models/vault_entry.dart';
import '../sync/sync.dart' show SyncSettings;
import '../sync/sync_store.dart' show syncProvider;
import 'space_bridge.dart' show plainWebDavSpaceIds;
import 'space_passkey_access.dart';
import 'space_scope.dart' show serverSpaceUuidOrNull;
import 'space_state.dart';

/// A space and collection picked for what is being put there, with the items the space had when it was picked.
typedef SpacePlace = ({String space, String collection, Set<String> before});

/// What one server space tells about passwords: its verified chain, the account whose app this is, and the collection
/// of each entry by the entry's own id.
class SpaceHold {
  const SpaceHold({required this.chain, required this.account, this.collections = const {}});

  final SpaceState chain;
  final String account;
  final Map<String, String> collections;
}

/// Which logins hide their password, from the spaces the app holds a verified chain of.
class HiddenPasswords {
  const HiddenPasswords([this.spaces = const {}, this.webDavSpaces, this.listedSpaces, this.recordedSpaces, this.picked]);

  /// The collection the person picked for what they are putting in a space, until it is there (`pickedCollectionProvider`).
  final SpacePlace? picked;

  bool _isPicked(VaultEntry<Object?> entry) {
    final picked = this.picked;
    return picked != null && entry.spaceId == picked.space && !picked.before.contains(entry.id);
  }

  /// The collection of [entry] in [hold]: the one a run found it in, else the one picked for it as it is put there.
  String? _collectionOf(SpaceHold hold, VaultEntry<Object?> entry) {
    final known = hold.collections[entry.id];
    final picked = this.picked;
    if (known != null || picked == null || entry.spaceId != picked.space || picked.before.contains(entry.id)) return known;
    return picked.collection;
  }

  /// By the id the logins of the space carry as their `spaceId`.
  final Map<String, SpaceHold> spaces;

  /// The ids of the WebDAV spaces in the vault's sync settings that are still WebDAV spaces (`plainWebDavSpaceIds`: one that moved
  /// is a server space's), which have no grants, or null while the settings aren't loaded (locked, loading). A `spaceId` that is
  /// neither one of these nor a space that reported its chain is a server space whose chain isn't known yet, and its logins
  /// stay hidden.
  final Set<String>? webDavSpaces;

  /// The server spaces the account was in when the server last listed them, as kept with the sync settings, or null while none
  /// has been read.
  final Set<String>? listedSpaces;

  /// The ids of every space the vault's sync settings keep a record of, moved ones included, or null while they aren't loaded.
  final Set<String>? recordedSpaces;

  /// Whether the space [space] is known to be gone: the account's spaces have been listed at least once, this one is neither
  /// among them nor on record in the vault, and no chain of it was verified since. Nothing of it can be synced any more, so
  /// what is left on this phone is the person's own again rather than stuck for good.
  bool spaceGone(String? space) {
    final listed = listedSpaces;
    final recorded = recordedSpaces;
    if (space == null || space.isEmpty || listed == null || recorded == null) {
      return false;
    }
    if ((spaces[space] ?? _heldUnderUuid(space)) != null) {
      return false;
    }
    // A moved WebDAV space keeps its WebDAV id on the phone, and the server knows it by the UUID that id gives
    final uuid = serverSpaceUuidOrNull(space);
    if (listed.contains(space) || (uuid != null && listed.contains(uuid))) {
      return false;
    }
    return !recorded.any((id) => id == space || serverSpaceUuidOrNull(id) == space);
  }

  /// Whether the secrets of [entry] are hidden from this account: the password of a login, and the hidden custom fields of any
  /// item, which a grant of "passwords hidden" covers as it does a password. An entry of a space with no reported chain is hidden
  /// unless the space is a known WebDAV space, and so is one whose chain gives this account no access at all.
  bool hides(VaultEntry<Object?> entry) {
    final space = entry.spaceId;
    if (space == null || space.isEmpty) {
      return false;
    }
    // A moved WebDAV space keeps its WebDAV id on the phone, and its chain reports under the UUID the server knows it by
    final hold = spaces[space] ?? _heldUnderUuid(space);
    if (hold == null) {
      return !(webDavSpaces?.contains(space) ?? false);
    }
    final collection = _collectionOf(hold, entry);
    if (collection != null) {
      final access = hold.chain.accessOf(hold.account, collection);
      return access == null || access.hidePasswords;
    }
    final mine = hold.chain.collectionsOf(hold.account);
    if (mine.isEmpty) {
      return true;
    }
    return mine.every((id) => hold.chain.accessOf(hold.account, id)?.hidePasswords ?? true);
  }

  /// Whether this account may change [entry]: an entry of the vault's own always, one of a WebDAV space that has not moved (it
  /// has no roles), and one of a server space only when the verified chain gives the account edit access to its collection.
  /// It fails closed like [hides]: a space whose chain isn't reported yet is not one the account may write, unless the space
  /// is known to be gone ([spaceGone]).
  bool canEdit(VaultEntry<Object?> entry) {
    final space = entry.spaceId;
    if (space == null || space.isEmpty) {
      return true;
    }
    final hold = spaces[space] ?? _heldUnderUuid(space);
    if (hold == null) {
      // Picked from the chain stored on the phone, before a run reported it
      return (webDavSpaces?.contains(space) ?? false) || spaceGone(space) || _isPicked(entry);
    }
    final collection = _collectionOf(hold, entry);
    if (collection != null) {
      return hold.chain.accessOf(hold.account, collection)?.edit ?? false;
    }
    final mine = hold.chain.collectionsOf(hold.account);
    return mine.isNotEmpty && mine.every((id) => hold.chain.accessOf(hold.account, id)?.edit ?? false);
  }

  /// Whether the verified chain of [space] gives this account no collection to write in, so that a new item put there would
  /// stay on this phone alone. False while no chain of it is reported.
  bool writesNothingIn(String? space) {
    if (space == null || space.isEmpty) {
      return false;
    }
    final hold = spaces[space] ?? _heldUnderUuid(space);
    return hold != null && !hold.chain.collectionsOf(hold.account).any((id) => hold.chain.accessOf(hold.account, id)?.edit ?? false);
  }

  /// Whether a change to [entry] would stay on this phone alone, so it is refused: its space doesn't let this account write it,
  /// or hasn't said yet. It fails closed: an entry of a space is refused while the sync settings aren't read.
  bool refusesWrite(VaultEntry<Object?> entry) => !canEdit(entry);

  /// Whether this account may sign in with [passkey], which a passkey provider asks before it offers it (`docs/space-passkeys.md` of
  /// Kemlock-core): the vault's own always, and one of a WebDAV space that has not moved (it has no roles and no policies). One of a
  /// server space only when its verified chain lets this account use it: a confirmed member with access to its collection, read-only
  /// and hidden-password members included, while the space's `noPasskeyUse` policy is off. It fails closed like [hides]: a space
  /// whose chain isn't reported yet offers nothing.
  bool canUsePasskey(Passkey passkey) {
    final space = passkey.spaceId;
    if (space == null || space.isEmpty) {
      return true;
    }
    final hold = spaces[space] ?? _heldUnderUuid(space);
    if (hold == null) {
      return webDavSpaces?.contains(space) ?? false;
    }
    return mayUseSpacePasskey(hold.chain, hold.account, hold.collections[passkey.id]);
  }

  /// Whether this account may be given the private key of [passkey] (an export, a copy to the vault): the vault's own always, a
  /// WebDAV space's that has not moved, and a server space's only when its chain lets this account use it, no grant hides passwords
  /// from them and the space allows exports (`mayExportSpacePasskeyKey`). It fails closed like [hides].
  bool canExportPasskeyKey(Passkey passkey) {
    final space = passkey.spaceId;
    if (space == null || space.isEmpty) {
      return true;
    }
    final hold = spaces[space] ?? _heldUnderUuid(space);
    if (hold == null) {
      return webDavSpaces?.contains(space) ?? false;
    }
    return mayExportSpacePasskeyKey(hold.chain, hold.account, hold.collections[passkey.id]);
  }

  /// [passkeys] less the ones whose private key this account may not be given ([canExportPasskeyKey]): what must never carry a key
  /// out of the app.
  List<Passkey> withoutHiddenKeys(List<Passkey> passkeys) => [
    for (final passkey in passkeys)
      if (canExportPasskeyKey(passkey)) passkey,
  ];

  /// The report of the server space that [space], a WebDAV space's id, has become when it moved: its chain is reported under
  /// the space's UUID. Null for an id that has no UUID.
  SpaceHold? _heldUnderUuid(String space) {
    final uuid = serverSpaceUuidOrNull(space);
    return uuid == null ? null : spaces[uuid];
  }

  /// [logins] less the ones whose password is hidden from this account, for what must never carry a hidden password out
  /// (an export).
  List<Login> withoutHidden(List<Login> logins) => [
    for (final login in logins)
      if (!hides(login)) login,
  ];

  /// The ids of the logins among [logins] whose password is hidden from this account.
  Set<String> hiddenIds(Iterable<Login> logins) => {
    for (final login in logins)
      if (hides(login)) login.id,
  };

  HiddenPasswords remembering(String space, SpaceHold hold) =>
      HiddenPasswords({...spaces, space: hold}, webDavSpaces, listedSpaces, recordedSpaces, picked);

  HiddenPasswords forgetting(String space) =>
      HiddenPasswords({...spaces}..remove(space), webDavSpaces, listedSpaces, recordedSpaces, picked);

  HiddenPasswords picking(SpacePlace? place) => HiddenPasswords(spaces, webDavSpaces, listedSpaces, recordedSpaces, place);

  /// These reports with the WebDAV spaces [settings] lists, or with none known while they aren't loaded.
  HiddenPasswords withSettings(SyncSettings? settings) => HiddenPasswords(
    spaces,
    settings == null ? null : plainWebDavSpaceIds(settings.spaces),
    listedSpaces,
    settings == null ? null : {for (final space in settings.spaces) space.id},
    picked,
  );

  /// These reports with [listed] as the spaces the server last listed the account in.
  HiddenPasswords withListed(Set<String>? listed) => HiddenPasswords(spaces, webDavSpaces, listed, recordedSpaces, picked);
}

/// Keeps what the account's server spaces say about passwords, for the login sheet.
class HiddenPasswordsNotifier extends Notifier<HiddenPasswords> {
  @override
  HiddenPasswords build() {
    // The WebDAV spaces follow the settings, which are there right after unlock, before any network
    ref.listen(syncProvider.select((sync) => sync.settings), (_, settings) => state = state.withSettings(settings));
    ref.listen(syncProvider.select((sync) => sync.listedSpaces), (previous, listed) {
      var next = state.withListed(listed);
      // Listed before and not now: what its chain said of this account is not what holds any more
      if (listed != null) {
        for (final space in previous?.difference(listed) ?? const <String>{}) {
          next = next.forgetting(space);
        }
      }
      state = next;
    });
    final sync = ref.read(syncProvider);
    return const HiddenPasswords().withSettings(sync.settings).withListed(sync.listedSpaces);
  }

  /// The collection picked for what is being put in a space, or none.
  void pick(SpacePlace? place) => state = state.picking(place);

  /// Records the collections of items just put in [space], until a run reports them.
  void place(String space, Map<String, String> ids) {
    final hold = state.spaces[space];
    if (hold == null) return;
    remember(space, SpaceHold(chain: hold.chain, account: hold.account, collections: {...hold.collections, ...ids}));
  }

  /// Says of each new id in [renamed] the collection known of its old one, until a run reports it.
  void follow(Map<String, String> renamed) {
    for (final MapEntry(key: space, value: hold) in state.spaces.entries.toList()) {
      final ids = <String, String>{
        for (final MapEntry(key: old, value: next) in renamed.entries)
          if (hold.collections[old] case final collection?) next: collection,
      };
      if (ids.isNotEmpty) place(space, ids);
    }
  }

  /// Takes what a run of [space] found: its verified chain and the collection of each entry.
  void remember(String space, SpaceHold hold) => state = state.remembering(space, hold);

  /// Takes the chain a run of [space] verified, for [account]. [collections] is the collection of each entry when the
  /// run knows them (a sync run); a read of the chain alone (the Spaces sheet) passes none and keeps the ones known, so
  /// a changed grant is followed at once while the items stay mapped.
  void report(String space, String account, SpaceState chain, {Map<String, String>? collections}) {
    final known = state.spaces[space]?.collections ?? const <String, String>{};
    state = state.remembering(space, SpaceHold(chain: chain, account: account, collections: collections ?? known));
  }

  /// Drops a space the account left.
  void forget(String space) => state = state.forgetting(space);
}

/// The server spaces' hidden passwords. Until a run of a space reports its chain, its logins are hidden (see the top of
/// this file).
final hiddenPasswordsProvider = NotifierProvider<HiddenPasswordsNotifier, HiddenPasswords>(HiddenPasswordsNotifier.new);

/// Whether the secrets of [entry] (its password, its hidden custom fields) are hidden from this account, for a sheet to watch:
/// false for an item being added, which no space holds yet.
bool hidesSecretsOf(WidgetRef ref, VaultEntry<Object?>? entry) =>
    entry != null && ref.watch(hiddenPasswordsProvider.select((spaces) => spaces.hides(entry)));

/// Whether the vault would refuse a change to [entry] ([HiddenPasswords.refusesWrite]), for a sheet to watch: it offers none then.
bool refusesWriteOf(WidgetRef ref, VaultEntry<Object?>? entry) =>
    entry != null && ref.watch(hiddenPasswordsProvider.select((spaces) => spaces.refusesWrite(entry)));
