// The Security hub (docs/security-reports.md, plan 17): every report on the open vault in one page, each with its count and
// severity and the findings it lists, reusing the login rows. The reports are worked out on the phone by core's engine
// (`security_report.dart`); the page adds what a person can do about a finding: open the login, dismiss it, switch an http://
// address to https, read how to turn on two-step login. The services whose codes and recovery codes had a breach are one of the
// reports too, from the breach alerts that were on their own sheet before.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:kemlock_core/features/reports/report_types.dart';
import 'package:kemlock_core/vault/item_links.dart' show codeOfLogin;
import 'package:material_ui/material_ui.dart';

import '../../app/shell_page.dart';
import '../../core/providers.dart';
import '../../i18n/messages.dart';
import '../../models/identity.dart';
import '../../models/login.dart';
import '../../models/payment_card.dart';
import '../../models/vault_entry.dart';
import '../../models/vault_key.dart';
import '../../platform/links.dart';
import '../../ui/ui.dart';
import '../../vault/vault_controller.dart';
import '../breaches/breach_providers.dart';
import '../breaches/breach_widgets.dart';
import '../breaches/hibp.dart';
import '../cards/card_sheet.dart';
import '../identities/identity_sheet.dart';
import '../keys/key_sheet.dart';
import '../links/link_account.dart';
import '../lock/password_strength.dart';
import '../logins/login_health.dart';
import '../logins/login_listing.dart';
import '../logins/login_sheet.dart';
import '../settings/offline_alert.dart';
import '../spaces/hidden_passwords.dart';
import '../spaces/space_reports_source.dart' show spaceReportPath;
import '../sync/account/account_email_breach.dart';
import '../vault/vault_items.dart' show LoginListing, VaultItemKind;
import 'report_settings.dart';
import 'security_actions.dart';
import 'security_local.dart';
import 'security_report.dart';
import 'security_score.dart';
import 'space_reports.dart';

/// The reports the hub lists, in order: the engine's kinds, with the breached services after the two breach reports. Expired items
/// come before the ones expiring soon.
const _reportKinds = [
  FindingKind.exposed,
  FindingKind.compromisedSite,
  _servicesReport,
  FindingKind.reused,
  FindingKind.weak,
  FindingKind.unsecured,
  FindingKind.noTwoStep,
  FindingKind.old,
  FindingKind.expired,
  FindingKind.expiring,
  FindingKind.historyReused,
  FindingKind.passkeyAvailable,
  FindingKind.missingFields,
];

/// The report of the services of the vault's codes and recovery codes that had a breach: not an engine kind.
const _servicesReport = 'services';

const _reportIcons = {
  FindingKind.exposed: Icons.gpp_bad_outlined,
  FindingKind.compromisedSite: Icons.public_off_outlined,
  _servicesReport: Icons.gpp_maybe_outlined,
  FindingKind.reused: Icons.content_copy_outlined,
  FindingKind.weak: Icons.speed_outlined,
  FindingKind.unsecured: Icons.https_outlined,
  FindingKind.noTwoStep: Icons.phonelink_lock_outlined,
  FindingKind.old: Icons.history_toggle_off_outlined,
  FindingKind.expired: Icons.event_busy_outlined,
  FindingKind.expiring: Icons.event_outlined,
  FindingKind.historyReused: Icons.history_rounded,
  FindingKind.passkeyAvailable: Icons.fingerprint_rounded,
  FindingKind.missingFields: Icons.edit_note_rounded,
};

/// The route of the hub.
const securityPath = '/vault/security';

