import 'dart:convert';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/logins/login_sheet.dart';
import 'package:kemlock/features/security/report_settings.dart';
import 'package:kemlock/features/security/security_actions.dart' show restoreFinding;
import 'package:kemlock/features/security/security_local.dart';
import 'package:kemlock/features/security/security_page.dart';
import 'package:kemlock/features/security/security_report.dart'
    show PwnedAnswers, PwnedSession, pwnedCountsProvider, pwnedSessionProvider, securityReportProvider;
import 'package:kemlock/models/login.dart';
import 'package:kemlock/models/website_rule.dart';
import 'package:kemlock/router.dart';
import 'package:kemlock/ui/ui.dart';
import 'package:kemlock/vault/vault_registry.dart' show keyOffline;
import 'package:kemlock_core/features/reports/leak_check_confirmation.dart' show LeakCheckChoice;
import 'package:kemlock_core/features/reports/report_types.dart' show Finding, FindingKind;
import 'package:kemlock_core/models/health_ignore.dart';
import 'package:material_ui/material_ui.dart';

import '../../flows/flow_kit.dart' show tapOn;
import '../../helpers/app_harness.dart';
import '../../helpers/test_app.dart';
import '../backup/backup_test_kit.dart' show FakeLinks;
import '../breaches/leak_kit.dart';

const _shared = 'kT9#vq2L-wPz8!mR4x';

/// When the logins below were added: the test clock's now (`testNow`), so none is an old password.
const _fresh = 1792141200000;

const _mail = Login(
  id: 'l1',
  name: 'Larkspur Mail',
  username: 'ada@example.org',
  password: _shared,
  websites: ['larkspur.example'],
  addedAt: _fresh,
);
const _forum = Login(
  id: 'l2',
  name: 'Riverbank Forum',
  username: 'ada',
  password: _shared,
  websites: ['riverbank.example'],
  addedAt: _fresh,
);
const _blog = Login(id: 'l3', name: 'Blog', username: 'ada', password: 'summer2024', websites: ['blog.example'], addedAt: _fresh);
const _github = Login(
  id: 'l4',
  name: 'GitHub',
  username: 'octocat',
  password: 'Zq8!mW3#rT6-vB1?',
  websites: ['github.com'],
  addedAt: _fresh,
);

Login _intranet() => Login(
  id: 'u1',
  name: 'Intranet',
  username: 'ada',
  password: 'Hq4#wZ9-rLm2!vT8x',
  uris: const [
    WebsiteRule('http://intranet.example/login'),
    WebsiteRule('https://intranet.example/'),
    WebsiteRule('http://intranet.example/never', match: WebsiteMatch.never),
  ],
  addedAt: _fresh,
);

