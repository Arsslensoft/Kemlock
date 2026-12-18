import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/security/space_reports.dart' show spaceReportKey, spaceReportProvider;
import 'package:kemlock/features/spaces/space_policies_provider.dart';
import 'package:kemlock/features/spaces/space_reports_source.dart' show offersSpaceReport, spaceReportPath;
import 'package:kemlock/features/spaces/space_types.dart';
import 'package:kemlock/models/payment_card.dart';
import 'package:kemlock/models/website_rule.dart';
import 'package:kemlock/platform/network.dart' show offlineProvider;
import 'package:kemlock/router.dart';
import 'package:kemlock_core/features/spaces/space_report_store.dart';
import 'package:kemlock_core/features/sync/kemlock/km_api.dart' show KmError, KmProblem;
import 'package:kemlock_core/features/sync/kemlock/km_space_reports_api.dart' show KmSpaceHomeOnly;
import 'package:kemlock_core/models/space_report_meta.dart';
import 'package:material_ui/material_ui.dart';

import '../../flows/flow_kit.dart' show tapOn;
import '../../helpers/test_app.dart';
import 'space_report_kit.dart';

const _shared = 'kT9#vq2L-wPz8!mR4x';

Finder _site(String domain) => find.byKey(ValueKey('space-site:$domain'));

Finder _star(String domain) => find.byKey(ValueKey('critical:$domain'));

/// The page's text of the message [id], which is an alert on the page.
Finder _said(String id) => find.text(t(id));

