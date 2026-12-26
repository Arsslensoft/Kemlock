import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/logins/login_sheet.dart';
import 'package:kemlock/features/security/change_password_requests.dart';
import 'package:kemlock/features/spaces/space_reports_source.dart' show spaceReportPath;
import 'package:kemlock/features/spaces/space_types.dart';
import 'package:kemlock/features/vault/vault_items.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock/platform/network.dart' show offlineProvider;
import 'package:kemlock_core/features/sync/kemlock/km_api.dart' show KmError, KmProblem;
import 'package:kemlock_core/features/sync/kemlock/km_space_reports_api.dart' show KmChangePasswordRequest, KmSpaceHomeOnly;
import 'package:material_ui/material_ui.dart';

import '../../flows/flow_kit.dart' show tapOn;
import '../../helpers/app_harness.dart';
import '../../helpers/test_app.dart';
import 'space_report_kit.dart';

const _shared = 'kT9#vq2L-wPz8!mR4x';
const _first = 'Zq8!mW3#rT6-vB1?';
const _second = 'Hq4#wZ9-rLm2!vT8x';

/// A request from the Owner, made [secondsAgo] before the test clock's now, on the login [id].
KmChangePasswordRequest _request(String id, {int secondsAgo = 100}) =>
    KmChangePasswordRequest(itemId: itemOf(id), requestedAt: nowSeconds - secondsAgo, requestedBy: alice.id);

_Reads _read(TestApp app) => _Reads(app);

/// What the tests read out of the app's providers.
class _Reads {
  const _Reads(this.app);

  final TestApp app;

  ChangeRequests get requests => app.container.read(changePasswordRequestsProvider);

  /// Reads the requests of every space the account may hold some in, as the end of a sync does.
  Future<void> sync(WidgetTester tester) async {
    await tester.runAsync(() => app.container.read(changePasswordRequestsProvider.notifier).refreshAll());
    await tester.pumpAndSettle();
  }

  Login login(String id) => app.state.logins.firstWhere((login) => login.id == id);
}

/// The sheet of the login named [name], from the Vault tab, filtered to logins once.
Future<void> _openLogin(WidgetTester tester, String name) async {
  final filter = find.byKey(const ValueKey(VaultFilter.logins));
  // A filter that is on stays on: the name is in the list either way
  if (find.text(name).evaluate().isEmpty) await tapOn(tester, filter);
  await tapOn(tester, find.text(name));
}

