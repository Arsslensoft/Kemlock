// What a person can do about a finding of the security reports: dismiss it (docs/security-reports.md, section 6), switch an
// unsecured website to https (plan 10), or read how to turn on two-step login (plan 11). The pure parts are here, so tests read
// them without a vault; `security_page.dart` calls them.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kemlock_core/features/reports/report_dismiss.dart' as dismissals;
import 'package:kemlock_core/features/reports/report_links.dart';
import 'package:kemlock_core/features/reports/report_types.dart';
import 'package:kemlock_core/models/identity.dart';
import 'package:kemlock_core/models/json.dart' show unset;
import 'package:kemlock_core/models/login.dart';
import 'package:kemlock_core/models/payment_card.dart';
import 'package:kemlock_core/models/vault_entry.dart';
import 'package:kemlock_core/models/vault_key.dart';
import 'package:kemlock_core/models/website_rule.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/providers.dart';
import '../../core/toasts.dart';
import '../../i18n/messages.dart';
import '../../platform/links.dart';
import '../../ui/ui.dart';
import '../../vault/vault_controller.dart';
import '../spaces/hidden_passwords.dart';
import 'security_local.dart';

/// [items] (logins, or cards, identities and keys) split by whether the account may edit them: the others get a dismissal on this
/// device only. [hidden]'s verified chain says, and fails closed.
({List<T> editable, List<T> readOnly}) splitByEditRights<T extends VaultEntry<Object?>>(Iterable<T> items, HiddenPasswords hidden) {
  final editable = <T>[];
  final readOnly = <T>[];
  for (final item in items) {
    (hidden.canEdit(item) ? editable : readOnly).add(item);
  }
  return (editable: editable, readOnly: readOnly);
}

/// Whether [finding] names cards, identities and keys (an expiry), not logins.
bool isDatedFinding(Finding finding) => finding.kind == FindingKind.expired || finding.kind == FindingKind.expiring;

/// The cards, identities and keys of the vault that [finding] names, with the ones among [ids] when it is given.
dismissals.DatedItems _datedNamed(VaultState state, Finding finding, {Set<String>? ids}) {
  bool wanted(VaultEntry<Object?> item) => finding.itemIds.contains(item.id) && (ids == null || ids.contains(item.id));
  return (
    cards: [
      for (final card in state.cards)
        if (wanted(card)) card,
    ],
    identities: [
      for (final identity in state.identities)
        if (wanted(identity)) identity,
    ],
    keys: [
      for (final key in state.keys)
        if (wanted(key)) key,
    ],
  );
}

dismissals.DatedItems _dismissedDated(Finding finding, Iterable<VaultEntry<Object?>> items, int now) {
  final held = _datedOf(items);
  return dismissals.dismissDated(finding, cards: held.cards, identities: held.identities, keys: held.keys, now: now);
}

List<VaultEntry<Object?>> _allOf(dismissals.DatedItems items) => [...items.cards, ...items.identities, ...items.keys];

dismissals.DatedItems _datedOf(Iterable<VaultEntry<Object?>> items) => (
  cards: items.whereType<PaymentCard>().toList(),
  identities: items.whereType<Identity>().toList(),
  keys: items.whereType<VaultKey>().toList(),
);

/// Whether [uri] is an explicit `http://` address: what "Switch to https" edits, and only that.
bool isHttpAddress(String uri) => uri.trim().toLowerCase().startsWith('http://');

