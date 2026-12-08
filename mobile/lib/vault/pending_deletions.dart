import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// When each item this phone deleted from the Trash (delete forever, empty, the purge) was trashed, by id, until a sync has carried
/// the deletion: the sync dates the item's tombstone then, not at the time it runs, so an item another device restored since (a later
/// change) outlives the deletion (kemlock-core's docs/trash.md, `mergeScope`'s `deletedAt`). Held in memory: a phone restarted before
/// the sync falls back on the date of the synced file's own copy of the item, which is in the Trash too.
class PendingDeletions {
  final Map<String, int> _dates = {};

  /// The dates recorded and not yet settled, by id.
  Map<String, int> get dates => Map.unmodifiable(_dates);

  /// Notes [removedAt], the time each deleted item last changed (`TrashChange.removedAt`). An id noted twice keeps the earlier time.
  void record(Map<String, int> removedAt) {
    for (final MapEntry(:key, :value) in removedAt.entries) {
      final held = _dates[key];
      _dates[key] = held == null ? value : math.min(held, value);
    }
  }

  /// Forgets [ids]: a sync carried their deletion.
  void settle(Iterable<String> ids) => ids.forEach(_dates.remove);
}

final pendingDeletionsProvider = Provider<PendingDeletions>((ref) => PendingDeletions());