/// The Security hub page, opened from the Vault tab and from Settings.
class SecurityPage extends ConsumerWidget {
  const SecurityPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final result = ref.watch(securityReportProvider);
    final check = ref.watch(exposedCheckProvider);
    final answers = ref.watch(pwnedCountsProvider);
    final alerts = ref.watch(breachFindingsProvider.select((findings) => findings.alerts));
    final logins = {for (final login in ref.watch(vaultControllerProvider.select((state) => state.logins))) login.id: login};
    final dated = ref.watch(vaultControllerProvider.select((state) => (state.cards, state.identities, state.keys)));
    final datedItems = <String, VaultEntry<Object?>>{
      for (final card in dated.$1) card.id: card,
      for (final identity in dated.$2) identity.id: identity,
      for (final key in dated.$3) key.id: key,
    };
    final findings = result?.findings ?? const <Finding>[];
    final health = ref.watch(loginHealthProvider);
    final accounts = ref.watch(vaultControllerProvider.select((state) => state.accounts));
    final owner = ref.watch(linkAccountProvider);
    final now = ref.watch(clockProvider)();
    final locale = Localizations.localeOf(context).toLanguageTag();
    final messages = context.messages;
    LoginListing listingOf(Login login) => loginListing(
      messages,
      login,
      now: now,
      hasCode: codeOfLogin(login, accounts, account: owner) != null,
      locale: locale,
      warnings: health.of(login.id),
    );
    final checking = answers.isLoading || result == null;
    final total = findings.length + alerts.length;
    final p = context.palette;

    final sections = <Widget>[];
    for (final kind in _reportKinds) {
      final mine = kind == _servicesReport
          ? const <Finding>[]
          : [
              for (final finding in findings)
                if (finding.kind == kind) finding,
            ];
      final count = kind == _servicesReport ? alerts.length : mine.length;
      if (count == 0) continue;
      sections.add(_ReportHeader(kind: kind, count: count));
      if (kind == _servicesReport) {
        sections.addAll([for (final alert in alerts) BreachAlertCard(key: ValueKey('breach-${alert.breach.name}'), alert: alert)]);
      } else {
        sections.addAll([
          for (final finding in mine)
            _FindingCard(
              key: ValueKey('finding:${finding.id}'),
              finding: finding,
              logins: logins,
              datedItems: datedItems,
              listingOf: listingOf,
            ),
        ]);
      }
    }

    return Scaffold(
      backgroundColor: p.background,
      body: StatusBarScrim(
        child: ListView(
          padding: ShellPage.padding(context),
          children: [
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: IconButton(
                tooltip: MaterialLocalizations.of(context).backButtonTooltip,
                icon: const Icon(Icons.arrow_back_rounded),
                onPressed: () => context.go('/vault'),
              ),
            ),
            PageTitle(title: context.t('security.title'), subtitle: context.t('security.subtitle')),
            const SizedBox(height: 16),
            const LeakConfirmBanner(),
            _ExposedNotice(check: check, failed: answers.value?.failed ?? 0),
            if (result != null) ...[
              Padding(
                key: const ValueKey('security-score'),
                padding: const EdgeInsets.only(bottom: 16),
                child: SecurityScoreRing(score: result.score),
              ),
            ],
            Row(
              children: [
                Expanded(
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      checking
                          ? context.t('security.checking')
                          : total == 0
                          ? context.t('security.summary.good')
                          : context.t('security.summary.some', {'count': total}),
                      style: AppType.body1.copyWith(color: total == 0 && !checking ? context.bmc.accentText : p.text),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                OutlinedButton.icon(
                  onPressed: answers.isLoading ? null : () => unawaited(checkNow(ref)),
                  icon: const Icon(Icons.refresh_rounded),
                  label: Text(context.t('security.checkNow')),
                ),
              ],
            ),
            if (logins.isEmpty && alerts.isEmpty && findings.isEmpty)
              EmptyState(icon: const Icon(Icons.shield_outlined), title: context.t('security.noLogins'))
            else if (!checking && total == 0)
              Padding(
                padding: const EdgeInsets.only(top: 16),
                child: AppAlert(severity: AlertSeverity.success, child: Text(context.t('security.empty'))),
              ),
            ...sections,
            const EmailBreachSection(),
            const _SpaceReportsSection(),
            const SizedBox(height: 24),
            Text(context.t('security.note'), style: AppType.caption.copyWith(color: context.bmc.faint)),
            const SizedBox(height: 8),
            const _Credits(),
          ],
        ),
      ),
    );
  }
}

