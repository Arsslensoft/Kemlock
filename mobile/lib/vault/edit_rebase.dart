/// What saving an edit form writes. A form holds a copy of the item from when it opened, and the vault's item may have changed
/// since (another device's edit, taken in by a sync): writing the form's whole copy would take that change back. Only what the
/// person changed is applied, over the item the vault holds now.
library;

import 'dart:math' show min;

import 'package:collection/collection.dart' show mergeSort;
import 'package:kemlock_core/models/item_history.dart' show contentOf, versionsOf, withVersions;
import 'package:kemlock_core/models/json.dart' show unset;
import 'package:kemlock_core/models/report_settings.dart';

import '../features/duplicates/duplicate_merge.dart' show mergeItemOf, mergeKindOf;
import '../features/sync/sync_merge.dart' show canonical;
import '../models/key_account.dart';
import '../models/login.dart';
import '../models/vault_entry.dart';

/// [edited], what the form gives now, over [current], the vault's item: the members that differ from [opened], what the form gave
/// as it opened on [original], are the person's changes, and every other member is [current]'s. While nothing else changed the
/// item since the form opened, [edited] is saved whole.
T rebasedEdit<T extends VaultEntry<T>>({required T original, required T opened, required T edited, required T current}) {
  if (identical(current, original) || _same(current.toJson(), original.toJson())) return edited;
  final merged = _rebaseMap(opened.toJson(), edited.toJson(), current.toJson());
  return mergeItemOf(mergeKindOf(current), merged)! as T;
}

/// [now] with the change a failed save made taken back: the change made [written] of [before]. Only what it touched goes back,
/// in the list as it is by now: what a sync brought in, changed or took out while the save ran is the vault's.
List<T> takenBack<T extends VaultEntry<T>>(List<T> before, List<T> written, List<T> now) {
  final was = {for (final item in before) item.id: item};
  final wrote = {for (final item in written) item.id: item};
  final held = {for (final item in now) item.id};

  T? back(T item) {
    final old = was[item.id];
    final mine = wrote[item.id];
    // Not written by the change: it came since, or the change took it out and it is here again
    if (mine == null || identical(old, mine)) return item;
    final untouched = _same(item.toJson(), mine.toJson());
    if (old == null) return untouched ? null : item;
    if (untouched) return old;
    // Changed again since: only what the failed change set goes back, and the later time stays. These two kinds have no merge
    if (item is KeyAccount || item is ReportSettings) return item;
    final json = old.toJson()..remove('updatedAt');
    if (mine.toJson()['updatedAt'] case final time?) json['updatedAt'] = time;
    final target = _revertible((mergeItemOf(mergeKindOf(old), json)! as T).toJson(), mine.toJson(), item.toJson());
    var reverted = mergeItemOf(mergeKindOf(item), _rebaseMap(mine.toJson(), target, item.toJson()))! as T;
    // Versions and replaced passwords are lists a sync adds to: only what the failed change added goes, and what it took comes back.
    // Content or a password the change set that was set again since stays, and then what the change added may be the only copy of
    // what was there before it, so that stays too
    final contentStays = _setSince(contentOf(old.toJson()), contentOf(mine.toJson()), contentOf(item.toJson()));
    reverted = withVersions(
      reverted,
      _undone(versionsOf(old), versionsOf(mine), versionsOf(item), (v) => v.toJson(), (v) => v.at, keepAdded: contentStays),
    );
    if ((old, mine, item, reverted) case (final Login old, final Login mine, final Login item, final Login login)) {
      final passwords = _undone(
        [...?old.previousPasswords],
        [...?mine.previousPasswords],
        [...?item.previousPasswords],
        (p) => p.toJson(),
        (p) => p.until,
        keepAdded: _setSince(old.password, mine.password, item.password),
      ).take(previousPasswordsKept).toList();
      return login.copyWith(previousPasswords: passwords.isEmpty ? unset : passwords) as T;
    }
    return reverted;
  }

  final out = [for (final item in now) ?back(item)];
  // What the change took out goes back where it was
  for (final (i, item) in before.indexed) {
    if (!wrote.containsKey(item.id) && !held.contains(item.id)) out.insert(min(i, out.length), item);
  }
  return out;
}

bool _same(Object? a, Object? b) => identical(a, b) || canonical(a) == canonical(b);