/// [rules] with each rule whose address is one of [flagged] (the finding's `uris`, compared trimmed and in lower case) moved from
/// `http://` to `https://`. Every other rule is returned as it was, with its rule number and the keys it holds, and a rule that
/// isn't an explicit `http://` address is never touched. Null when nothing changes.
List<WebsiteRule>? switchedToHttps(List<WebsiteRule> rules, Iterable<String> flagged) {
  final wanted = {for (final uri in flagged) uri.trim().toLowerCase()};
  var changed = false;
  final next = [
    for (final rule in rules)
      if (isHttpAddress(rule.uri) && wanted.contains(rule.uri.trim().toLowerCase()))
        () {
          changed = true;
          return rule.withMatch(rule.match, uri: 'https://${rule.uri.trim().substring('http://'.length)}');
        }()
      else
        rule,
  ];
  return changed ? next : null;
}

/// [login] with the addresses of [flagged] switched to https, or [login] itself when none is.
Login loginSwitchedToHttps(Login login, Iterable<String> flagged) {
  final rules = switchedToHttps(login.rules, flagged);
  if (rules == null) return login;
  final sites = websitesOf(rules);
  return login.copyWith(websites: sites.websites ?? unset, uris: sites.uris ?? unset);
}

/// The `uris` a finding of the unsecured kind names.
List<String> unsecuredUris(Finding finding) => [
  if (finding.detail['uris'] case final List<Object?> uris)
    for (final uri in uris)
      if (uri is String) uri,
];

/// The documentation link of a two-step finding when it is a plain `https://` address, else null: a directory's link is
/// untrusted data, and anything else (an `http://` address, a `javascript:` or `intent:` URI) is never opened.
Uri? twoStepDocumentation(Finding finding) {
  final link = finding.detail['documentation'];
  if (link is! String) return null;
  final uri = Uri.tryParse(link.trim());
  if (uri == null || uri.scheme != 'https' || uri.host.isEmpty || uri.userInfo.isNotEmpty) return null;
  return uri;
}

/// Dismisses [finding] (section 6): on every login it names that the account may edit, in the login itself, so it syncs and every
/// client honours it; and on this device alone for the ones it may not (a read-only shared item). The toast offers Undo, and says
/// when some of it stayed on this device. True once it is saved.
///
/// It works through the app's provider container, not a widget's `ref`: the finding's card leaves the screen as soon as the
/// dismissal is saved, and the toast's Undo outlives it.
Future<bool> dismissFinding(BuildContext context, Finding finding) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final controller = container.read(vaultControllerProvider.notifier);
  final state = container.read(vaultControllerProvider);
  // An expiry names a card, an identity or a key, and its dismissal goes in that item as a login's goes in the login
  final dated = isDatedFinding(finding);
  final named = dated
      ? _allOf(_datedNamed(state, finding))
      : <VaultEntry<Object?>>[
          for (final login in state.logins)
            if (finding.itemIds.contains(login.id)) login,
        ];
  final split = splitByEditRights(named, container.read(hiddenPasswordsProvider));
  final now = container.read(clockProvider)().millisecondsSinceEpoch;
  final dismissed = context.t('security.dismissed');
  final onDevice = context.t('security.dismissed.device');
  final undo = context.t('app.undo');
  if (split.editable.isNotEmpty) {
    final saved = dated
        ? await controller.saveEntries(_allOf(_dismissedDated(finding, split.editable, now)))
        : await controller.replaceLogins(dismissals.dismiss(finding, split.editable.whereType<Login>(), now: now));
    if (!saved) return false;
  }
  final entry = dismissals.dismissalOf(finding, now: now);
  final local = container.read(localHealthIgnoreProvider.notifier);
  for (final item in split.readOnly) {
    await local.dismiss(item.id, finding.kind, entry);
  }
  container
      .read(toastsProvider.notifier)
      .show(
        split.readOnly.isEmpty ? dismissed : onDevice,
        actionLabel: undo,
        onAction: () => unawaited(
          restoreFinding(
            container,
            finding,
            editableIds: split.editable.map((item) => item.id),
            deviceIds: split.readOnly.map((item) => item.id),
          ),
        ),
      );
  return true;
}

