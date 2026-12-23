// What the Trash page lists. Core's `TrashLists.entries` has eight kinds; lists of backup codes and contacts are in the Trash too,
// since a merge of duplicates moves its copies there, so the page lists them beside the others.
import 'package:kemlock_core/models/trash.dart';
import 'package:kemlock_core/vault/trash.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/vault_entry.dart';
import '../../vault/vault_controller.dart';

/// The icon of each kind of item core lists in the Trash.
IconData _iconOf(TrashKind kind) => switch (kind) {
  TrashKind.login => Icons.password_rounded,
  TrashKind.card => Icons.credit_card_rounded,
  TrashKind.identity => Icons.badge_outlined,
  TrashKind.key => Icons.key_rounded,
  TrashKind.note => Icons.sticky_note_2_outlined,
  TrashKind.file => Icons.insert_drive_file_outlined,
  TrashKind.passkey => Icons.fingerprint_rounded,
  TrashKind.code => Icons.timer_outlined,
};

/// One item in the Trash, as the page lists it.
class TrashItem {
  const TrashItem({required this.entry, required this.name, required this.trashedAt, required this.kindId, required this.icon});

  /// The item itself.
  final VaultEntry<Object?> entry;

  /// What the item is called in the list.
  final String name;

  /// Epoch ms the item was moved to the Trash.
  final int trashedAt;

  /// The id of the words naming its kind.
  final String kindId;
  final IconData icon;

  String get id => entry.id;

  /// Epoch ms the item is deleted for good.
  int get purgeAt => trashedAt + trashRetentionMs;

  /// Whole days left before the item is deleted for good, [now] being epoch ms, as core's `TrashEntry.daysLeft` counts them.
  int daysLeft(int now) => ((purgeAt - now) / Duration.millisecondsPerDay).ceil().clamp(0, trashDays);
}

/// Every item of [state] in the Trash, most recently trashed first.
List<TrashItem> trashItemsOf(VaultState state) =>
    [
      for (final entry in state.trash.entries)
        TrashItem(
          entry: entry.entry,
          name: entry.name,
          trashedAt: entry.trashedAt,
          kindId: 'trash.kind.${entry.kind.name}',
          icon: _iconOf(entry.kind),
        ),
      for (final service in state.allBackupServices)
        if (service.trashedAt case final at?)
          TrashItem(entry: service, name: service.serviceName, trashedAt: at, kindId: 'trash.kind.backupCodes', icon: Icons.pin_outlined),
      for (final contact in state.allContacts)
        if (contact.trashedAt case final at?)
          TrashItem(
            entry: contact,
            name: contact.name,
            trashedAt: at,
            kindId: 'trash.kind.contact',
            icon: Icons.person_outline_rounded,
          ),
    ]..sort((a, b) {
      final byTime = b.trashedAt.compareTo(a.trashedAt);
      return byTime != 0 ? byTime : a.id.compareTo(b.id);
    });