/// The spaces whose report the account may run (docs/security-reports.md, section 13), each opening its page. Nothing for an account
/// that manages none.
class _SpaceReportsSection extends ConsumerWidget {
  const _SpaceReportsSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final spaces = ref.watch(reportableSpacesProvider);
    if (spaces.isEmpty) return const SizedBox.shrink();
    final p = context.palette;
    return Column(
      key: const ValueKey('space-reports'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 26, 6, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 4,
            children: [
              Row(
                spacing: 10,
                children: [
                  ExcludeSemantics(child: Icon(Icons.groups_outlined, size: 20, color: p.textSecondary)),
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(context.t('security.space.section'), style: AppType.h6.copyWith(color: p.text)),
                    ),
                  ),
                ],
              ),
              Text(context.t('security.space.section.body'), style: AppType.body2.copyWith(color: p.textSecondary)),
            ],
          ),
        ),
        Group(
          children: [
            for (final (i, space) in spaces.indexed)
              GroupRow(
                key: ValueKey('space-report:${space.id}'),
                first: i == 0,
                icon: const Icon(Icons.groups_outlined),
                primary: space.name,
                secondary: context.t('security.space.row'),
                onTap: () => context.go(spaceReportPath(space.id)),
              ),
          ],
        ),
      ],
    );
  }
}

/// A report's name, what it looks for, its severity and how many findings it has.
class _ReportHeader extends StatelessWidget {
  const _ReportHeader({required this.kind, required this.count});

  final String kind;
  final int count;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final b = context.bmc;
    final severity = kind == _servicesReport ? Severity.medium : severityOfKind[kind] ?? Severity.info;
    final tone = switch (severity) {
      Severity.critical => StatusTone.danger,
      Severity.info => StatusTone.accent,
      _ => StatusTone.warning,
    };
    return Padding(
      key: ValueKey('report:$kind'),
      padding: const EdgeInsets.fromLTRB(6, 26, 6, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 4,
        children: [
          Row(
            spacing: 10,
            children: [
              ExcludeSemantics(child: Icon(_reportIcons[kind], size: 20, color: p.textSecondary)),
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(context.t('security.report.$kind'), style: AppType.h6.copyWith(color: p.text)),
                ),
              ),
              StatusTag(label: context.t('security.severity.$severity'), tone: tone),
            ],
          ),
          Text(context.t('security.report.$kind.body'), style: AppType.body2.copyWith(color: p.textSecondary)),
          Text(context.t('security.report.count', {'count': count}), style: AppType.caption.copyWith(color: b.faint)),
        ],
      ),
    );
  }
}

/// The line that says what is known about [finding]: how many times a password leaked, which breach, how weak, and so on.
String findingDetail(BuildContext context, Finding finding) {
  final locale = Localizations.localeOf(context).toLanguageTag();
  final detail = finding.detail;
  switch (finding.kind) {
    case FindingKind.exposed:
      return context.t('security.detail.exposed', {'count': detail['count'] ?? 1});
    case FindingKind.compromisedSite:
      final date = DateTime.tryParse('${detail['breachDate']}T00:00:00Z');
      return context.t('security.detail.compromisedSite', {
        'names': [...?(detail['breaches'] as List<Object?>?)].join(', '),
        'date': date == null ? '${detail['breachDate']}' : DateFormat.yMMMd(locale).format(date),
      });
    case FindingKind.reused:
      return context.t('security.detail.reused', {'others': finding.itemIds.length - 1});
    case FindingKind.weak:
      final score = detail['score'];
      final level = score is int && score >= 0 && score < strengthIds.length ? score : 0;
      return context.t('security.detail.weak', {'strength': context.t(strengthIds[level])});
    case FindingKind.unsecured:
      return unsecuredUris(finding).join(', ');
    case FindingKind.noTwoStep:
      return context.t('security.detail.noTwoStep', {'domain': detail['domain'] ?? ''});
    case FindingKind.old:
      return context.t('security.detail.old', {'days': detail['days'] ?? 0});
    case FindingKind.expired:
    case FindingKind.expiring:
      final date = DateTime.tryParse('${finding.context}T00:00:00Z');
      final type = context.t('security.dated.type.${detail['type']}');
      final shown = date == null ? finding.context : DateFormat.yMMMd(locale).format(date);
      return finding.kind == FindingKind.expired
          ? context.t('security.detail.expired', {'type': type, 'date': shown})
          : context.t('security.detail.expiring', {'type': type, 'date': shown, 'days': detail['days'] ?? 0});
    case FindingKind.historyReused:
      return context.t('security.detail.historyReused', {'count': (detail['with'] as List<Object?>?)?.length ?? 1});
    case FindingKind.passkeyAvailable:
      return context.t('security.detail.passkeyAvailable', {'domain': detail['domain'] ?? ''});
    case FindingKind.missingFields:
      final noPassword = detail['password'] == true;
      final noWebsite = detail['website'] == true;
      return context.t(
        noPassword && noWebsite
            ? 'security.detail.missing.both'
            : noPassword
            ? 'security.detail.missing.password'
            : 'security.detail.missing.website',
      );
    default:
      return '';
  }
}

