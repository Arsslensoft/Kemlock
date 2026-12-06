/// The notifications before a PGP key expires (openspec:
/// add-key-expiry-warnings): which ones a vault's keys call for, and keeping
/// the phone's scheduled notifications equal to them. The same goes for the cards, identity documents and other keys with an expiry
/// (docs/security-reports.md, section 4), which are announced when their alert window opens and then as keys are, in notifications of
/// their own that say only how many items expire and when.
///
/// A vault's contents can be read only while it is open, so everything that
/// must happen on a locked phone is scheduled beforehand: on every unlock
/// and every change to the keys. A notification names no key, user ID,
/// address or vault, and a hidden vault gets none at all, since one on the
/// lock screen would show that the vault exists.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kemlock_core/features/reports/report_expiry.dart';
import 'package:kemlock_core/features/reports/report_types.dart';
import 'package:kemlock_core/models/health_ignore.dart';

import '../../core/providers.dart';
import '../../core/storage/key_value_store.dart';
import '../../crypto/bytes.dart';
import '../../crypto/keys/keys.dart' as crypto;
import '../../i18n/messages.dart';
import '../../models/identity.dart';
import '../../models/payment_card.dart';
import '../../models/vault_key.dart';
import '../../platform/reminders.dart';
import '../../vault/vault_controller.dart';
import '../../vault/vault_providers.dart';
import '../../vault/vault_registry.dart';
import '../security/security_local.dart';
import '../settings/prefs.dart';
import 'key_standing.dart';

/// How many days before a key's expiry it is announced; 0 is the day itself.
const reminderDaysBefore = [30, 7, 1, 0];

/// The hour of the day, on the phone's clock, a reminder is shown at.
const reminderHour = 9;

/// iOS keeps 64 pending notifications per app; the soonest this many are
/// scheduled and the next unlock fills in the rest.
const maxPendingReminders = 60;

/// One notification a vault's keys call for: at [when], 09:00 on its day,
/// saying that [count] keys expire in [daysLeft] days.
typedef WantedReminder = ({DateTime when, int daysLeft, int count});

/// The reminders the keys of [standings] call for after [now]: for each key
/// with an expiry ahead, 30, 7 and 1 days before its last day and on that
/// day, at 09:00, leaving out those whose time has passed. Keys due on the
/// same day share one notification, which counts them. A key that expired
/// or was revoked calls for none. At most [limit], the soonest.
///
/// Days are those of the calendar [now] is on: the phone's time zone for a
/// local time, UTC for a UTC one.
///
/// When keys with different days left fall on one morning (one a week from
/// its expiry, another a day from it), the notification speaks for those
/// nearest their expiry; the others have their own later mornings.
///
/// [localOf] is how an instant is put on the phone's calendar (`DateTime.toLocal`), which a test replaces to stand in another time zone.
List<WantedReminder> wantedReminders(
  Iterable<KeyStanding> standings,
  DateTime now, {
  int limit = maxPendingReminders,
  @visibleForTesting DateTime Function(DateTime instant) localOf = _toLocal,
}) => _wanted(
  [
    for (final standing in standings)
      if (standing.expires case final expires? when !standing.standing.isOver)
        (expires: expires, daysBefore: reminderDaysBefore, utcDay: false),
  ],
  now,
  limit,
  localOf,
);

DateTime _toLocal(DateTime instant) => instant.toLocal();

/// What a card, an identity document or a key with an expiry date calls for: it expires at [expires], and its alert window opens
/// [lead] days before (docs/security-reports.md, section 4: 2 months for a card, 6 months for a document, 9 for a passport, 60 days for a
/// key).
typedef ItemExpiry = ({DateTime expires, int lead});

