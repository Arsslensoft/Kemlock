// The names of the server spaces and their collections as this phone last read them, so a shared space keeps its name while
// the server can't be asked: offline, right after unlock, or when a read is refused. Without them a person can't tell which
// space they are putting a password in.
//
// It is one sealed value of the vault, `backmycodes_space_names`, written through `VaultStore.saveEncryptedValue`: sealed to
// the vault's key pair, sealed again by a replacement of that pair (`sealedValueKeys` finds it by its shape) and deleted with
// the vault (`VaultRegistry.removeVaultData`). It is in no export, QR transfer, sync file or server item, and never logged.
// `SyncNotifier.keepSpaceNames` writes it, and `SyncSnapshot.spaceNames` holds it while the vault is open.

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';

import 'server_spaces_list.dart' show ServerSpaceEntry;
import 'space_overview.dart' show shortId;

/// The storage key of the names, under the vault's own suffix.
const keySpaceNames = 'backmycodes_space_names';

/// The names by the space's id on the server, and each space's collections' by their ids.
@immutable
class KeptSpaceNames {
  const KeptSpaceNames({this.spaces = const {}, this.collections = const {}});

  /// The stored form. Anything that isn't it reads as no names: they are only labels, and the next read brings them back.
  factory KeptSpaceNames.fromJson(Object? json) {
    if (json is! Map<String, Object?> || json['v'] != 1) return const KeptSpaceNames();
    Map<String, String> names(Object? held) => {
      if (held is Map<String, Object?>)
        for (final MapEntry(:key, :value) in held.entries)
          if (value is String) key: value,
    };
    return KeptSpaceNames(
      spaces: names(json['spaces']),
      collections: {
        if (json['collections'] case final Map<String, Object?> held)
          for (final MapEntry(:key, :value) in held.entries) key: names(value),
      },
    );
  }

  final Map<String, String> spaces;
  final Map<String, Map<String, String>> collections;

  Map<String, Object?> toJson() => {'v': 1, 'spaces': spaces, 'collections': collections};

  /// These names with those just read over them. [listed] is every space of a listing that went through: the names of any
  /// other go, as the account is no longer in it. A name that wasn't read now stays.
  KeptSpaceNames after({
    Set<String>? listed,
    Map<String, String> spaces = const {},
    Map<String, Map<String, String>> collections = const {},
  }) {
    bool stays(String space) => listed == null || listed.contains(space);
    return KeptSpaceNames(
      spaces: {
        for (final MapEntry(:key, :value) in {...this.spaces, ...spaces}.entries)
          if (stays(key)) key: value,
      },
      collections: {
        for (final space in {...this.collections.keys, ...collections.keys})
          if (stays(space))
            if ({...?this.collections[space], ...?collections[space]} case final names when names.isNotEmpty) space: names,
      },
    );
  }

  static const _equality = DeepCollectionEquality();

  @override
  bool operator ==(Object other) =>
      other is KeptSpaceNames && _equality.equals(spaces, other.spaces) && _equality.equals(collections, other.collections);

  @override
  int get hashCode => Object.hash(_equality.hash(spaces), _equality.hash(collections));
}

/// The names a listing could open, by id. One it couldn't is given as the start of its id (`KmServerSpaces.load`), which is
/// no name and must never replace one read before.
Map<String, String> openedNames(List<ServerSpaceEntry> entries) => {
  for (final entry in entries)
    if (entry.name != shortId(entry.id)) entry.id: entry.name,
};

/// [entries] with the name [kept] holds where the listing couldn't open one.
List<ServerSpaceEntry> withKeptNames(List<ServerSpaceEntry> entries, KeptSpaceNames kept) => [
  for (final entry in entries)
    if (entry.name == shortId(entry.id) && kept.spaces.containsKey(entry.id))
      (id: entry.id, name: kept.spaces[entry.id]!, status: entry.status, inviter: entry.inviter)
    else
      entry,
];