/// Brings a dismissed [finding] back: its entry goes from the items in [editableIds] (logins, or cards, identities and keys for an
/// expiry), the ones [dismissFinding] wrote it to and the account may still edit, and from this device for [deviceIds]. An item the
/// finding names that is in neither is not touched: a read-only shared item is never saved, whatever it holds.
Future<bool> restoreFinding(
  ProviderContainer container,
  Finding finding, {
  required Iterable<String> editableIds,
  required Iterable<String> deviceIds,
}) async {
  final now = container.read(clockProvider)().millisecondsSinceEpoch;
  final hidden = container.read(hiddenPasswordsProvider);
  final editable = editableIds.toSet();
  final state = container.read(vaultControllerProvider);
  final controller = container.read(vaultControllerProvider.notifier);
  if (isDatedFinding(finding)) {
    final held = _datedNamed(state, finding, ids: editable);
    final kept = _datedOf(_allOf(held).where(hidden.canEdit));
    final changed = _allOf(dismissals.restoreDated(finding, cards: kept.cards, identities: kept.identities, keys: kept.keys, now: now));
    if (changed.isNotEmpty && !await controller.saveEntries(changed)) return false;
  } else {
    final logins = [
      for (final login in state.logins)
        if (editable.contains(login.id) && hidden.canEdit(login)) login,
    ];
    final changed = dismissals.restore(finding, logins, now: now);
    if (changed.isNotEmpty && !await controller.replaceLogins(changed)) return false;
  }
  final local = container.read(localHealthIgnoreProvider.notifier);
  for (final id in deviceIds) {
    await local.restore(id, finding.kind);
  }
  return true;
}

/// "Switch to https": after the person confirms, edits the `http://` addresses [finding] names on its login, and only those. The
/// site might not support https, which the confirmation says. True when the login was saved with its new addresses.
Future<bool> switchToHttps(BuildContext context, Finding finding) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final addresses = unsecuredUris(finding);
  final confirmed = await showConfirmDialog(
    context,
    icon: const Icon(Icons.https_outlined),
    title: context.t('security.https.title'),
    body: Text(context.t('security.https.body', {'count': addresses.length})),
    confirmLabel: context.t('security.https.confirm'),
    cancelLabel: context.t('logins.cancel'),
    danger: false,
  );
  if (!confirmed || !context.mounted) return false;
  final done = context.t('security.https.done');
  final hidden = container.read(hiddenPasswordsProvider);
  final logins = [
    for (final login in container.read(vaultControllerProvider).logins)
      if (finding.itemIds.contains(login.id) && hidden.canEdit(login)) loginSwitchedToHttps(login, addresses),
  ];
  if (logins.isEmpty || !await container.read(vaultControllerProvider.notifier).replaceLogins(logins)) return false;
  container.read(toastsProvider.notifier).show(done);
  return true;
}

/// The findings about a password, which offer "Change on site" and "Open site".
const passwordFindingKinds = {FindingKind.exposed, FindingKind.reused, FindingKind.weak, FindingKind.old, FindingKind.compromisedSite};

/// Where "Change on site" and "Open site" go for a login (docs/security-reports.md, section 4, "Change-password links"): its first site
/// with a public hostname, as core's `publicHostname` reads it, and the two addresses built on that host. Null when no site of the
/// login has one: an address with a port or a path, an IP address, a name on a private network or no site at all. The addresses are
/// never fetched or checked first.
typedef PasswordLinks = ({String host, Uri change, Uri site});

PasswordLinks? passwordLinksOf(Login login) {
  for (final rule in login.rules) {
    final host = rule.host;
    if (host == null) continue;
    final name = publicHostname(host);
    final change = changePasswordUrl(host);
    final site = siteUrl(host);
    if (name != null && change != null && site != null) return (host: name, change: Uri.parse(change), site: Uri.parse(site));
  }
  return null;
}

/// Opens [link] in the phone's browser, outside the app and with no referrer, as every external link of the app opens.
Future<void> openPasswordLink(BuildContext context, WidgetRef ref, Uri link) async {
  await ref.read(linkOpenerProvider).open(context, link);
}

/// Opens a two-step finding's documentation, which only an `https://` link can be.
Future<void> openTwoStepDocumentation(BuildContext context, WidgetRef ref, Finding finding) async {
  final link = twoStepDocumentation(finding);
  if (link != null) await ref.read(linkOpenerProvider).open(context, link);
}