/// The reminders the cards, identity documents and other keys of [items] call for after [now], as [wantedReminders] works them out:
/// when the alert window opens, then 30, 7 and 1 days before the last day and on it, at 09:00. Items due on one morning share a
/// notification, which counts them.
///
/// An item's expiry is the last millisecond of a UTC calendar day, so its last day is that UTC date on whatever calendar [now] is on,
/// not the day those milliseconds fall on in the phone's time zone, which is the next one east of Greenwich.
List<WantedReminder> wantedItemReminders(
  Iterable<ItemExpiry> items,
  DateTime now, {
  int limit = maxPendingReminders,
  @visibleForTesting DateTime Function(DateTime instant) localOf = _toLocal,
}) => _wanted(
  [
    for (final item in items)
      (expires: item.expires, daysBefore: [item.lead, ...reminderDaysBefore.where((days) => days < item.lead)], utcDay: true),
  ],
  now,
  limit,
  localOf,
);

List<WantedReminder> _wanted(
  Iterable<({DateTime expires, List<int> daysBefore, bool utcDay})> entries,
  DateTime now,
  int limit,
  DateTime Function(DateTime instant) localOf,
) {
  DateTime morning(DateTime day, int daysBefore) => now.isUtc
      ? DateTime.utc(day.year, day.month, day.day - daysBefore, reminderHour)
      : DateTime(day.year, day.month, day.day - daysBefore, reminderHour);

  // Morning -> days left -> how many items
  final byMorning = <DateTime, Map<int, int>>{};
  for (final entry in entries) {
    final expires = entry.expires;
    if (!now.isBefore(expires)) continue;
    final utc = expires.toUtc();
    final lastDay = entry.utcDay
        ? (now.isUtc ? utc : DateTime(utc.year, utc.month, utc.day))
        : (now.isUtc ? utc : localOf(expires));
    for (final daysBefore in entry.daysBefore) {
      final when = morning(lastDay, daysBefore);
      if (!when.isAfter(now)) continue;
      final counts = byMorning.putIfAbsent(when, () => {});
      counts[daysBefore] = (counts[daysBefore] ?? 0) + 1;
    }
  }
  final wanted = [
    for (final MapEntry(key: morningOf, value: counts) in byMorning.entries)
      () {
        final nearest = counts.keys.reduce((a, b) => a < b ? a : b);
        return (when: morningOf, daysLeft: nearest, count: counts[nearest]!);
      }(),
  ]..sort((a, b) => a.when.compareTo(b.when));
  return wanted.length > limit ? wanted.sublist(0, limit) : wanted;
}

/// The title of every key reminder. It is fixed, and names nothing.
String reminderTitle(Messages messages) => messages.t('reminders.key.title');

/// What a reminder says: how many keys expire, and when. Nothing else.
String reminderBody(Messages messages, WantedReminder reminder) => messages.t(
  switch (reminder.daysLeft) {
    0 => 'reminders.key.today',
    1 => 'reminders.key.tomorrow',
    7 => 'reminders.key.in7',
    _ => 'reminders.key.in30',
  },
  {'count': reminder.count},
);

/// The expiry of each card, identity document and non-PGP key that has one, as the security reports read it (core's `cardExpiresAt`,
/// `identityExpiry` and `keyExpiry`, UTC), with the lead time of its type. An item whose expiry the person dismissed in the hub is
/// left out, as long as it expires on the day the dismissal was made for: in the item itself, or on this phone alone ([deviceIgnores], by
/// item id, for a shared item the account may not edit).
List<ItemExpiry> itemExpiries(
  Iterable<PaymentCard> cards,
  Iterable<Identity> identities,
  Iterable<VaultKey> keys, {
  Map<String, Map<String, HealthIgnoreEntry>> deviceIgnores = const {},
}) {
  bool dismissed(String id, Map<String, Object?> extra, int expiresAt) {
    final date = utcDateOf(expiresAt);
    bool on(Map<String, HealthIgnoreEntry>? held) =>
        held != null && (held[FindingKind.expiring]?.context == date || held[FindingKind.expired]?.context == date);
    return on(readHealthIgnore(extra)) || on(deviceIgnores[id]);
  }

  ItemExpiry? make(String id, Map<String, Object?> extra, String type, int? expiresAt) {
    if (expiresAt == null || dismissed(id, extra, expiresAt)) return null;
    return (expires: DateTime.fromMillisecondsSinceEpoch(expiresAt, isUtc: true), lead: DatedType.leadDays[type]!);
  }

  return [
    for (final card in cards) ?make(card.id, card.extra, DatedType.card, cardExpiresAt(card)),
    for (final identity in identities)
      if (identityExpiry(identity) case final expiry?) ?make(identity.id, identity.extra, expiry.type, expiry.expiresAt),
    for (final key in keys)
      if (key.kind != KeyKind.pgp)
        if (keyExpiry(key) case final expiry?) ?make(key.id, key.extra, expiry.type, expiry.expiresAt),
  ];
}