// docs/security-reports.md, section 13.1 to 12.4 and plan 20: the report of a space, for its managers
void main() {
  /// Two logins of the space that share a strong password, on two sites.
  final reused = [spaceLogin('l1', 'larkspur.example', password: _shared), spaceLogin('l2', 'riverbank.example', password: _shared)];
  final inEveryone = {'l1': everyone, 'l2': everyone};

  /// Two weak logins, each on a site of its own: "zeta" is listed after "alpha" until it is marked critical.
  final weak = [spaceLogin('l1', 'zeta.example'), spaceLogin('l2', 'alpha.example')];

  group('who sees the report', () {
    testWidgets('a member who edits the space has no report: the hub lists none and the page says it is for managers', (tester) async {
      final app = await openSpaceApp(
        tester,
        chain: chainOf(grants: {everyone: CollectionPermission.edit}),
        logins: reused,
        collections: inEveryone,
        reports: FakeSpaceReports(),
      );

      expect(find.byKey(const ValueKey('space-reports')), findsNothing);

      app.container.read(routerProvider).go(spaceReportPath(space));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('space-report-unavailable')), findsOneWidget);
      expect(_said('security.space.unavailable'), findsOneWidget);
      expect(_site('larkspur.example'), findsNothing);
    });

    testWidgets('a space whose chain this phone did not compare is asked nothing, and is read once it is compared', (tester) async {
      final reports = FakeSpaceReports();
      final chain = chainOf(role: SpaceRole.admin);
      final app = await openSpaceApp(
        tester,
        chain: chain,
        logins: reused,
        collections: inEveryone,
        reports: reports,
        route: spaceReportPath(space),
        compared: false,
      );

      expect(find.byKey(const ValueKey('space-report-unavailable')), findsOneWidget);
      expect(reports.calls, isEmpty, reason: 'no request, and no space key opened for the settings');

      app.container.read(spacePoliciesProvider.notifier).report(space, bob.id, chain.state);
      await tester.pumpAndSettle();

      expect(reports.calls, contains('read'));
      expect(find.byKey(const ValueKey('space-report-score')), findsOneWidget);
    });

    test('the space sheet offers its report to a manager of a compared chain only', () {
      final admin = chainOf(role: SpaceRole.admin).state;
      final editor = chainOf(grants: {everyone: CollectionPermission.edit}).state;

      expect(offersSpaceReport(admin, bob.id, compared: true), isTrue);
      expect(offersSpaceReport(admin, bob.id, compared: false), isFalse);
      expect(offersSpaceReport(editor, bob.id, compared: true), isFalse);
    });

    testWidgets('a member who only views the space has none either', (tester) async {
      await openSpaceApp(
        tester,
        chain: chainOf(grants: {everyone: CollectionPermission.view}),
        logins: reused,
        collections: inEveryone,
        reports: FakeSpaceReports(),
        route: spaceReportPath(space),
      );

      expect(find.byKey(const ValueKey('space-report-unavailable')), findsOneWidget);
      expect(find.byKey(const ValueKey('space-report-score')), findsNothing);
    });

    testWidgets('an Admin finds the space on the hub, opens it, and sees the findings by website with the score', (tester) async {
      await openSpaceApp(
        tester,
        chain: chainOf(role: SpaceRole.admin),
        logins: reused,
        collections: inEveryone,
        reports: FakeSpaceReports(),
      );

      expect(find.byKey(const ValueKey('space-reports')), findsOneWidget);
      expect(find.text('Example Co'), findsOneWidget);
      await tapOn(tester, find.byKey(ValueKey('space-report:$space')));

      expect(find.byKey(const ValueKey('space-report-score')), findsOneWidget);
      expect(find.byKey(const ValueKey('security-score-value')), findsOneWidget);
      // The finding of the two logins is in the group of each site, and each lists its own login
      expect(_site('larkspur.example'), findsOneWidget);
      expect(_site('riverbank.example'), findsOneWidget);
      Finder row(String site, String login) =>
          find.descendant(of: _site(site), matching: find.byKey(ValueKey('space-finding-row:reused:l1,l2:$login')));
      expect(row('larkspur.example', 'l1'), findsOneWidget);
      expect(row('larkspur.example', 'l2'), findsNothing);
      expect(row('riverbank.example', 'l2'), findsOneWidget);
      expect(row('riverbank.example', 'l1'), findsNothing);
    });

    testWidgets('a member who manages one collection sees its items only, and may not mark a site critical', (tester) async {
      final reports = FakeSpaceReports()..meta = SpaceReportMeta(criticalSites: ['zeta.example']);
      reports.revision = 1;
      await openSpaceApp(
        tester,
        chain: chainOf(grants: {finance: CollectionPermission.manage, everyone: CollectionPermission.view}),
        logins: weak,
        collections: {'l1': finance, 'l2': everyone},
        reports: reports,
        route: spaceReportPath(space),
      );

      expect(_site('zeta.example'), findsOneWidget);
      expect(_site('alpha.example'), findsNothing, reason: 'the login of the collection they only view is not theirs to manage');
      // They read the critical list, but only an Owner or Admin writes it
      final tag = find.text(t('security.space.site.critical').toUpperCase());
      expect(find.descendant(of: _site('zeta.example'), matching: tag), findsOneWidget);
      expect(_star('zeta.example'), findsNothing);
    });
  });

  group('passwords the grants hide', () {
    testWidgets('are left out of the password checks, and the site checks still apply', (tester) async {
      final logins = [
        ...reused,
        spaceLogin('l3', 'intranet.example', password: 'Hq4#wZ9-rLm2!vT8x', uris: const [WebsiteRule('http://intranet.example/login')]),
      ];
      await openSpaceApp(
        tester,
        chain: chainOf(role: SpaceRole.admin, grants: {everyone: CollectionPermission.viewHidePasswords}),
        logins: logins,
        collections: {...inEveryone, 'l3': everyone},
        reports: FakeSpaceReports(),
        route: spaceReportPath(space),
      );

      expect(find.byKey(const ValueKey('space-report-hidden')), findsOneWidget);
      // The two logins share a password, which this Admin can't read: no reuse is reported
      expect(find.text(t('security.report.reused')), findsNothing);
      // An http:// address is no secret
      expect(find.text(t('security.report.unsecured')), findsOneWidget);
      expect(_site('intranet.example'), findsOneWidget);
    });

    for (final (held, count) in [(reused, 2), (reused.take(1).toList(), 1)]) {
      testWidgets('are counted in the notice, in the words of the count: $count', (tester) async {
        await openSpaceApp(
          tester,
          chain: chainOf(role: SpaceRole.admin, grants: {everyone: CollectionPermission.viewHidePasswords}),
          logins: held,
          collections: inEveryone,
          reports: FakeSpaceReports(),
          route: spaceReportPath(space),
        );

        expect(find.text(t('security.space.hidden', {'count': count})), findsOneWidget);
      });
    }

    testWidgets('are not claimed when the collection that hides them holds a card and no login', (tester) async {
      final card = PaymentCard(id: 'c1', name: 'Old Visa', expMonth: 1, expYear: 2026, addedAt: 1792141200000, spaceId: space);
      await openSpaceApp(
        tester,
        chain: chainOf(
          role: SpaceRole.admin,
          grants: {everyone: CollectionPermission.viewHidePasswords, finance: CollectionPermission.edit},
        ),
        logins: [spaceLogin('l3', 'blog.example')],
        cards: [card],
        collections: {'c1': everyone, 'l3': finance},
        reports: FakeSpaceReports(),
        route: spaceReportPath(space),
      );

      expect(_site(''), findsOneWidget, reason: 'the expired card is in the report, with no website');
      expect(find.byKey(const ValueKey('space-report-hidden')), findsNothing);
    });

    testWidgets('are checked when no grant hides them, and no notice says otherwise', (tester) async {
      await openSpaceApp(
        tester,
        chain: chainOf(role: SpaceRole.admin),
        logins: reused,
        collections: inEveryone,
        reports: FakeSpaceReports(),
        route: spaceReportPath(space),
      );

      expect(find.byKey(const ValueKey('space-report-hidden')), findsNothing);
      expect(find.text(t('security.report.reused')), findsNWidgets(2), reason: 'once in the group of each site');
    });
  });

  group('critical websites', () {
    double top(WidgetTester tester, String domain) => tester.getTopLeft(_site(domain)).dy;

    testWidgets('an Owner or Admin marks a site, which moves up, and takes it off again', (tester) async {
      final reports = FakeSpaceReports();
      await openSpaceApp(
        tester,
        chain: chainOf(role: SpaceRole.admin),
        logins: weak,
        collections: inEveryone,
        reports: reports,
        route: spaceReportPath(space),
      );
      expect(reports.calls, contains('read'));
      expect(top(tester, 'alpha.example'), lessThan(top(tester, 'zeta.example')));

      await tapOn(tester, _star('zeta.example'));

      expect(reports.meta.criticalSites, ['zeta.example']);
      expect(top(tester, 'zeta.example'), lessThan(top(tester, 'alpha.example')), reason: 'critical sites come first');

      await tapOn(tester, _star('zeta.example'));

      expect(reports.meta.criticalSites, isEmpty);
      expect(top(tester, 'alpha.example'), lessThan(top(tester, 'zeta.example')));
    });

    testWidgets('a change that met another manager’s write is made again on what they wrote, and keeps both', (tester) async {
      final reports = FakeSpaceReports()..rivals = ['rival.example'];
      await openSpaceApp(
        tester,
        chain: chainOf(role: SpaceRole.admin),
        logins: weak,
        collections: inEveryone,
        reports: reports,
        route: spaceReportPath(space),
      );

      await tapOn(tester, _star('zeta.example'));

      expect(reports.attempts, 2, reason: 'the first write was stale');
      expect(reports.meta.criticalSites, ['rival.example', 'zeta.example']);
      expect(find.byKey(const ValueKey('space-report-problem')), findsNothing);
      // The other manager's site has no finding, and is listed all the same so it can be taken off
      expect(find.descendant(of: _site('rival.example'), matching: find.text(t('security.space.site.clean'))), findsOneWidget);
    });

    final refusals = <(String, void Function(FakeSpaceReports), String)>[
      ('the keys moved', (reports) => reports.outcome = const SpaceReportMetaKeysMoved(2), 'security.space.critical.moved'),
      ('the space waits for keys', (reports) => reports.outcome = const SpaceReportMetaKeysPending(), 'security.space.critical.pending'),
      ('every attempt lost the race', (reports) => reports.outcome = const SpaceReportMetaContended(), 'security.space.critical.contended'),
      (
        'the key that sealed it is missing',
        (reports) => reports.writeError = const SpaceReportKeyMissing(1),
        'security.space.critical.keyMissing',
      ),
      (
        'the server refuses the member',
        (reports) => reports.writeError = const KmError(KmProblem.server, status: 403),
        'security.space.critical.forbidden',
      ),
      (
        'the server fails',
        (reports) => reports.writeError = const KmError(KmProblem.server, status: 500),
        'security.space.critical.failed',
      ),
    ];
    for (final (name, arrange, message) in refusals) {
      testWidgets('says so in plain words when $name, and leaves the list as it was', (tester) async {
        final reports = FakeSpaceReports();
        arrange(reports);
        await openSpaceApp(
          tester,
          chain: chainOf(role: SpaceRole.admin),
          logins: weak,
          collections: inEveryone,
          reports: reports,
          route: spaceReportPath(space),
        );

        await tapOn(tester, _star('zeta.example'));

        expect(_said(message), findsOneWidget);
        expect(reports.meta.criticalSites, isEmpty);
        expect(top(tester, 'alpha.example'), lessThan(top(tester, 'zeta.example')));
      });
    }

    testWidgets('says so when the list can’t be read, and offers no star', (tester) async {
      final reports = FakeSpaceReports()..readError = const SpaceReportKeyMissing(1);
      await openSpaceApp(
        tester,
        chain: chainOf(role: SpaceRole.admin),
        logins: weak,
        collections: inEveryone,
        reports: reports,
        route: spaceReportPath(space),
      );

      expect(_said('security.space.critical.keyMissing'), findsOneWidget);
      expect(_star('zeta.example'), findsNothing);
      expect(_site('zeta.example'), findsOneWidget, reason: 'the report itself is worked out here');
    });
  });

  group('a list under a key that was replaced', () {
    FakeSpaceReports unreadable() => FakeSpaceReports()
      ..readError = const SpaceReportKeyMissing(1, currentKeyVersion: 2)
      ..resettable = true;

    Future<FakeSpaceReports> open(WidgetTester tester, {SpaceRole role = SpaceRole.admin, FakeSpaceReports? reports}) async {
      final held = reports ?? unreadable();
      await openSpaceApp(
        tester,
        chain: chainOf(role: role, grants: role == SpaceRole.admin ? const {} : {everyone: CollectionPermission.manage}),
        logins: weak,
        collections: inEveryone,
        reports: held,
        route: spaceReportPath(space),
      );
      return held;
    }

    testWidgets('offers an Owner or Admin to reset it, after telling the old one can’t be read, and then lets them star', (tester) async {
      final reports = await open(tester);

      expect(_said('security.space.critical.reset.about'), findsOneWidget);
      expect(_star('zeta.example'), findsNothing);
      await tapOn(tester, find.byKey(const ValueKey('space-report-reset')));
      expect(find.text(t('security.space.critical.reset.title')), findsOneWidget);
      expect(find.text(t('security.space.critical.reset.body')), findsOneWidget);
      expect(reports.calls, isNot(contains('reset')), reason: 'nothing is written before the person confirms');

      await tapOn(tester, find.text(t('security.space.critical.reset.confirm')));

      expect(reports.calls, contains('reset'));
      expect(find.byKey(const ValueKey('space-report-problem')), findsNothing);
      expect(find.byKey(const ValueKey('space-report-reset')), findsNothing);
      expect(_star('zeta.example'), findsOneWidget);
    });

    testWidgets('resets nothing when the person cancels', (tester) async {
      final reports = await open(tester);

      await tapOn(tester, find.byKey(const ValueKey('space-report-reset')));
      await tapOn(tester, find.text(t('logins.cancel')));

      expect(reports.calls, isNot(contains('reset')));
      expect(find.byKey(const ValueKey('space-report-reset')), findsOneWidget);
    });

    testWidgets('tells another manager to ask an Owner or Admin, and offers them no reset', (tester) async {
      await open(tester, role: SpaceRole.member);

      expect(_said('security.space.critical.reset.askAdmin'), findsOneWidget);
      expect(find.byKey(const ValueKey('space-report-reset')), findsNothing);
    });

    testWidgets('says the list was left as it is when it can be read after all, and reads it again', (tester) async {
      final reports = unreadable()..resettable = false;
      await open(tester, reports: reports);
      reports.readError = null;

      await tapOn(tester, find.byKey(const ValueKey('space-report-reset')));
      await tapOn(tester, find.text(t('security.space.critical.reset.confirm')));

      expect(_said('security.space.critical.reset.notResettable'), findsOneWidget);
      expect(reports.calls.where((call) => call == 'read'), hasLength(2));
      expect(_star('zeta.example'), findsOneWidget);
    });

    final refusals = <(String, void Function(FakeSpaceReports), String)>[
      ('the keys moved', (reports) => reports.outcome = const SpaceReportMetaKeysMoved(3), 'security.space.critical.moved'),
      ('the space waits for keys', (reports) => reports.outcome = const SpaceReportMetaKeysPending(), 'security.space.critical.pending'),
      ('every attempt lost the race', (reports) => reports.outcome = const SpaceReportMetaContended(), 'security.space.critical.contended'),
      (
        'the server refuses the member',
        (reports) => reports.writeError = const KmError(KmProblem.server, status: 403),
        'security.space.critical.forbidden',
      ),
      (
        'the server fails',
        (reports) => reports.writeError = const KmError(KmProblem.server, status: 500),
        'security.space.critical.failed',
      ),
    ];
    for (final (name, arrange, message) in refusals) {
      testWidgets('says so in plain words when $name, and the list stays unreadable', (tester) async {
        final reports = unreadable();
        await open(tester, reports: reports);
        arrange(reports);

        await tapOn(tester, find.byKey(const ValueKey('space-report-reset')));
        await tapOn(tester, find.text(t('security.space.critical.reset.confirm')));

        expect(_said(message), findsOneWidget);
        expect(_star('zeta.example'), findsNothing);
      });
    }
  });

  group('a space whose report data is kept on its home server', () {
    final named = const KmSpaceHomeOnly(homeServer: 'home.example');

    testWidgets('says so, naming the server, in place of a failure, when the list is read from a replica', (tester) async {
      await openSpaceApp(
        tester,
        chain: chainOf(role: SpaceRole.admin),
        logins: weak,
        collections: inEveryone,
        reports: FakeSpaceReports()..readError = named,
        route: spaceReportPath(space),
      );

      expect(find.text(t('security.space.homeOnly.named', {'server': 'home.example'})), findsOneWidget);
      expect(_said('security.space.critical.loadFailed'), findsNothing);
      expect(_site('zeta.example'), findsOneWidget, reason: 'the report itself is worked out here');
    });

    testWidgets('says so without a name when the replica gave none, and when a star is saved on a replica', (tester) async {
      final reports = FakeSpaceReports();
      await openSpaceApp(
        tester,
        chain: chainOf(role: SpaceRole.admin),
        logins: weak,
        collections: inEveryone,
        reports: reports,
        route: spaceReportPath(space),
      );
      reports.writeError = const KmSpaceHomeOnly();

      await tapOn(tester, _star('zeta.example'));

      expect(_said('security.space.homeOnly'), findsOneWidget);
      expect(_said('security.space.critical.failed'), findsNothing);
    });
  });

  group('offline mode', () {
    testWidgets('keeps the report and stops what needs the server: no list, no star, no call', (tester) async {
      final reports = FakeSpaceReports();
      await openSpaceApp(
        tester,
        chain: chainOf(role: SpaceRole.admin),
        logins: weak,
        collections: inEveryone,
        reports: reports,
        route: spaceReportPath(space),
        offline: true,
      );

      expect(_said('security.space.offline'), findsOneWidget);
      expect(_site('zeta.example'), findsOneWidget);
      expect(_star('zeta.example'), findsNothing);
      expect(reports.calls, isEmpty);
    });

    testWidgets('reads the list once offline mode is turned off', (tester) async {
      final reports = FakeSpaceReports();
      final app = await openSpaceApp(
        tester,
        chain: chainOf(role: SpaceRole.admin),
        logins: weak,
        collections: inEveryone,
        reports: reports,
        route: spaceReportPath(space),
        offline: true,
      );

      app.container.read(offlineProvider.notifier).set(false);
      await tester.pumpAndSettle();

      expect(reports.calls, contains('read'));
      expect(_star('zeta.example'), findsOneWidget);
    });
  });

  testWidgets('keeps no report once the page is left: the engine’s input and its leaked-password counts go with it', (tester) async {
    final app = await openSpaceApp(
      tester,
      chain: chainOf(role: SpaceRole.admin),
      logins: reused,
      collections: inEveryone,
      reports: FakeSpaceReports(),
      route: spaceReportPath(space),
    );
    final key = spaceReportKey(space, const []);
    // ignore: deprecated_member_use
    expect(app.container.exists(spaceReportProvider(key)), isTrue);

    app.container.read(routerProvider).go('/vault');
    await tester.pumpAndSettle();

    // ignore: deprecated_member_use
    expect(app.container.exists(spaceReportProvider(key)), isFalse);
  });

  testWidgets('the page goes back to the hub, which lists the space', (tester) async {
    await openSpaceApp(
      tester,
      chain: chainOf(role: SpaceRole.admin),
      logins: weak,
      collections: inEveryone,
      reports: FakeSpaceReports(),
      route: spaceReportPath(space),
    );

    await tapOn(tester, find.byIcon(Icons.arrow_back_rounded));

    expect(find.byKey(const ValueKey('space-reports')), findsOneWidget);
    expect(find.byKey(const ValueKey('space-report-score')), findsNothing);
  });
}
