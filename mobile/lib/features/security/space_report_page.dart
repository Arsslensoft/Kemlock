// The report of one space (docs/security-reports.md, section 13): the engine's findings over the items the person manages, grouped by
// website with the critical ones first. A space's Owner or Admin marks a website critical with a star; the list is kept sealed under
// the space key (`SpaceReportsSource.editReportMeta`), so every manager sees the same one and the server reads none of it. A finding on a
// login offers "Ask editors to change the password", which the editors see as a banner on the login while the request stands.
//
// Only a manager of the space has this page. Offline mode stops what needs the server (the list of critical sites, the requests) and
// leaves the report, which is worked out on the phone.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:kemlock_core/features/reports/report_types.dart';
import 'package:kemlock_core/features/reports/space_report.dart' show SiteReport;
import 'package:kemlock_core/features/reports/space_report_access.dart' show isSpaceAdmin;
import 'package:kemlock_core/features/spaces/space_report_store.dart';
import 'package:kemlock_core/features/sync/kemlock/km_space_reports_api.dart' show KmSpaceHomeOnly;
import 'package:kemlock_core/models/space_report_meta.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/shell_page.dart';
import '../../core/providers.dart';
import '../../i18n/messages.dart';
import '../../models/login.dart';
import '../../models/vault_entry.dart';
import '../../platform/network.dart' show offlineProvider;
import '../../ui/ui.dart';
import '../../vault/vault_controller.dart';
import '../logins/login_sheet.dart';
import '../settings/offline_alert.dart';
import '../spaces/space_overview.dart' show shortId;
import '../sync/kemlock/km_api.dart' show KmError;
import '../sync/sync_store.dart' show syncProvider;
import '../vault/vault_items.dart' show VaultItemKind;
import 'change_password_request_widgets.dart';
import 'change_password_requests.dart';
import 'security_actions.dart' show passwordFindingKinds;
import 'security_page.dart' show datedKindOf, entryNameOf, findingDetail, openDatedItem, securityPath;
import 'security_score.dart';
import 'space_reports.dart';

/// The logins, cards, identities and keys of the report, by id, as the open vault holds them.
typedef _Items = ({Map<String, Login> logins, Map<String, VaultEntry<Object?>> dated});

/// The space's report page, opened from the Security hub and from the space's sheet.
class SpaceReportPage extends ConsumerStatefulWidget {
  const SpaceReportPage({super.key, required this.space});

  /// The space's UUID.
  final String space;

  @override
  ConsumerState<SpaceReportPage> createState() => _SpaceReportPageState();
}

class _SpaceReportPageState extends ConsumerState<SpaceReportPage> {
  /// The critical sites as the server has them, once read.
  SpaceReportMeta? _meta;
  var _reading = false;

  /// The id of the message about the last read or save that didn't work, or null.
  String? _problem;

  /// The name of the space's home server, when the server said this space's report data is kept there.
  String? _homeServer;

  /// Whether the list is under a key that was replaced and nobody can open it any more, so only a reset brings it back.
  var _resettable = false;
  var _resetting = false;

  /// The websites whose star is being saved.
  final _saving = <String>{};

  @override
  void initState() {
    super.initState();
    unawaited(_read(first: true));
    // The settings and the requests wait while offline mode is on, and are read once it is turned off
    ref.listenManual(offlineProvider, (_, offline) {
      if (!offline) unawaited(_read());
    });
    // A space this phone hasn't read and compared yet is read once it has: until then the page asks the server nothing
    ref.listenManual(reportableSpacesProvider, (_, _) {
      if (_meta == null && !_reading) unawaited(_read());
    });
  }

  /// Whether the account runs a report for this space, by a chain this phone verified and compared.
  bool get _reportable => ref.read(reportableSpacesProvider).any((space) => space.id == widget.space);

  Future<void> _read({bool first = false, String? note}) async {
    final source = ref.read(spaceReportsSourceProvider);
    // Reading the settings opens the space key, which only a manager of a space this phone compared has any use for
    if (source == null || ref.read(offlineProvider) || !_reportable) return;
    unawaited(ref.read(changePasswordRequestsProvider.notifier).refresh(widget.space));
    // The first read starts in initState, where the state can't be set
    if (first) {
      _reading = true;
    } else {
      setState(() => _reading = true);
    }
    String? problem;
    SpaceReportMeta? meta;
    try {
      meta = (await source.readReportMeta(widget.space)).meta;
    } catch (e) {
      problem = _problemOf(e, failed: 'security.space.critical.loadFailed');
    }
    if (!mounted) return;
    setState(() {
      _reading = false;
      _meta = meta ?? _meta;
      _problem = problem ?? note;
    });
  }