/// The title of every reminder of cards, documents and other keys. It is fixed, and names nothing.
String itemReminderTitle(Messages messages) => messages.t('reminders.item.title');

/// What a reminder of items says: how many expire, and when. Nothing else.
String itemReminderBody(Messages messages, WantedReminder reminder) => messages.t(
  switch (reminder.daysLeft) {
    0 => 'reminders.item.today',
    1 => 'reminders.item.tomorrow',
    _ => 'reminders.item.inDays',
  },
  {'count': reminder.count, 'days': reminder.daysLeft},
);

/// The id of a vault's notification of items on the morning of [when]: apart from the key reminders' of that morning.
int itemReminderId(String vaultId, DateTime when) => notificationId('$vaultId|items|${_date(when)}');

/// The id of a vault's notification on the morning of [when]: a stable
/// 31-bit hash (FNV-1a) of the vault's id and the date. It says which vault
/// and which day, never which key.
int reminderId(String vaultId, DateTime when) => notificationId('$vaultId|${_date(when)}');

/// A stable 31-bit hash (FNV-1a) of [seed], for the id of a notification that names no more than what the seed does.
int notificationId(String seed) {
  var hash = 0x811c9dc5;
  for (final unit in utf8.encode(seed)) {
    hash = ((hash ^ unit) * 0x01000193) & 0xffffffff;
  }
  return hash & 0x7fffffff;
}

String _date(DateTime when) =>
    '${when.year.toString().padLeft(4, '0')}-${when.month.toString().padLeft(2, '0')}-${when.day.toString().padLeft(2, '0')}';

/// Keeps the phone's scheduled notifications equal to what the keys call
/// for.
///
/// What each listed vault has scheduled is kept in the app's own storage
/// under [keyKeyReminders], as notification ids with the date, days left
/// and count each was scheduled for: enough to cancel a vault's
/// notifications while another vault is open, and to leave alone the ones
/// that are already right. It holds no key and no name, and a hidden vault
/// never reaches it.
class KeyReminders {
  KeyReminders(this._ref);

  final Ref _ref;
  Future<void> _tail = Future.value();

  Reminders get _reminders => _ref.read(remindersProvider);
  KeyValueStore get _store => _ref.read(keyValueStoreProvider);
  VaultRegistry get _vaults => _ref.read(vaultRegistryProvider);

  /// One change at a time, in the order asked: each reads what the last wrote.
  Future<void> _queued(Future<void> Function() work) {
    final run = _tail.then((_) => work());
    // A phone that refuses a call must not stop the next one
    _tail = run.catchError((Object _) {});
    return _tail;
  }

  Map<String, Map<String, String>> _read() {
    try {
      final parsed = jsonDecode(_store.getItem(keyKeyReminders) ?? '{}');
      if (parsed is! Map<String, Object?>) return {};
      return {
        for (final MapEntry(key: vault, value: ids) in parsed.entries)
          if (ids is Map<String, Object?>)
            vault: {
              for (final MapEntry(key: id, value: what) in ids.entries)
                if (what is String && int.tryParse(id) != null) id: what,
            },
      };
    } on FormatException {
      return {};
    }
  }