// docs/security-reports.md, section 13.5 and plan 21: asking editors to change a password, and the request's life
void main() {
  final logins = [spaceLogin('l1', 'larkspur.example', password: _first), spaceLogin('l2', 'riverbank.example', password: _second)];
  final inEveryone = {'l1': everyone, 'l2': everyone};
  final editor = chainOf(grants: {everyone: CollectionPermission.edit});

  group('an editor', () {
    testWidgets('reads them once more, not once each, for the syncs that end while it reads', (tester) async {
      final reports = FakeSpaceReports(requests: [_request('l1')])..holdList = Completer<void>();
      final app = await openSpaceApp(tester, chain: editor, logins: logins, collections: inEveryone, reports: reports, route: '/vault');
      final requests = app.container.read(changePasswordRequestsProvider.notifier);
      for (var i = 0; i < 3; i++) {
        unawaited(requests.refreshAll());
        await tester.pump();
      }
      expect(reports.calls, ['list']);
      reports.holdList!.complete();
      await tester.pumpAndSettle();
      expect(reports.calls, ['list', 'list']);

      // Asked too often, or out of reach: no other space is worth asking for now
      for (final (problem, goesOn) in [(KmProblem.rateLimited, false), (KmProblem.network, false), (KmProblem.server, true)]) {
        reports.listError = KmError(problem);
        bool? went;
        unawaited(requests.refresh(space).then((done) => went = done));
        await tester.pumpAndSettle();
        expect(went, goesOn, reason: problem.name);
      }
      expect(_read(app).requests.requestedIds(app.state.logins), {'l1'}, reason: 'what was read before stays');
    });

    testWidgets('doesn’t read them again for a space nothing changed in, unless the last read failed', (tester) async {
      final reports = FakeSpaceReports(requests: [_request('l1')]);
      final app = await openSpaceApp(tester, chain: editor, logins: logins, collections: inEveryone, reports: reports, route: '/vault');
      final requests = app.container.read(changePasswordRequestsProvider.notifier);
      Future<List<String>> after(Set<String> unchanged) async {
        reports.calls.clear();
        unawaited(requests.refreshAll(unchanged: unchanged));
        await tester.pumpAndSettle();
        return [...reports.calls];
      }

      reports.listError = const KmError(KmProblem.rateLimited);
      expect(await after({space}), ['list'], reason: 'never read');
      expect(await after({space}), ['list'], reason: 'the last read failed');
      reports.listError = null;
      expect(await after({space}), ['list']);
      expect(await after({space}), isEmpty);
      expect(_read(app).requests.requestedIds(app.state.logins), {'l1'}, reason: 'what was read before stays');
      expect(await after({}), ['list'], reason: 'the space changed');

      // Two syncs end while it reads: the second had no reason to read the space, the first did
      reports.calls.clear();
      reports.holdList = Completer<void>();
      for (final unchanged in [
        <String>{},
        <String>{},
        {space},
      ]) {
        unawaited(requests.refreshAll(unchanged: unchanged));
        await tester.pump();
      }
      reports.holdList!.complete();
      await tester.pumpAndSettle();
      expect(reports.calls, ['list', 'list']);
    });

    testWidgets('reads the requests after a sync, sees a banner on the login they stand on, and the Vault tab tags it', (tester) async {
      final reports = FakeSpaceReports(requests: [_request('l1')]);
      final app = await openSpaceApp(tester, chain: editor, logins: logins, collections: inEveryone, reports: reports, route: '/vault');
      await _read(app).sync(tester);

      expect(reports.calls, ['list']);
      expect(_read(app).requests.requestedIds(app.state.logins), {'l1'});

      await _openLogin(tester, 'Login l1');
      // The tag is on the row beneath the sheet
      expect(find.text(t('vault.login.tag.requested').toUpperCase()), findsOneWidget);
      expect(find.byKey(const ValueKey('login-change-requested')), findsOneWidget);
      expect(find.text(t('security.space.request.banner')), findsOneWidget);
      // An editor can't ask anyone to change a password
      expect(find.byKey(const ValueKey('login-ask-change')), findsNothing);
    });

    testWidgets('sees no banner on a login nobody asked about', (tester) async {
      final reports = FakeSpaceReports(requests: [_request('l1')]);
      final app = await openSpaceApp(tester, chain: editor, logins: logins, collections: inEveryone, reports: reports, route: '/vault');
      await _read(app).sync(tester);

      await _openLogin(tester, 'Login l2');

      expect(find.byKey(const ValueKey('login-change-requested')), findsNothing);
      expect(find.byKey(const ValueKey('login-change-asked')), findsNothing);
    });

    testWidgets('takes the request back when an edit gives the login a new password, and not when it renames it', (tester) async {
      final reports = FakeSpaceReports(requests: [_request('l1')]);
      final app = await openSpaceApp(tester, chain: editor, logins: logins, collections: inEveryone, reports: reports, route: '/vault');
      await _read(app).sync(tester);
      await tapOn(tester, find.byKey(const ValueKey(VaultFilter.logins)));
      expect(find.text(t('vault.login.tag.requested').toUpperCase()), findsOneWidget);

      await tester.runAsync(() => app.controller.updateLogin(_read(app).login('l1').copyWith(name: 'Larkspur Mail')));
      await tester.pumpAndSettle();
      expect(reports.calls, ['list'], reason: 'the password is the one it was');
      expect(_read(app).requests.of(_read(app).login('l1')), isNotNull);

      await tester.runAsync(() => app.controller.updateLogin(_read(app).login('l1').copyWith(password: 'Vw7-nK2#qLp9!xT4')));
      await tester.pumpAndSettle();

      expect(reports.calls, ['list', 'DELETE ${itemOf('l1')}']);
      expect(reports.requests, isEmpty);
      expect(_read(app).requests.of(_read(app).login('l1')), isNull);
      expect(find.text(t('vault.login.tag.requested').toUpperCase()), findsNothing);
    });

    testWidgets('leaves the request when the server says they may not clear it', (tester) async {
      final reports = FakeSpaceReports(requests: [_request('l1')])..deleteStatus = 403;
      final app = await openSpaceApp(tester, chain: editor, logins: logins, collections: inEveryone, reports: reports, route: '/vault');
      await _read(app).sync(tester);

      await tester.runAsync(() => app.controller.updateLogin(_read(app).login('l1').copyWith(password: 'Vw7-nK2#qLp9!xT4')));
      await tester.pumpAndSettle();

      expect(reports.calls, contains('DELETE ${itemOf('l1')}'));
      expect(reports.requests, hasLength(1));
      expect(_read(app).requests.of(_read(app).login('l1')), isNotNull);
    });

    testWidgets('takes back, after a read, the requests whose login changed its password since they were made', (tester) async {
      // l1 changed 50 s ago, after the request of 100 s ago; l2's change is older than its request; l3 has no date
      final held = [
        spaceLogin('l1', 'larkspur.example', password: _first, passwordChangedAt: (nowSeconds - 50) * 1000),
        spaceLogin('l2', 'riverbank.example', password: _second, passwordChangedAt: (nowSeconds - 500) * 1000),
        spaceLogin('l3', 'blog.example', password: _shared),
      ];
      final reports = FakeSpaceReports(requests: [_request('l1'), _request('l2'), _request('l3')]);
      final app = await openSpaceApp(
        tester,
        chain: editor,
        logins: held,
        collections: {...inEveryone, 'l3': everyone},
        reports: reports,
        route: '/vault',
      );

      await _read(app).sync(tester);

      expect(reports.calls, ['list', 'DELETE ${itemOf('l1')}']);
      expect({for (final request in reports.requests) request.itemId}, {itemOf('l2'), itemOf('l3')});
      expect(_read(app).requests.requestedIds(app.state.logins), {'l2', 'l3'});
    });

    testWidgets('a member who only views the space reads no requests and sees no banner', (tester) async {
      final reports = FakeSpaceReports(requests: [_request('l1')]);
      final app = await openSpaceApp(
        tester,
        chain: chainOf(grants: {everyone: CollectionPermission.view}),
        logins: logins,
        collections: inEveryone,
        reports: reports,
        route: '/vault',
      );

      await _read(app).sync(tester);

      expect(reports.calls, isEmpty);
      expect(_read(app).requests.isEmpty, isTrue);
    });
  });

  group('a response that comes late', () {
    testWidgets('is dropped when the vault locked and opened again before it came', (tester) async {
      final reports = FakeSpaceReports(requests: [_request('l1')])..holdList = Completer<void>();
      final app = await openSpaceApp(tester, chain: editor, logins: logins, collections: inEveryone, reports: reports, route: '/vault');

      unawaited(app.container.read(changePasswordRequestsProvider.notifier).refresh(space));
      await tester.pump();
      expect(reports.calls, ['list']);
      app.controller.lock();
      await tester.pumpAndSettle();
      await app.unlock(tester, 'pw');
      reports.holdList!.complete();
      await tester.pumpAndSettle();

      expect(_read(app).requests.isEmpty, isTrue, reason: 'the answer was for the session that is gone');
    });
  });

  group('a chain this phone did not compare', () {
    testWidgets('gives no banner, no tag and no ask button, and no request is taken back', (tester) async {
      final reports = FakeSpaceReports(requests: [_request('l1')]);
      final app = await openSpaceApp(
        tester,
        chain: editor,
        logins: logins,
        collections: inEveryone,
        reports: reports,
        route: '/vault',
        compared: false,
      );
      await tester.runAsync(() => app.container.read(changePasswordRequestsProvider.notifier).refresh(space));
      await tester.pumpAndSettle();

      await _openLogin(tester, 'Login l1');
      expect(find.byKey(const ValueKey('login-change-requested')), findsNothing);
      expect(find.text(t('vault.login.tag.requested').toUpperCase()), findsNothing);

      await tester.runAsync(() => app.controller.updateLogin(_read(app).login('l1').copyWith(password: 'Vw7-nK2#qLp9!xT4')));
      await tester.pumpAndSettle();
      expect(reports.calls, ['list'], reason: 'no DELETE');
    });

    testWidgets('gives an Admin no ask button', (tester) async {
      await openSpaceApp(
        tester,
        chain: chainOf(role: SpaceRole.admin),
        logins: logins,
        collections: inEveryone,
        reports: FakeSpaceReports(),
        route: '/vault',
        compared: false,
      );

      await _openLogin(tester, 'Login l1');

      expect(find.byKey(const ValueKey('login-ask-change')), findsNothing);
    });
  });

  group('a manager', () {
    testWidgets('asks the editors from the login, then sees that they were asked', (tester) async {
      final reports = FakeSpaceReports();
      final app = await openSpaceApp(
        tester,
        // An Admin who may read but not edit the login: one who could edit it would see the editors' banner instead
        chain: chainOf(role: SpaceRole.admin, grants: {everyone: CollectionPermission.view}),
        logins: logins,
        collections: inEveryone,
        reports: reports,
        route: '/vault',
      );
      await _openLogin(tester, 'Login l1');

      await tapOn(tester, find.byKey(const ValueKey('login-ask-change')));

      expect(reports.calls, ['POST ${itemOf('l1')}']);
      expect(_read(app).requests.of(_read(app).login('l1')), isNotNull);
      expect(find.byKey(const ValueKey('login-ask-change')), findsNothing);
      expect(find.byKey(const ValueKey('login-change-asked')), findsOneWidget);
      expect(find.text(t('security.space.request.done')), findsOneWidget);
    });

    for (final (server, message) in [
      ('home.example', t('security.space.homeOnly.named', {'server': 'home.example'})),
      (null, t('security.space.homeOnly')),
    ]) {
      testWidgets('is told the report data is kept on the home server, ${server ?? 'unnamed'}, when asking on a replica', (tester) async {
        final reports = FakeSpaceReports()..requestError = KmSpaceHomeOnly(homeServer: server);
        final app = await openSpaceApp(
          tester,
          chain: chainOf(role: SpaceRole.admin),
          logins: logins,
          collections: inEveryone,
          reports: reports,
          route: '/vault',
        );
        await _openLogin(tester, 'Login l1');

        await tapOn(tester, find.byKey(const ValueKey('login-ask-change')));

        expect(find.text(message), findsOneWidget);
        expect(find.text(t('security.space.request.failed')), findsNothing);
        expect(_read(app).requests.isEmpty, isTrue);
        expect(find.byKey(const ValueKey('login-ask-change')), findsOneWidget, reason: 'nothing was asked, so it can be tried again');
      });
    }

    testWidgets('who manages one collection may ask about its logins and no other', (tester) async {
      final reports = FakeSpaceReports();
      await openSpaceApp(
        tester,
        chain: chainOf(grants: {finance: CollectionPermission.manage, everyone: CollectionPermission.edit}),
        logins: logins,
        collections: {'l1': finance, 'l2': everyone},
        reports: reports,
        route: '/vault',
      );

      await _openLogin(tester, 'Login l2');
      expect(find.byKey(const ValueKey('login-ask-change')), findsNothing);
      Navigator.of(tester.element(find.byType(LoginSheet))).pop();
      await tester.pumpAndSettle();
      await _openLogin(tester, 'Login l1');
      expect(find.byKey(const ValueKey('login-ask-change')), findsOneWidget);
    });

    testWidgets('asks from a finding of the space report, which then marks the login as requested', (tester) async {
      final shared = [spaceLogin('l1', 'larkspur.example', password: _shared), spaceLogin('l2', 'riverbank.example', password: _shared)];
      final reports = FakeSpaceReports();
      await openSpaceApp(
        tester,
        chain: chainOf(role: SpaceRole.admin),
        logins: shared,
        collections: inEveryone,
        reports: reports,
        route: spaceReportPath(space),
      );

      await tapOn(tester, find.byKey(const ValueKey('ask-change:l1')));

      expect(reports.calls, contains('POST ${itemOf('l1')}'));
      expect(find.byKey(const ValueKey('ask-change:l1')), findsNothing);
      expect(find.byKey(const ValueKey('ask-change:l2')), findsOneWidget);
      expect(find.text(t('security.space.request.requested').toUpperCase()), findsOneWidget);
    });
  });

  group('offline mode', () {
    testWidgets('reads nothing, sends nothing and leaves the ask button off', (tester) async {
      final reports = FakeSpaceReports(requests: [_request('l1')]);
      final app = await openSpaceApp(
        tester,
        chain: chainOf(role: SpaceRole.admin),
        logins: logins,
        collections: inEveryone,
        reports: reports,
        route: '/vault',
        offline: true,
      );

      await _read(app).sync(tester);
      final requests = app.container.read(changePasswordRequestsProvider.notifier);
      final result = await tester.runAsync(() => requests.request(_read(app).login('l2')));

      expect(reports.calls, isEmpty);
      expect(result?.result, PasswordRequestResult.offline);
      await _openLogin(tester, 'Login l2');
      final button = tester.widget<TextButton>(find.byKey(const ValueKey('login-ask-change')));
      expect(button.onPressed, isNull);
    });

    testWidgets('sends no DELETE for an edit made while it is on, and the request stands', (tester) async {
      final reports = FakeSpaceReports(requests: [_request('l1')]);
      final app = await openSpaceApp(tester, chain: editor, logins: logins, collections: inEveryone, reports: reports, route: '/vault');
      await _read(app).sync(tester);
      app.container.read(offlineProvider.notifier).set(true);

      await tester.runAsync(() => app.controller.updateLogin(_read(app).login('l1').copyWith(password: 'Vw7-nK2#qLp9!xT4')));
      await tester.pumpAndSettle();

      expect(reports.calls, ['list']);
      expect(reports.requests, hasLength(1));
    });
  });
}