  /// The message that says why a call to the server didn't work. It also takes down what the page must know of it: that the list can
  /// only be reset, and which server keeps the data.
  String _problemOf(Object error, {required String failed}) {
    _homeServer = null;
    _resettable = false;
    if (error is SpaceReportKeyMissing) {
      _resettable = error.canReset;
      return error.canReset ? 'security.space.critical.reset.about' : 'security.space.critical.keyMissing';
    }
    if (error is KmSpaceHomeOnly) {
      _homeServer = error.homeServer;
      return error.homeServer == null ? 'security.space.homeOnly' : 'security.space.homeOnly.named';
    }
    if (error is KmError && error.status == 403) return 'security.space.critical.forbidden';
    return failed;
  }

  /// Empties the list of critical websites, after the person is told that the old one can't be read, when it is under a key that was
  /// replaced (`resetSpaceReportMeta`).
  Future<void> _reset() async {
    final source = ref.read(spaceReportsSourceProvider);
    if (source == null || ref.read(offlineProvider)) return;
    final confirmed = await showConfirmDialog(
      context,
      icon: const Icon(Icons.restart_alt_rounded),
      title: context.t('security.space.critical.reset.title'),
      body: Text(context.t('security.space.critical.reset.body')),
      confirmLabel: context.t('security.space.critical.reset.confirm'),
      cancelLabel: context.t('logins.cancel'),
    );
    if (!confirmed || !mounted) return;
    setState(() {
      _resetting = true;
      _problem = null;
    });
    String? problem;
    SpaceReportMeta? meta;
    var again = false;
    try {
      switch (await source.resetReportMeta(widget.space)) {
        case SpaceReportMetaWritten(meta: final written):
          meta = written;
          _resettable = false;
        case SpaceReportMetaUnchanged(meta: final kept):
          meta = kept;
          _resettable = false;
        case SpaceReportMetaNotResettable():
          // Another manager reset or resealed it meanwhile, or it can be read after all: what the server holds is read again
          problem = 'security.space.critical.reset.notResettable';
          _resettable = false;
          again = true;
        case SpaceReportMetaKeysMoved():
          problem = 'security.space.critical.moved';
        case SpaceReportMetaKeysPending():
          problem = 'security.space.critical.pending';
        case SpaceReportMetaContended():
          problem = 'security.space.critical.contended';
      }
    } catch (e) {
      problem = _problemOf(e, failed: 'security.space.critical.failed');
    }
    if (!mounted) return;
    setState(() {
      _resetting = false;
      _meta = meta ?? _meta;
      _problem = problem;
    });
    if (again) unawaited(_read(note: problem));
  }

  /// Marks or unmarks [domain] as critical. The change is a function of the list as the server has it, so two managers who change
  /// it together both keep their change (`editSpaceReportMeta` reads again and retries).
  Future<void> _mark(String domain, {required bool critical}) async {
    final source = ref.read(spaceReportsSourceProvider);
    if (source == null || ref.read(offlineProvider)) return;
    final now = ref.read(clockProvider)().millisecondsSinceEpoch;
    setState(() {
      _saving.add(domain);
      _problem = null;
    });
    String? problem;
    SpaceReportMeta? meta;
    try {
      final outcome = await source.editReportMeta(
        widget.space,
        (current) => critical ? current.withSite(domain, now: now) : current.withoutSite(domain, now: now),
      );
      switch (outcome) {
        case SpaceReportMetaWritten(meta: final written):
          meta = written;
        case SpaceReportMetaUnchanged(meta: final kept):
          meta = kept;
        case SpaceReportMetaKeysMoved():
          problem = 'security.space.critical.moved';
        case SpaceReportMetaKeysPending():
          problem = 'security.space.critical.pending';
        case SpaceReportMetaContended():
          problem = 'security.space.critical.contended';
        // Only a reset answers this; an edit never does
        case SpaceReportMetaNotResettable():
          problem = 'security.space.critical.failed';
      }
    } catch (e) {
      problem = _problemOf(e, failed: 'security.space.critical.failed');
    }
    if (!mounted) return;
    setState(() {
      _saving.remove(domain);
      _meta = meta ?? _meta;
      _problem = problem;
    });
  }