  void _write(Map<String, Map<String, String>> all) {
    all.removeWhere((_, ids) => ids.isEmpty);
    if (all.isEmpty) {
      if (_store.getItem(keyKeyReminders) != null) _store.removeItem(keyKeyReminders);
    } else {
      _store.setItem(keyKeyReminders, jsonEncode(all));
    }
  }

  /// Makes the scheduled notifications of [vault], the open vault, match
  /// its [keys]: cancels those no longer called for and schedules the
  /// missing ones, leaving the rest alone. With reminders off it cancels
  /// all of the vault's. A hidden vault is left out here, where the vault is
  /// known, so no caller can forget it: nothing is scheduled for it, and
  /// whatever it had scheduled while it was listed is taken back.
  ///
  /// [cards] and [identities] are the vault's other items with an expiry, which get reminders of their own, and so does a [keys]
  /// entry that is not a PGP key and has an `expiresOn`. [deviceIgnores] are this phone's own dismissals of expiries, by item id.
  Future<void> sync(
    VaultInfo vault,
    List<VaultKey> keys, {
    List<PaymentCard> cards = const [],
    List<Identity> identities = const [],
    LocalHealthIgnore deviceIgnores = const {},
  }) => _queued(() => _sync(vault, keys, cards, identities, deviceIgnores));

  Future<void> _sync(
    VaultInfo vault,
    List<VaultKey> keys,
    List<PaymentCard> cards,
    List<Identity> identities,
    LocalHealthIgnore deviceIgnores,
  ) async {
    if (vault.hidden || !_vaults.isListed(vault.id)) return _cancelVault(vault.id);
    final prefs = Prefs.parse(_store.getItem(_vaults.vaultKey(prefsKey, vault.id)));
    if (!prefs.keyReminders) return _cancelVault(vault.id);

    final now = _ref.read(clockProvider)();
    final all = _read();
    final mine = all[vault.id] ?? const <String, String>{};
    // Room is shared with the other vaults' notifications
    final others = all.entries.where((entry) => entry.key != vault.id).fold(0, (sum, entry) => sum + entry.value.length);
    final limit = (maxPendingReminders - others).clamp(0, maxPendingReminders);
    final messages = _ref.read(messagesProvider);
    final locale = messages.locale.name;
    // Every notification the vault calls for, by id, with what it says: the keys', then the items'
    final calls = <({int id, WantedReminder reminder, bool item})>[
      for (final reminder in wantedReminders([for (final key in keys) ?_standingOf(key, now)], now, limit: limit))
        (id: reminderId(vault.id, reminder.when), reminder: reminder, item: false),
      for (final reminder in wantedItemReminders(itemExpiries(cards, identities, keys, deviceIgnores: deviceIgnores), now, limit: limit))
        (id: itemReminderId(vault.id, reminder.when), reminder: reminder, item: true),
    ]..sort((a, b) => a.reminder.when.compareTo(b.reminder.when));

    final pending = await _reminders.pending();
    final next = <String, String>{};
    for (final (:id, :reminder, :item) in calls.take(limit)) {
      // What it was scheduled to say, so a change of count or language schedules it again
      final what = '${item ? 'item ' : ''}${_date(reminder.when)} ${reminder.daysLeft} ${reminder.count} $locale';
      next['$id'] = what;
      if (mine['$id'] == what && pending.contains(id)) continue;
      await _reminders.schedule(
        id: id,
        when: reminder.when,
        title: item ? itemReminderTitle(messages) : reminderTitle(messages),
        body: item ? itemReminderBody(messages, reminder) : reminderBody(messages, reminder),
      );
    }
    for (final id in mine.keys) {
      if (!next.containsKey(id)) await _reminders.cancel(int.parse(id));
    }
    _write({...all, vault.id: next});
  }