/// [old] but for the members [held] no longer has as [mine] wrote them: those were changed again since, and stay. Tags,
/// documents and files are added and removed one by one as it is ([_rebaseValue]).
Map<String, Object?> _revertible(Map<String, Object?> old, Map<String, Object?> mine, Map<String, Object?> held) {
  final out = {...old};
  const websites = {'websites', 'uris'};
  final sitesMoved = websites.any((key) => !_same(mine[key], held[key]));
  for (final key in {...old.keys, ...mine.keys}) {
    if (const {'tags', 'documents', 'attachments'}.contains(key)) continue;
    if ((old[key], mine[key], held[key])
        case (final Map<String, Object?> was, final Map<String, Object?> wrote, final Map<String, Object?> now) when key == 'address') {
      out[key] = _revertible(was, wrote, now);
    } else if (websites.contains(key) ? sitesMoved : !_same(mine[key], held[key])) {
      mine.containsKey(key) ? out[key] = mine[key] : out.remove(key);
    }
  }
  return out;
}

/// Whether what a change made [wrote] of [was] has been set again since, as [held] has it.
bool _setSince(Object? was, Object? wrote, Object? held) => !_same(was, wrote) && !_same(wrote, held);

/// [held], a list newest first, without what a change that made [wrote] of [was] added (with [keepAdded], that stays), and with
/// what it took out.
List<E> _undone<E>(List<E> was, List<E> wrote, List<E> held, Object? Function(E) body, int Function(E) time, {required bool keepAdded}) {
  final before = {for (final element in was) canonical(body(element))};
  final after = {for (final element in wrote) canonical(body(element))};
  final there = {for (final element in held) canonical(body(element))};
  final out = [
    for (final element in held)
      if (keepAdded || before.contains(canonical(body(element))) || !after.contains(canonical(body(element)))) element,
    for (final element in was)
      if (!after.contains(canonical(body(element))) && !there.contains(canonical(body(element)))) element,
  ];
  mergeSort(out, compare: (a, b) => time(b).compareTo(time(a)));
  return out;
}

/// [held] with the members that differ between [was] and [now] taken from [now].
Map<String, Object?> _rebaseMap(Map<String, Object?> was, Map<String, Object?> now, Map<String, Object?> held) {
  final out = {...held};
  // The hosts and the addresses with their rules say the same websites: they are taken together
  const websites = {'websites', 'uris'};
  if (websites.any((key) => !_same(was[key], now[key]))) {
    for (final key in websites) {
      now.containsKey(key) ? out[key] = now[key] : out.remove(key);
    }
  }
  for (final key in {...was.keys, ...now.keys}) {
    if (websites.contains(key) || _same(was[key], now[key])) continue;
    final value = _rebaseValue(key, was[key], now[key], held[key]);
    value == null ? out.remove(key) : out[key] = value;
  }
  return out;
}

/// The value of [key], which the person changed from [was] to [now], over [held], what the vault's item has.
Object? _rebaseValue(String key, Object? was, Object? now, Object? held) {
  if (_same(was, held)) return now;
  // An address's lines are edited one by one; documents, files and tags are added and removed one by one
  if (key == 'address' && now is Map<String, Object?> && held is Map<String, Object?>) {
    return _rebaseMap(was is Map<String, Object?> ? was : const {}, now, held);
  }
  if (key == 'tags' || key == 'documents' || key == 'attachments') {
    return _rebaseList(_list(was), _list(now), _list(held));
  }
  return now;
}

List<Object?> _list(Object? value) => value is List<Object?> ? value : const [];

/// An element of a list that is added and removed one by one: a document or a file by its id, a tag by itself.
Object? _idOf(Object? element) => element is Map<String, Object?> ? element['id'] ?? canonical(element) : element;

/// [held] with the elements the person removed gone, those they changed replaced and those they added at the end. Null when none
/// is left, as an item's body leaves the member out.
List<Object?>? _rebaseList(List<Object?> was, List<Object?> now, List<Object?> held) {
  final before = {for (final element in was) _idOf(element): element};
  final after = {for (final element in now) _idOf(element): element};
  final there = {for (final element in held) _idOf(element)};
  final out = <Object?>[
    for (final element in held)
      if (!before.containsKey(_idOf(element)) || after.containsKey(_idOf(element)))
        if (before.containsKey(_idOf(element)) && !_same(before[_idOf(element)], after[_idOf(element)])) after[_idOf(element)] else element,
    for (final element in now)
      // Added by the person, or changed by them and removed elsewhere since
      if (!there.contains(_idOf(element)) && (!before.containsKey(_idOf(element)) || !_same(before[_idOf(element)], element))) element,
  ];
  return out.isEmpty ? null : out;
}
