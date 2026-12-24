// The "not duplicates" answers and the merges that can be undone, which name items by id, follow an item given a new one.

import '../../vault/vault_store.dart';
import '../sync/sync_merge.dart' show canonical;
import 'dedup_cache.dart' show DedupAnswers;
import 'dedup_store.dart';
import 'duplicate_matcher.dart' show dismissalKey;

/// [json] with each id of [newIds] replaced, old to new: in values, in keys, and in a dismissal's key (the ids joined).
Object? withIdsIn(Object? json, Map<String, String> newIds) => switch (json) {
  final String text when text.contains('|') && text.split('|').any(newIds.containsKey) => dismissalKey(
    text.split('|').map((id) => newIds[id] ?? id),
  ),
  final String text => newIds[text] ?? text,
  final List<Object?> list => [for (final item in list) withIdsIn(item, newIds)],
  final Map<String, Object?> map => <String, Object?>{
    for (final MapEntry(:key, :value) in map.entries) withIdsIn(key, newIds)! as String: withIdsIn(value, newIds),
  },
  _ => json,
};

/// Says of the new ids what the stored answers say of the old ones.
Future<void> followIdsInDuplicates(VaultStore vault, VaultSession session, Map<String, String> newIds) async {
  final store = DedupStore(vault);
  final answers = await store.loadAnswers(session);
  final held = answers.toJson();
  final next = withIdsIn(held, newIds);
  if (canonical(next) != canonical(held)) await store.saveAnswers(DedupAnswers.fromJson(next), session);
}