  /// The same for the vault that is open now; nothing while none is.
  ///
  /// It waits for the dismissals this phone keeps for shared items, which are read when the vault opens, and is asked again when they
  /// change ([keyReminderEffectsProvider]).
  Future<void> syncOpenVault() async {
    if (!_ref.read(vaultControllerProvider).isUnlocked) return;
    final ignores = await _ref.read(localHealthIgnoreProvider.notifier).current();
    // The vault may have locked while they were read
    final state = _ref.read(vaultControllerProvider);
    if (!state.isUnlocked) return;
    await sync(state.vault, state.keys, cards: state.cards, identities: state.identities, deviceIgnores: ignores);
  }

  KeyStanding? _standingOf(VaultKey key, DateTime now) {
    final public = key.publicKey;
    if (key.kind != KeyKind.pgp || public == null) return null;
    try {
      return keyStanding(_ref.read(pgpKeyInfoReaderProvider)(unb64(public)), now);
    } on crypto.KeyFormatException {
      return null;
    } on FormatException {
      return null;
    }
  }

  Future<void> _cancelVault(String id) async {
    final all = _read();
    final mine = all.remove(id);
    if (mine == null) return;
    for (final scheduled in mine.keys) {
      await _reminders.cancel(int.parse(scheduled));
    }
    _write(all);
  }

  /// Takes back every notification scheduled for the vault [id], whichever
  /// vault is open: when it is deleted.
  Future<void> cancelVault(String id) => _queued(() => _cancelVault(id));

  /// Takes back every key reminder on the phone: when every vault is
  /// erased. The app schedules no other notification, so whatever is
  /// pending goes, with or without the record of it, which the erasing has
  /// already removed.
  Future<void> cancelAll() => _queued(() async {
    final ids = {
      for (final vault in _read().values)
        for (final id in vault.keys) int.parse(id),
      ...await _reminders.pending(),
    };
    for (final id in ids) {
      await _reminders.cancel(id);
    }
    _write({});
  });
}

final keyRemindersProvider = Provider<KeyReminders>(KeyReminders.new);

/// What keeps the reminders right while a vault is open, listened to by the app's shell: the dismissals this phone keeps for shared
/// cards, identities and keys are read after the vault opens and change when one is dismissed or brought back, and an expiry
/// dismissed there is not announced.
final keyReminderEffectsProvider = Provider<void>((ref) {
  ref.listen(localHealthIgnoreProvider, (_, _) => unawaited(ref.read(keyRemindersProvider).syncOpenVault()));
});

/// Turns the open vault's key reminders on, after asking the phone for
/// permission to notify: false, with nothing changed, when it is refused.
/// Either way the Vault tab's offer is not made again.
Future<bool> turnKeyRemindersOn(WidgetRef ref) async {
  final prefs = ref.read(prefsProvider.notifier);
  final reminders = ref.read(keyRemindersProvider);
  final granted = await ref.read(remindersProvider).requestPermission();
  prefs.update((prefs) => prefs.copyWith(keyReminders: granted ? true : null, keyRemindersOffered: true));
  if (granted) await reminders.syncOpenVault();
  return granted;
}

/// Turns the open vault's key reminders off, and takes back what it had scheduled.
Future<void> turnKeyRemindersOff(WidgetRef ref) async {
  final reminders = ref.read(keyRemindersProvider);
  ref.read(prefsProvider.notifier).update((prefs) => prefs.copyWith(keyReminders: false));
  await reminders.syncOpenVault();
}

/// Whether the Vault tab offers key reminders: once, when the open vault
/// holds a PGP key with an expiry ahead, reminders are off and were never
/// offered. Never while a hidden vault is open, which gets none; that is
/// decided here, with [KeyReminders.sync], and not in the screens.
bool offersKeyReminders({required VaultInfo vault, required bool listed, required Prefs prefs, required Iterable<KeyStanding> standings}) =>
    !vault.hidden &&
    listed &&
    !prefs.keyReminders &&
    !prefs.keyRemindersOffered &&
    standings.any((standing) => standing.expires != null && !standing.standing.isOver && standing.daysLeft != null);