  Widget _finding(
    BuildContext context,
    Finding finding,
    SiteReport site,
    _Items base, {
    required ChangeRequests requests,
    required bool offline,
  }) {
    final p = context.palette;
    final ids = [
      for (final id in finding.itemIds)
        if (site.itemIds.contains(id)) id,
    ];
    final logins = [for (final id in ids) ?base.logins[id]];
    final items = [for (final id in ids) ?base.dated[id]];
    if (logins.isEmpty && items.isEmpty) return const SizedBox.shrink();
    final detail = findingDetail(context, finding);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: GroupCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Text(
                context.t('security.report.${finding.kind}'),
                style: AppType.body2.copyWith(color: p.text, fontWeight: FontWeight.w600),
              ),
            ),
            for (final (i, login) in logins.indexed) _loginRow(context, finding, login, i, detail, requests: requests, offline: offline),
            for (final (i, item) in items.indexed)
              GroupRow(
                key: ValueKey('space-finding-row:${finding.id}:${item.id}'),
                first: i == 0 && logins.isEmpty,
                icon: Icon(datedKindOf(item).icon),
                primary: entryNameOf(item),
                secondary: detail,
                onTap: () => unawaited(openDatedItem(context, item)),
              ),
            if (finding.kind == FindingKind.reused && detail.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                child: Text(detail, style: AppType.body2.copyWith(color: p.textSecondary)),
              ),
          ],
        ),
      ),
    );
  }

  Widget _loginRow(
    BuildContext context,
    Finding finding,
    Login login,
    int index,
    String detail, {
    required ChangeRequests requests,
    required bool offline,
  }) {
    final asked = requests.of(login) != null;
    final askable = passwordFindingKinds.contains(finding.kind) && !asked;
    return GroupRow(
      key: ValueKey('space-finding-row:${finding.id}:${login.id}'),
      first: index == 0,
      icon: Icon(VaultItemKind.login.icon),
      primary: login.name,
      secondary: finding.kind == FindingKind.reused || detail.isEmpty ? login.username : detail,
      tag: asked ? StatusTag(label: context.t('security.space.request.requested'), tone: StatusTone.warning) : null,
      control: askable
          ? IconButton(
              key: ValueKey('ask-change:${login.id}'),
              tooltip: context.t('security.space.request.action'),
              icon: const Icon(Icons.lock_reset_rounded, size: 20),
              onPressed: offline ? null : () => unawaited(askPasswordChange(context, login)),
            )
          : null,
      onTap: () => unawaited(showLoginSheet(context, login)),
    );
  }

  Widget _site(
    BuildContext context,
    SiteReport site,
    _Items base, {
    required bool mayMark,
    required ChangeRequests requests,
    required bool offline,
  }) {
    final p = context.palette;
    final named = site.domain.isNotEmpty;
    final severity = site.severity;
    final tone = switch (severity) {
      Severity.critical => StatusTone.danger,
      Severity.info => StatusTone.accent,
      _ => StatusTone.warning,
    };
    final saving = _saving.contains(site.domain);
    return Column(
      key: ValueKey('space-site:${site.domain}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 22, 0, 8),
          child: Row(
            spacing: 10,
            children: [
              ExcludeSemantics(child: Icon(named ? Icons.public_rounded : Icons.inventory_2_outlined, size: 20, color: p.textSecondary)),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Semantics(
                      header: true,
                      child: Text(named ? site.domain : context.t('security.space.site.none'), style: AppType.h6.copyWith(color: p.text)),
                    ),
                    Text(
                      site.findings.isEmpty
                          ? context.t('security.space.site.clean')
                          : context.t('security.report.count', {'count': site.findings.length}),
                      style: AppType.caption.copyWith(color: context.bmc.faint),
                    ),
                  ],
                ),
              ),
              if (site.findings.isNotEmpty) StatusTag(label: context.t('security.severity.$severity'), tone: tone),
              if (named && site.critical && !mayMark) StatusTag(label: context.t('security.space.site.critical'), tone: StatusTone.accent),
              if (named && mayMark)
                saving
                    ? const Padding(
                        padding: EdgeInsets.all(12),
                        child: SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                      )
                    : IconButton(
                        key: ValueKey('critical:${site.domain}'),
                        tooltip: context.t(site.critical ? 'security.space.critical.unmark' : 'security.space.critical.mark'),
                        isSelected: site.critical,
                        icon: const Icon(Icons.star_border_rounded),
                        selectedIcon: Icon(Icons.star_rounded, color: p.warning),
                        onPressed: () => unawaited(_mark(site.domain, critical: !site.critical)),
                      ),
            ],
          ),
        ),
        for (final finding in site.findings) _finding(context, finding, site, base, requests: requests, offline: offline),
      ],
    );
  }

  /// The notice for a list that can't be opened any more, with the last refusal of a reset when there was one: an Owner or Admin may
  /// reset the list, the other managers ask one to.
  Widget _resetNotice(BuildContext context, {required bool mayReset}) {
    final about = _problem == 'security.space.critical.reset.about';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(context.t(about && !mayReset ? 'security.space.critical.reset.askAdmin' : _problem!)),
        if (mayReset)
          TextButton(
            key: const ValueKey('space-report-reset'),
            onPressed: _resetting ? null : () => unawaited(_reset()),
            child: Text(context.t('security.space.critical.reset')),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final space = widget.space;
    final target = ref.watch(reportableSpacesProvider.select((spaces) => spaces.where((entry) => entry.id == space).firstOrNull));
    final critical = _meta?.criticalSites ?? const <String>[];
    final view = ref.watch(spaceReportProvider(spaceReportKey(space, critical)));
    // The report names items by id: they are taken from the open vault here, for as long as the page is
    final held = ref.watch(vaultControllerProvider.select((state) => (state.logins, state.cards, state.identities, state.keys)));
    final base = view == null
        ? null
        : (
            logins: {
              for (final login in held.$1)
                if (view.loginIds.contains(login.id)) login.id: login,
            },
            dated: {
              for (final item in <VaultEntry<Object?>>[...held.$2, ...held.$3, ...held.$4])
                if (view.datedIds.contains(item.id)) item.id: item,
            },
          );
    final offline = ref.watch(offlineProvider);
    final source = ref.watch(spaceReportsSourceProvider);
    final requests = ref.watch(changePasswordRequestsProvider);
    final report = view?.report;
    // Only an Owner or Admin may write the list; the other managers read it
    final isAdmin = target != null && isSpaceAdmin(target.chain, target.account);
    final mayMark = isAdmin && !offline && source != null && _meta != null;
    final mayReset = isAdmin && !offline && source != null;

    // The sites with findings, and the critical ones that have none (they are in the list, and could be taken off it)
    final sites = <SiteReport>[];
    if (report != null) {
      final listed = {for (final site in report.bySite) site.domain};
      final clean = [
        for (final domain in critical)
          if (!listed.contains(domain)) SiteReport(domain: domain, critical: true, findings: const [], itemIds: const []),
      ];
      final firstPlain = report.bySite.indexWhere((site) => !site.critical);
      sites.addAll(
        firstPlain < 0
            ? [...report.bySite, ...clean]
            : [...report.bySite.sublist(0, firstPlain), ...clean, ...report.bySite.sublist(firstPlain)],
      );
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
                onPressed: () => context.go(securityPath),
              ),
            ),
            PageTitle(
              title: target?.name ?? ref.watch(syncProvider.select((sync) => sync.spaceNames.spaces[space])) ?? shortId(space),
              subtitle: context.t('security.space.subtitle'),
            ),
            const SizedBox(height: 16),
            if (target == null)
              EmptyState(
                key: const ValueKey('space-report-unavailable'),
                icon: const Icon(Icons.shield_outlined),
                title: context.t('security.space.unavailable'),
              )
            else ...[
              if (offline) Padding(padding: const EdgeInsets.only(bottom: 12), child: OfflineAlert(context.t('security.space.offline'))),
              if (_problem != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: AppAlert(
                    key: const ValueKey('space-report-problem'),
                    severity: _problem!.startsWith('security.space.homeOnly') ? AlertSeverity.info : AlertSeverity.error,
                    child: _resettable
                        ? _resetNotice(context, mayReset: mayReset)
                        : Text(context.t(_problem!, {'server': _homeServer ?? ''})),
                  ),
                ),
              if (view != null && view.hiddenLogins > 0)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: AppAlert(
                    key: const ValueKey('space-report-hidden'),
                    severity: AlertSeverity.info,
                    child: Text(context.t('security.space.hidden', {'count': view.hiddenLogins})),
                  ),
                ),
              if (report == null)
                Text(context.t('security.checking'), style: AppType.body1.copyWith(color: p.text))
              else ...[
                Padding(
                  key: const ValueKey('space-report-score'),
                  padding: const EdgeInsets.only(bottom: 16),
                  child: SecurityScoreRing(score: report.score),
                ),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    report.bySite.isEmpty
                        ? context.t('security.summary.good')
                        : context.t('security.space.summary', {'count': report.bySite.length}),
                    style: AppType.body1.copyWith(color: report.bySite.isEmpty ? context.bmc.accentText : p.text),
                  ),
                ),
                if (_reading) const Padding(padding: EdgeInsets.only(top: 8), child: LinearProgressIndicator()),
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(context.t('security.space.critical.about'), style: AppType.caption.copyWith(color: context.bmc.faint)),
                ),
                if (sites.isEmpty && view!.loginIds.isEmpty && view.datedIds.isEmpty)
                  EmptyState(icon: const Icon(Icons.shield_outlined), title: context.t('security.space.noItems'))
                else if (sites.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: AppAlert(severity: AlertSeverity.success, child: Text(context.t('security.empty'))),
                  ),
                for (final site in sites) _site(context, site, base!, mayMark: mayMark, requests: requests, offline: offline),
              ],
            ],
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }
}
