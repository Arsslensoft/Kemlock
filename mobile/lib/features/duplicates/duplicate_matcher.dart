/// Core's duplicate matcher, with the isolate the app runs it in for a large vault.
library;

import 'dart:isolate';

import 'package:kemlock_core/features/duplicates/dedup_cache.dart';
import 'package:kemlock_core/features/duplicates/dedup_tagger.dart';
import 'package:kemlock_core/features/duplicates/duplicate_matcher.dart';
import 'package:kemlock_core/features/duplicates/duplicate_normalise.dart';
import 'package:kemlock_core/features/duplicates/duplicate_rules.dart';
import 'package:kemlock_core/features/duplicates/duplicate_tags.dart';

export 'package:kemlock_core/features/duplicates/duplicate_matcher.dart';

/// [findDuplicates], in an isolate above [isolateItemThreshold] items: 160,000 HMACs for 5,000 items shouldn't hold up
/// the screen. The groups hold the very items given. An isolate that can't be started, or can't be sent what it needs,
/// leaves the work to this one.
Future<List<DuplicateGroup>> findDuplicatesAsync({
  required List<DedupItem> items,
  required Map<String, Map<String, DedupItemTags>> tags,
  SiteResolver sites = const SiteResolver(),
  KeyIdentityOf? keyIdentityOf,
  List<int>? runKey,
}) async {
  if (items.length > isolateItemThreshold) {
    try {
      final found = await Isolate.run(() {
        final at = Map<DedupItem, int>.identity()..addAll({for (final (i, item) in items.indexed) item: i});
        return [
          for (final group in findDuplicates(items: items, tags: tags, sites: sites, keyIdentityOf: keyIdentityOf, runKey: runKey))
            (reason: group.reason, indexes: [for (final item in group.items) at[item]!]),
        ];
      });
      return [
        for (final group in found) DuplicateGroup(reason: group.reason, items: [for (final i in group.indexes) items[i]]),
      ];
    } on Object {
      // Not sendable, or no isolate to be had: the same work here
    }
  }
  return findDuplicates(items: items, tags: tags, sites: sites, keyIdentityOf: keyIdentityOf, runKey: runKey);
}