/// The hub, open on a vault holding [logins], on a screen tall enough for all of it. [before] gets the vault ready after it is made;
/// [after] runs once the app is open and unlocked, before the hub shows.
Future<TestApp> _openHub(
  WidgetTester tester,
  List<Login> logins, {
  List<Override> overrides = const [],
  void Function(TestApp app)? before,
  Future<void> Function(TestApp app)? after,
  String route = securityPath,
}) async {
  tester.view.physicalSize = const Size(800, 3600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final app = TestApp();
  await tester.runAsync(() async {
    final session = await app.createVault('pw');
    await app.vaultStore.saveLogins(logins, session);
  });
  before?.call(app);
  await app.pump(tester, overrides: overrides);
  await app.unlock(tester, 'pw');
  if (after != null) await after(app);
  app.container.read(routerProvider).go(route);
  await tester.pumpAndSettle();
  return app;
}

Finder _report(String kind) => find.byKey(ValueKey('report:$kind'));

Finder _in(Finder card, String text) => find.descendant(of: card, matching: find.text(text));

Login _held(TestApp app, String id) => app.state.logins.firstWhere((login) => login.id == id);

/// Lets a toast that covers the buttons below it go.
Future<void> _toastsGo(WidgetTester tester) => tester.pump(const Duration(seconds: 10));

// docs/security-reports.md, plans 1 to 3, 10, 11 and 17
void main() {
  group('the reports', () {
    testWidgets('lists each report that has a finding, with its severity and count, and the logins in it', (tester) async {
      await _openHub(tester, const [_mail, _forum, _blog, _github]);

      // GitHub also offers passkeys, which none of these logins has
      expect(find.text(t('security.summary.some', {'count': 4})), findsOneWidget);
      for (final kind in ['reused', 'weak', 'noTwoStep', 'passkeyAvailable']) {
        expect(_report(kind), findsOneWidget, reason: kind);
        expect(find.text(t('security.report.$kind')), findsOneWidget, reason: kind);
      }
      for (final kind in ['exposed', 'compromisedSite', 'unsecured', 'services']) {
        expect(_report(kind), findsNothing, reason: kind);
      }
      expect(_in(_report('reused'), t('security.severity.high').toUpperCase()), findsOneWidget);
      expect(_in(_report('noTwoStep'), t('security.severity.medium').toUpperCase()), findsOneWidget);
      // One card for the group of two logins that share a password, the others for their one login
      final reused = find.byKey(const ValueKey('finding:reused:l1,l2'));
      expect(_in(reused, 'Larkspur Mail'), findsOneWidget);
      expect(_in(reused, 'Riverbank Forum'), findsOneWidget);
      expect(_in(reused, t('security.detail.reused', {'others': 1})), findsOneWidget);
      expect(_in(find.byKey(const ValueKey('finding:weak:l3')), 'Blog'), findsOneWidget);
      expect(
        _in(find.byKey(const ValueKey('finding:noTwoStep:l4')), t('security.detail.noTwoStep', {'domain': 'github.com'})),
        findsOneWidget,
      );
      // The attributions the data's licences ask for
      expect(find.text(t('security.credit.hibp')), findsOneWidget);
      expect(find.text(t('security.credit.twoFactor')), findsOneWidget);
    });

    testWidgets('says nothing needs attention when no login has a finding, and invites a first login with none', (tester) async {
      await _openHub(tester, [
        _github.copyWith(codeWarning: false, websites: const ['github.example']),
      ]);
      expect(find.text(t('security.summary.good')), findsOneWidget);
      expect(find.text(t('security.empty')), findsOneWidget);
    });

    testWidgets('has an invitation instead of reports in a vault with no login', (tester) async {
      await _openHub(tester, const []);
      expect(find.text(t('security.noLogins')), findsOneWidget);
    });

    testWidgets('is opened from the Vault tab, whose row turns amber and names the two worst kinds', (tester) async {
      await _openHub(tester, const [_mail, _forum, _blog, _github], route: '/vault');

      final entry = find.byKey(const ValueKey('security-entry'));
      // Two logins share a password, counted once each; one is weak. The other findings are not named.
      final named = '${t('security.entry.reused', {'count': 2})}, ${t('security.entry.weak', {'count': 1})}';
      expect(_in(entry, named), findsOneWidget);
      expect(tester.widget<GroupRow>(find.descendant(of: entry, matching: find.byType(GroupRow))).warning, isTrue);
      // Password health left the tab for the hub
      expect(find.text('Password health'), findsNothing);

      await tapOn(tester, find.descendant(of: entry, matching: find.text(t('security.title'))));
      expect(find.byType(SecurityPage), findsOneWidget);
    });

    testWidgets('counts the findings on the Vault tab when none is of a kind the row names', (tester) async {
      final app = await _openHub(tester, const [_github], route: '/vault');

      final entry = find.byKey(const ValueKey('security-entry'));
      final count = app.container.read(securityReportProvider)!.findings.length;
      expect(count, greaterThan(0));
      expect(_in(entry, t('security.entry.some', {'count': count})), findsOneWidget);
      expect(tester.widget<GroupRow>(find.descendant(of: entry, matching: find.byType(GroupRow))).warning, isTrue);
    });

    testWidgets('says on the Vault tab that nothing needs a look, on a plain row', (tester) async {
      await _openHub(tester, [
        _github.copyWith(codeWarning: false, websites: const ['github.example']),
      ], route: '/vault');

      final entry = find.byKey(const ValueKey('security-entry'));
      expect(_in(entry, t('security.entry.none')), findsOneWidget);
      expect(tester.widget<GroupRow>(find.descendant(of: entry, matching: find.byType(GroupRow))).warning, isFalse);
    });
  });

  group('the login sheet', () {
    Finder inSheet(Finder finder) => find.descendant(of: find.byType(LoginSheet), matching: finder);

    testWidgets('names the other login with its password, and says when it is weak', (tester) async {
      await _openHub(tester, const [_mail, _forum, _blog]);

      await tapOn(tester, find.descendant(of: find.byKey(const ValueKey('finding:reused:l1,l2')), matching: find.text('Larkspur Mail')));
      expect(inSheet(find.text(t('health.login.reused', {'names': 'Riverbank Forum'}))), findsOneWidget);
      Navigator.of(tester.element(find.byType(LoginSheet))).pop();
      await tester.pumpAndSettle();

      await tapOn(tester, find.descendant(of: find.byKey(const ValueKey('finding:weak:l3')), matching: find.text('Blog')));
      expect(inSheet(find.textContaining('A weak password:')), findsOneWidget);
    });

    testWidgets('"Don’t warn for this login" dismisses two-step the way the hub does, and keeps the choice in the vault', (tester) async {
      final app = await _openHub(tester, const [_github]);

      await tapOn(tester, find.descendant(of: find.byKey(const ValueKey('finding:noTwoStep:l4')), matching: find.text('GitHub')));
      expect(inSheet(find.text(t('health.login.noCode'))), findsOneWidget);
      await tapOn(tester, inSheet(find.text(t('health.login.noWarn'))));

      expect(inSheet(find.text(t('health.login.noCode'))), findsNothing);
      final login = _held(app, 'l4');
      expect(login.codeWarning, isFalse);
      expect(readHealthIgnore(login.extra), contains('noTwoStep'));
      Navigator.of(tester.element(find.byType(LoginSheet))).pop();
      await tester.pumpAndSettle();
      expect(_report('noTwoStep'), findsNothing);
    });

    testWidgets('says when the site was breached after the password was set', (tester) async {
      await _openHub(tester, [
        Login(
          id: 'ad',
          name: 'Adobe ID',
          password: _shared,
          websites: const ['adobe.com'],
          passwordChangedAt: DateTime.utc(2010).millisecondsSinceEpoch,
          addedAt: _fresh,
        ),
      ]);
      expect(_report('compromisedSite'), findsOneWidget);
      expect(_in(_report('compromisedSite'), t('security.severity.critical').toUpperCase()), findsOneWidget);

      // The login is also an old password and a site that offers passkeys: its row of the breach finding opens it
      final breached = find.byWidgetPredicate((widget) {
        final key = widget.key;
        return key is ValueKey<String> && key.value.startsWith('finding:compromisedSite:');
      });
      await tapOn(tester, find.descendant(of: breached, matching: find.text('Adobe ID')));

      expect(inSheet(find.textContaining('was breached on')), findsOneWidget);
    });
  });

  group('dismissing', () {
    testWidgets('writes healthIgnore on the login, takes the finding off the hub, and Undo brings it back', (tester) async {
      final app = await _openHub(tester, const [_blog, _github]);

      await tapOn(tester, find.byKey(const ValueKey('dismiss:weak:l3')));

      expect(_report('weak'), findsNothing);
      expect(readHealthIgnore(_held(app, 'l3').extra)['weak'], HealthIgnoreEntry(at: testNow.millisecondsSinceEpoch));
      expect(find.text(t('security.dismissed')), findsOneWidget);
      // The other finding is untouched
      expect(_report('noTwoStep'), findsOneWidget);

      await tapOn(tester, find.text(t('app.undo')));

      expect(_report('weak'), findsOneWidget);
      expect(readHealthIgnore(_held(app, 'l3').extra), isEmpty);
      expect(_held(app, 'l3').extra, isNot(contains(healthIgnoreKey)));
    });

    testWidgets('a reuse group is dismissed on every login of it, for the ids it has now', (tester) async {
      final app = await _openHub(tester, const [_mail, _forum]);

      await tapOn(tester, find.byKey(const ValueKey('dismiss:reused:l1,l2')));

      expect(_report('reused'), findsNothing);
      for (final id in ['l1', 'l2']) {
        expect(
          readHealthIgnore(_held(app, id).extra)['reused'],
          HealthIgnoreEntry(at: testNow.millisecondsSinceEpoch, context: 'l1,l2'),
          reason: id,
        );
      }

      // A third login with the same password joins the group: it alerts again
      await _toastsGo(tester);
      await app.controller.addLogin(const Login(id: 'l9', name: 'Third', password: _shared, websites: ['third.example'], addedAt: _fresh));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('finding:reused:l1,l2,l9')), findsOneWidget);
    });

    testWidgets('dismissing two-step writes codeWarning false beside healthIgnore, for older builds', (tester) async {
      final app = await _openHub(tester, const [_github]);

      await tapOn(tester, find.byKey(const ValueKey('dismiss:noTwoStep:l4')));

      final login = _held(app, 'l4');
      expect(login.codeWarning, isFalse);
      expect(readHealthIgnore(login.extra), contains('noTwoStep'));
      expect(_report('noTwoStep'), findsNothing);
    });

    testWidgets('on a shared login the member can’t edit, it stays on this phone and the login is not touched', (tester) async {
      // A space whose chain has not reported is not one the account may write
      final shared = _github.copyWith(spaceId: 'fam');
      final app = await _openHub(tester, [shared]);
      expect(_report('noTwoStep'), findsOneWidget, reason: 'the site checks still apply to a login whose password is hidden');

      await tapOn(tester, find.byKey(const ValueKey('dismiss:noTwoStep:l4')));

      expect(_report('noTwoStep'), findsNothing);
      expect(find.text(t('security.dismissed.device')), findsOneWidget);
      expect(_held(app, 'l4').extra, isNot(contains(healthIgnoreKey)));
      expect(_held(app, 'l4').codeWarning, isNull);
      // Sealed to the vault's key pair, not in the clear
      expect(app.store.getItem(app.vaults.vaultKey(keyLocalHealthIgnore)), isNot(contains('noTwoStep')));
      final local = await tester.runAsync(() => app.vaultStore.loadEncryptedValue(keyLocalHealthIgnore, app.state.session!));
      expect((local! as Map<String, Object?>)['l4'], {
        'noTwoStep': {'at': testNow.millisecondsSinceEpoch, 'context': ''},
      });

      // Undo takes the device's dismissal back
      await tapOn(tester, find.text(t('app.undo')));
      expect(_report('noTwoStep'), findsOneWidget);
    });
  });

  group('the dismissals kept on this phone', () {
    testWidgets('are sealed when an older version left them in the clear, and still count', (tester) async {
      final key = {
        'l4': {
          'noTwoStep': {'at': 1, 'context': ''},
        },
      };
      final app = await _openHub(tester, [
        _github.copyWith(spaceId: 'fam'),
      ], before: (app) => app.store.setItem(app.vaults.vaultKey(keyLocalHealthIgnore), jsonEncode(key)));
      await tester.pumpAndSettle();

      expect(_report('noTwoStep'), findsNothing);
      final stored = jsonDecode(app.store.getItem(app.vaults.vaultKey(keyLocalHealthIgnore))!) as Map<String, Object?>;
      expect(stored.keys.toSet(), {'kemCT', 'nonce', 'ct'}, reason: 'the plain value is gone');
      expect(await tester.runAsync(() => app.vaultStore.loadEncryptedValue(keyLocalHealthIgnore, app.state.session!)), key);
    });

    testWidgets('are forgotten in memory when the vault locks', (tester) async {
      final app = await _openHub(
        tester,
        [_github.copyWith(spaceId: 'fam')],
        before: (app) => app.store.setItem(
          app.vaults.vaultKey(keyLocalHealthIgnore),
          jsonEncode({
            'l4': {
              'noTwoStep': {'at': 1, 'context': ''},
            },
          }),
        ),
      );
      await tester.pumpAndSettle();
      expect(app.container.read(localHealthIgnoreProvider), contains('l4'));

      app.controller.lock();
      await tester.pumpAndSettle();

      expect(app.container.read(localHealthIgnoreProvider), isEmpty);
    });
  });

  group('bringing a dismissal back', () {
    testWidgets('writes only the logins it was dismissed on and the account may edit, never a read-only shared one', (tester) async {
      const entry = HealthIgnoreEntry(at: 1);
      final mine = _mail.copyWith(extra: withHealthIgnore(_mail.extra, 'noTwoStep', entry));
      // A space whose chain has not reported is not one the account may write
      final shared = _github.copyWith(spaceId: 'fam', extra: withHealthIgnore(_github.extra, 'noTwoStep', entry));
      final app = await _openHub(tester, [mine, shared]);
      await tester.runAsync(() => app.container.read(localHealthIgnoreProvider.notifier).dismiss('l4', 'noTwoStep', entry));
      final finding = Finding(kind: FindingKind.noTwoStep, itemIds: const ['l1', 'l4'], detail: const {'domain': 'github.com'});

      final done = await tester.runAsync(() => restoreFinding(app.container, finding, editableIds: const ['l1'], deviceIds: const ['l4']));

      expect(done, isTrue);
      expect(readHealthIgnore(_held(app, 'l1').extra), isEmpty);
      expect(readHealthIgnore(_held(app, 'l4').extra), {'noTwoStep': entry}, reason: 'a shared login the account can’t edit is not saved');
      expect(app.container.read(localHealthIgnoreProvider), isNot(contains('l4')));
    });
  });

  group('unsecured websites', () {
    testWidgets('"Switch to https" asks first, and edits only the http:// address the finding names', (tester) async {
      final app = await _openHub(tester, [_intranet()]);
      expect(_in(find.byKey(const ValueKey('finding:unsecured:u1')), 'http://intranet.example/login'), findsOneWidget);

      // Cancelling changes nothing
      await tapOn(tester, find.byKey(const ValueKey('https:unsecured:u1')));
      expect(find.text(t('security.https.title')), findsOneWidget);
      expect(find.text(t('security.https.body', {'count': 1})), findsOneWidget);
      await tapOn(tester, find.descendant(of: find.byType(ConfirmDialog), matching: find.text(t('logins.cancel'))));
      expect(
        [for (final rule in _held(app, 'u1').rules) rule.uri],
        ['http://intranet.example/login', 'https://intranet.example/', 'http://intranet.example/never'],
      );

      await tapOn(tester, find.byKey(const ValueKey('https:unsecured:u1')));
      await tapOn(tester, find.descendant(of: find.byType(ConfirmDialog), matching: find.text(t('security.https.confirm'))));

      final rules = _held(app, 'u1').rules;
      expect(
        [for (final rule in rules) rule.uri],
        ['https://intranet.example/login', 'https://intranet.example/', 'http://intranet.example/never'],
      );
      expect(rules[2].match, WebsiteMatch.never, reason: 'a rule that fills nowhere is not switched');
      expect(_report('unsecured'), findsNothing);
      expect(find.text(t('security.https.done')), findsOneWidget);
    });

    testWidgets('a bare host and a local address are never flagged', (tester) async {
      await _openHub(tester, const [
        Login(id: 'b', name: 'Bare', password: 'Hq4#wZ9-rLm2!vT8x', websites: ['intranet.example'], addedAt: _fresh),
        Login(id: 'c', name: 'Router', password: 'Pj7!xK3#nQ8-wD5z', uris: [WebsiteRule('http://192.168.1.1/')], addedAt: _fresh),
      ]);

      expect(_report('unsecured'), findsNothing);
    });

    testWidgets('the login sheet offers the same switch', (tester) async {
      final app = await _openHub(tester, [_intranet()]);

      await tapOn(tester, find.descendant(of: find.byKey(const ValueKey('finding:unsecured:u1')), matching: find.text('Intranet')));
      await tapOn(tester, find.byKey(const ValueKey('login-https')));
      await tapOn(tester, find.descendant(of: find.byType(ConfirmDialog), matching: find.text(t('security.https.confirm'))));

      expect(_held(app, 'u1').rules.first.uri, 'https://intranet.example/login');
    });
  });

  group('inactive two-step login', () {
    testWidgets('links to the site’s documentation, an https:// address from the 2FA Directory list', (tester) async {
      final links = FakeLinks();
      await _openHub(tester, const [_github], overrides: [links.asOverride]);

      await tapOn(tester, find.byKey(const ValueKey('docs:noTwoStep:l4')));

      expect(links.opened.single.scheme, 'https');
      expect(links.opened.single.host, 'docs.github.com');
    });
  });

  group('the exposed password check', () {
    /// Turns the synced check on, and answers this phone's question as [choice] says.
    Future<void> Function(TestApp app) checkOn(DeviceLeakChoice choice) => (app) async {
      await app.controller.changeReportSettings(leakCheck: true);
      app.container.read(deviceLeakAnswerProvider).set(choice);
    };

    testWidgets('is off until it is turned on, and says so with a way to turn it on', (tester) async {
      final pwned = FakePwnedPasswords(leaked: {_shared: 7});
      final app = await _openHub(tester, const [_mail, _forum], overrides: pwned.overrides);

      expect(find.byKey(const ValueKey('exposed-off')), findsOneWidget);
      expect(pwned.requests, isEmpty);

      await tapOn(tester, find.text(t('security.exposed.turnOn')));
      expect(find.text(t('leakCheck.option.hint')), findsOneWidget, reason: 'what is sent, and to whom, before anything is');
      await tapOn(tester, find.descendant(of: find.byType(ConfirmDialog), matching: find.text(t('security.exposed.turnOn'))));

      expect(app.container.read(leakCheckProvider), isTrue);
      expect(app.container.read(deviceLeakChoiceProvider), DeviceLeakChoice.confirmed);
      expect(_report('exposed'), findsOneWidget);
    });

    testWidgets('asks for each distinct password once, five characters at a time, and lists the leaked ones', (tester) async {
      final pwned = FakePwnedPasswords(leaked: {_shared: 7});
      await _openHub(tester, const [_mail, _forum, _github], overrides: pwned.overrides, after: checkOn(DeviceLeakChoice.confirmed));

      expect(pwned.asked.toSet(), {FakePwnedPasswords.prefixOf(_shared), FakePwnedPasswords.prefixOf('Zq8!mW3#rT6-vB1?')});
      expect(pwned.requests, hasLength(2));
      for (final request in pwned.requests) {
        expect(request.headers['Add-Padding'], 'true');
      }
      expect(_report('exposed'), findsOneWidget);
      expect(_in(_report('exposed'), t('security.severity.critical').toUpperCase()), findsOneWidget);
      expect(find.byKey(const ValueKey('finding:exposed:l1')), findsOneWidget);
      expect(find.byKey(const ValueKey('finding:exposed:l2')), findsOneWidget);
      expect(find.byKey(const ValueKey('finding:exposed:l4')), findsNothing);
      expect(_in(find.byKey(const ValueKey('finding:exposed:l1')), t('security.detail.exposed', {'count': 7})), findsOneWidget);
    });

    testWidgets('"Check now" asks again about every password', (tester) async {
      final pwned = FakePwnedPasswords(leaked: {_shared: 7});
      await _openHub(tester, const [_mail], overrides: pwned.overrides, after: checkOn(DeviceLeakChoice.confirmed));
      expect(pwned.requests, hasLength(1));

      await tapOn(tester, find.text(t('security.checkNow')));

      expect(pwned.requests, hasLength(2));
      expect(_report('exposed'), findsOneWidget);
    });

    testWidgets('sends nothing while this phone has not been asked, and starts on "Turn on here"', (tester) async {
      final pwned = FakePwnedPasswords(leaked: {_shared: 7});
      await _openHub(tester, const [_mail], overrides: pwned.overrides, after: checkOn(DeviceLeakChoice.notAsked));

      expect(find.byKey(const ValueKey('leak-confirm')), findsOneWidget);
      expect(pwned.requests, isEmpty);
      expect(_report('exposed'), findsNothing);

      await tapOn(tester, find.byKey(const ValueKey('leak-confirm-on')));

      expect(find.byKey(const ValueKey('leak-confirm')), findsNothing);
      expect(pwned.requests, hasLength(1));
      expect(_report('exposed'), findsOneWidget);
    });

    testWidgets('"Not on this device" sends nothing, and says it is on for the account', (tester) async {
      final pwned = FakePwnedPasswords(leaked: {_shared: 7});
      final app = await _openHub(tester, const [_mail], overrides: pwned.overrides, after: checkOn(DeviceLeakChoice.notAsked));

      await tapOn(tester, find.byKey(const ValueKey('leak-confirm-off')));

      expect(pwned.requests, isEmpty);
      expect(find.byKey(const ValueKey('exposed-declined')), findsOneWidget);
      expect(app.container.read(leakCheckProvider), isTrue);
      expect(
        find.descendant(of: find.byKey(const ValueKey('exposed-declined')), matching: find.text(t('leakCheck.option.hint'))),
        findsOneWidget,
        reason: 'what is sent, and to whom, shows before "Turn on here"',
      );

      // "Turn on here" changes its mind
      await tapOn(
        tester,
        find.descendant(of: find.byKey(const ValueKey('exposed-declined')), matching: find.text(t('security.confirm.turnOn'))),
      );
      expect(pwned.requests, hasLength(1));
    });

    testWidgets('holds nothing of the answers once the vault locks', (tester) async {
      final pwned = FakePwnedPasswords(leaked: {_shared: 7});
      final app = await _openHub(tester, const [_mail, _forum], overrides: pwned.overrides, after: checkOn(DeviceLeakChoice.confirmed));
      expect(_report('exposed'), findsOneWidget);
      // ignore: deprecated_member_use
      expect(app.container.exists(pwnedCountsProvider), isTrue);

      app.controller.lock();
      await tester.pumpAndSettle();

      // ignore: deprecated_member_use
      expect(app.container.exists(pwnedCountsProvider), isFalse);
      // ignore: deprecated_member_use
      expect(app.container.exists(pwnedSessionProvider), isFalse);
    });

    test('keeps the answers by a digest that only its session can make, never by the password', () {
      final session = PwnedSession();
      session.answers[session.digest(_shared)] = 7;
      final answers = PwnedAnswers(byDigest: {session.digest(_shared): 7}, digest: session.digest);

      expect(answers.countOf(_shared), 7);
      expect(answers.countOf('another password'), 0);
      expect(PwnedAnswers.none.countOf(_shared), 0);
      for (final key in session.answers.keys) {
        expect(key, isNot(contains(_shared)));
        expect(key, isNot(sha256.convert(utf8.encode(_shared)).toString()), reason: 'not the unsalted SHA-256 of it');
      }
      expect(PwnedSession().digest(_shared), isNot(session.digest(_shared)), reason: 'each session has a key of its own');
    });

    testWidgets('sends nothing in offline mode, and says so', (tester) async {
      final pwned = FakePwnedPasswords(leaked: {_shared: 7});
      await _openHub(
        tester,
        const [_mail],
        overrides: pwned.overrides,
        before: (app) => app.store.setItem(keyOffline, '{"on":true}'),
        after: checkOn(DeviceLeakChoice.confirmed),
      );

      expect(pwned.requests, isEmpty);
      expect(find.text(t('security.exposed.offline')), findsOneWidget);
    });

    testWidgets('never sends a password a space hides', (tester) async {
      final pwned = FakePwnedPasswords(leaked: {_shared: 7});
      await _openHub(
        tester,
        [_mail.copyWith(spaceId: 'fam')],
        overrides: pwned.overrides,
        after: checkOn(DeviceLeakChoice.confirmed),
      );

      expect(pwned.requests, isEmpty);
      expect(_report('exposed'), findsNothing);
    });

    testWidgets('says when some passwords could not be asked about', (tester) async {
      final pwned = FakePwnedPasswords(down: true);
      await _openHub(tester, const [_mail], overrides: pwned.overrides, after: checkOn(DeviceLeakChoice.confirmed));

      expect(find.text(t('security.exposed.failed')), findsOneWidget);
      expect(_report('exposed'), findsNothing);
    });
  });

  test('this phone’s answer is core’s choice, and no choice is not asked', () {
    expect(DeviceLeakChoice.of(LeakCheckChoice.confirmed), DeviceLeakChoice.confirmed);
    expect(DeviceLeakChoice.of(LeakCheckChoice.declined), DeviceLeakChoice.declined);
    expect(DeviceLeakChoice.of(null), DeviceLeakChoice.notAsked);
  });
}
