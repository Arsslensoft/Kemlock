// An item that changes owner may need a new id: the server holds an id as its owner's and refuses it from any other
// (`needsNewIdToMove`). The ids given anew are kept here, for what is on screen or on record by an old one.

import 'package:flutter_riverpod/flutter_riverpod.dart';

export 'package:kemlock_core/vault/item_links.dart' show needsNewIdToMove, withNewIds;

/// The ids items were given anew while the app runs, by the old ones.
final newIdsProvider = NotifierProvider<NewIds, Map<String, String>>(NewIds.new);

class NewIds extends Notifier<Map<String, String>> {
  @override
  Map<String, String> build() => const {};

  void add(Map<String, String> renamed) => state = {...state, ...renamed};

  /// The id the item shown as [id] goes by now.
  String current(String id) => currentIdIn(state, id);
}

/// [id] followed through [renamed] to the id it goes by now.
String currentIdIn(Map<String, String> renamed, String id) {
  var now = id;
  // Never more steps than there are names, so a circle ends too
  for (var step = 0; step < renamed.length; step++) {
    final next = renamed[now];
    if (next == null) break;
    now = next;
  }
  return now;
}

/// The id the item shown as [id] goes by now, for a widget's build, which is run again when the item is given a new one.
String followedId(WidgetRef ref, String id) => ref.watch(newIdsProvider.select((renamed) => currentIdIn(renamed, id)));