/// One finding: the login or logins it names as rows that open them, what is known, and what to do.
class _FindingCard extends ConsumerWidget {
  const _FindingCard({super.key, required this.finding, required this.logins, required this.datedItems, required this.listingOf});

  final Finding finding;
  final Map<String, Login> logins;

  /// The cards, identities and keys of the vault by id, which the `expired` and `expiring` findings name.
  final Map<String, VaultEntry<Object?>> datedItems;

  /// How the Vault tab lists a login: its tag and its line.
  final LoginListing Function(Login login) listingOf;

  Widget? _tagOf(LoginListing listing) =>
      listing.tag == null || listing.tone == null ? null : StatusTag(label: listing.tag!, tone: listing.tone!);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dated = isDatedFinding(finding);
    final members = [for (final id in finding.itemIds) ?(dated ? null : logins[id])];
    final items = [for (final id in finding.itemIds) ?(dated ? datedItems[id] : null)];
    if (members.isEmpty && items.isEmpty) return const SizedBox.shrink();
    final detail = findingDetail(context, finding);
    final docs = finding.kind == FindingKind.noTwoStep ? twoStepDocumentation(finding) : null;
    // One pair for each login of the finding that has a public host, once each: logins of a group often share a site
    final links = <PasswordLinks>[];
    if (passwordFindingKinds.contains(finding.kind)) {
      for (final login in members) {
        final found = passwordLinksOf(login);
        if (found != null && !links.any((link) => link.host == found.host)) links.add(found);
      }
    }
    final hidden = ref.watch(hiddenPasswordsProvider);
    final canSwitch = finding.kind == FindingKind.unsecured && members.any(hidden.canEdit);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: GroupCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (i, login) in members.indexed)
              GroupRow(
                key: ValueKey('finding-row:${finding.id}:${login.id}'),
                first: i == 0,
                icon: Icon(VaultItemKind.login.icon),
                primary: login.name,
                // A reuse group's rows name the login; the group's line is under them
                secondary: finding.kind == FindingKind.reused || detail.isEmpty ? login.username : detail,
                tag: _tagOf(listingOf(login)),
                onTap: () => unawaited(showLoginSheet(context, login)),
              ),
            for (final (i, item) in items.indexed)
              GroupRow(
                key: ValueKey('finding-row:${finding.id}:${item.id}'),
                first: i == 0,
                icon: Icon(datedKindOf(item).icon),
                primary: entryNameOf(item),
                secondary: detail,
                onTap: () => unawaited(openDatedItem(context, item)),
              ),
            if (finding.kind == FindingKind.reused)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                child: Text(detail, style: AppType.body2.copyWith(color: context.palette.textSecondary)),
              ),
            if (links.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
                child: Wrap(
                  spacing: 4,
                  children: [
                    for (final link in links) ...[
                      TextButton.icon(
                        key: ValueKey('change-password:${finding.id}:${link.host}'),
                        onPressed: () => unawaited(openPasswordLink(context, ref, link.change)),
                        icon: const Icon(Icons.lock_reset_rounded, size: 18),
                        label: Text(
                          links.length == 1
                              ? context.t('security.action.changeOnSite')
                              : context.t('security.action.changeOn', {'host': link.host}),
                        ),
                      ),
                      TextButton.icon(
                        key: ValueKey('open-site:${finding.id}:${link.host}'),
                        onPressed: () => unawaited(openPasswordLink(context, ref, link.site)),
                        icon: const Icon(Icons.open_in_new_rounded, size: 18),
                        label: Text(
                          links.length == 1
                              ? context.t('security.action.openSite')
                              : context.t('security.action.openOn', {'host': link.host}),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 8, 6),
              child: Wrap(
                spacing: 4,
                children: [
                  TextButton(
                    key: ValueKey('dismiss:${finding.id}'),
                    onPressed: () => unawaited(dismissFinding(context, finding)),
                    child: Text(context.t('security.action.dismiss')),
                  ),
                  if (canSwitch)
                    TextButton(
                      key: ValueKey('https:${finding.id}'),
                      onPressed: () => unawaited(switchToHttps(context, finding)),
                      child: Text(context.t('security.action.https')),
                    ),
                  if (docs != null)
                    TextButton(
                      key: ValueKey('docs:${finding.id}'),
                      onPressed: () => unawaited(openTwoStepDocumentation(context, ref, finding)),
                      child: Text(context.t('security.action.docs')),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The kind of a card, identity or key a finding names.
VaultItemKind datedKindOf(VaultEntry<Object?> item) => switch (item) {
  PaymentCard() => VaultItemKind.card,
  Identity() => VaultItemKind.identity,
  _ => VaultItemKind.key,
};

/// The name of a card, identity or key.
String entryNameOf(VaultEntry<Object?> item) => switch (item) {
  PaymentCard(:final name) => name,
  Identity(:final name) => name,
  VaultKey(:final name) => name,
  _ => '',
};

/// Opens the sheet of a card, identity or key a finding names.
Future<void> openDatedItem(BuildContext context, VaultEntry<Object?> item) => switch (item) {
  PaymentCard() => showCardSheet(context, item),
  Identity() => showIdentitySheet(context, item),
  VaultKey() => showKeySheet(context, item),
  _ => Future.value(),
};

/// What the page says about the exposed-password check when it isn't running: off, held back by offline mode, declined on this
/// phone, or running with some passwords it couldn't ask about.
class _ExposedNotice extends ConsumerWidget {
  const _ExposedNotice({required this.check, required this.failed});

  final ExposedCheck check;
  final int failed;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notice = switch (check) {
      ExposedCheck.off => AppAlert(
        key: const ValueKey('exposed-off'),
        severity: AlertSeverity.info,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(context.t('security.exposed.off')),
            TextButton(onPressed: () => unawaited(turnOnExposedCheck(context, ref)), child: Text(context.t('security.exposed.turnOn'))),
          ],
        ),
      ),
      ExposedCheck.offline => OfflineAlert(context.t('security.exposed.offline')),
      ExposedCheck.declined => AppAlert(
        key: const ValueKey('exposed-declined'),
        severity: AlertSeverity.info,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(context.t('security.exposed.declined')),
            // What is sent, and to whom, is said before "Turn on here", as the banner and the turn-on dialog do
            Text(context.t('leakCheck.option.hint')),
            TextButton(onPressed: () => ref.read(deviceLeakAnswerProvider).confirm(), child: Text(context.t('security.confirm.turnOn'))),
          ],
        ),
      ),
      ExposedCheck.on when failed > 0 => AppAlert(severity: AlertSeverity.warning, child: Text(context.t('security.exposed.failed'))),
      _ => null,
    };
    return notice == null ? const SizedBox.shrink() : Padding(padding: const EdgeInsets.only(bottom: 12), child: notice);
  }
}

/// The question a device asks when the exposed-password check was turned on for the account elsewhere: "Turn on here" lets this
/// phone start asking Pwned Passwords, "Not on this device" records a decline here and leaves the check on for the other devices.
/// Nothing is sent from this phone until the first is chosen. Shown on the hub and on Settings while the question is open.
class LeakConfirmBanner extends ConsumerWidget {
  const LeakConfirmBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(exposedCheckProvider) != ExposedCheck.needsConfirmation) return const SizedBox.shrink();
    final answer = ref.read(deviceLeakAnswerProvider);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: AppAlert(
        key: const ValueKey('leak-confirm'),
        severity: AlertSeverity.warning,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 4,
          children: [
            Semantics(
              header: true,
              child: Text(context.t('security.confirm.title'), style: AppType.body2.copyWith(fontWeight: FontWeight.w600)),
            ),
            Text(context.t('security.confirm.body')),
            Text(context.t('leakCheck.option.hint')),
            Wrap(
              spacing: 8,
              children: [
                TextButton(
                  key: const ValueKey('leak-confirm-on'),
                  onPressed: () => answer.confirm(),
                  child: Text(context.t('security.confirm.turnOn')),
                ),
                TextButton(
                  key: const ValueKey('leak-confirm-off'),
                  onPressed: () => answer.decline(),
                  child: Text(context.t('security.confirm.decline')),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Turns the exposed-password check on after saying what is sent and to whom, as the screens that take a master password do.
Future<void> turnOnExposedCheck(BuildContext context, WidgetRef ref) async {
  final confirmed = await showConfirmDialog(
    context,
    icon: const Icon(Icons.gpp_maybe_outlined),
    title: context.t('security.exposed.turnOn.title'),
    body: Text(context.t('leakCheck.option.hint')),
    confirmLabel: context.t('security.exposed.turnOn'),
    cancelLabel: context.t('logins.cancel'),
    danger: false,
  );
  // The dialog may have outlived the screen that asked: its `ref` is gone with it
  if (confirmed && context.mounted) await setLeakCheck(ref, true);
}

/// The attributions the data's licences ask for, each a link.
class _Credits extends ConsumerWidget {
  const _Credits();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final b = context.bmc;
    Widget credit(String id, String url) => Align(
      alignment: AlignmentDirectional.centerStart,
      child: Semantics(
        link: true,
        child: InkWell(
          onTap: () => unawaited(ref.read(linkOpenerProvider).open(context, Uri.parse(url))),
          borderRadius: BorderRadius.circular(6),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 6,
              children: [
                Flexible(
                  child: Text(
                    context.t(id),
                    style: AppType.caption.copyWith(color: b.faint, decoration: TextDecoration.underline, decorationColor: b.faint),
                  ),
                ),
                ExcludeSemantics(child: Icon(Icons.open_in_new_rounded, size: 13, color: b.faint)),
              ],
            ),
          ),
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [credit('security.credit.hibp', hibpSite), credit('security.credit.twoFactor', 'https://2fa.directory')],
    );
  }
}

/// The reports [SecurityEntryRow] names, worst first, with the words for each.
const _entryWorst = [
  (FindingKind.exposed, 'security.entry.leaked'),
  (FindingKind.reused, 'security.entry.reused'),
  (FindingKind.weak, 'security.entry.weak'),
];

/// The Security row of the Vault tab: what needs a look, and the hub it opens. With findings it turns amber and names the two
/// worst kinds, with how many logins each touches ("1 leaked, 3 reused"); with findings of other kinds alone it counts them.
class SecurityEntryRow extends ConsumerWidget {
  const SecurityEntryRow({super.key, this.first = true});

  final bool first;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final findings = ref.watch(securityReportProvider.select((result) => result?.findings)) ?? const <Finding>[];
    final count = findings.length + ref.watch(breachFindingsProvider.select((breaches) => breaches.alerts.length));
    final logins = {for (final login in ref.watch(vaultControllerProvider.select((state) => state.logins))) login.id};
    // Each login once a kind, however many findings of the kind it is in
    int loginsWith(String kind) => {
      for (final finding in findings)
        if (finding.kind == kind) ...finding.itemIds.where(logins.contains),
    }.length;
    final worst = [
      for (final (kind, message) in _entryWorst)
        if (loginsWith(kind) case final touched when touched > 0) context.t(message, {'count': touched}),
    ].take(2).join(', ');
    return GroupRow(
      first: first,
      icon: const Icon(Icons.health_and_safety_outlined),
      primary: context.t('security.title'),
      secondary: count == 0
          ? context.t('security.entry.none')
          : worst.isEmpty
          ? context.t('security.entry.some', {'count': count})
          : worst,
      warning: count > 0,
      onTap: () => context.go(securityPath),
    );
  }
}
