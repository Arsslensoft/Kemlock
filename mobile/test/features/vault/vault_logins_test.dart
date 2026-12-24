// The Vault tab as the app's first page: it starts on Logins, a login's row copies its password, a search covers every kind,
// and a vault with no login starts with the three steps to one.

import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/generator/generator.dart';
import 'package:kemlock/features/import/import_sheet.dart';
import 'package:kemlock/features/logins/login_edit_sheet.dart';
import 'package:kemlock/features/logins/login_sheet.dart';
import 'package:kemlock/features/pgp/pgp_actions.dart';
import 'package:kemlock/features/settings/prefs.dart';
import 'package:kemlock/features/vault/last_used.dart';
import 'package:kemlock/features/vault/vault_items.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock/models/otp_account.dart';
import 'package:kemlock/models/secure_note.dart';
import 'package:kemlock/platform/autofill.dart';
import 'package:kemlock/ui/ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../fakes/fake_autofill.dart';
import '../../fakes/fake_clipboard.dart';
import '../../fakes/fake_owner_check.dart';
import '../../flows/flow_kit.dart';
import '../../helpers/app_harness.dart';
import '../../helpers/test_app.dart';

const _github = Login(id: 'l1', name: 'GitHub', username: 'octocat', password: 'kT9#vq2L-wPz8!mR4x', addedAt: 0);
const _bare = Login(id: 'l2', name: 'Harborlight Bank', username: 'mira.solen', addedAt: 0);
const _note = SecureNote(id: 'n1', title: 'Wi-Fi at home', text: 'behind the bookshelf', addedAt: 0);

void main() {
  /// The app on the Vault tab of a vault holding [logins] and [notes].
  Future<(TestApp, FakeSensitiveClipboard)> open(
    WidgetTester tester, {
    List<Login> logins = const [_github],
    List<SecureNote> notes = const [],
    FakeOwnerCheck? check,
    FakeAutofill? autofill,
  }) async {
    final clipboard = FakeSensitiveClipboard();
    final app = TestApp(autofill: autofill);
    await startApp(tester, app, overrides: [clipboard.asOverride, if (check != null) check.asOverride]);
    await createVault(tester);
    for (final login in logins) {
      await app.controller.addLogin(login);
    }
    for (final note in notes) {
      await app.controller.addNote(note);
    }
    await tester.pump(const Duration(seconds: 10));
    await tapOn(tester, tab('nav.vault'));
    return (app, clipboard);
  }

  Finder row(String title) => find.ancestor(of: find.text(title), matching: find.byType(GroupRow));
  Finder copyIn(String title) => find.descendant(of: row(title), matching: find.byType(IconButton));
  Finder filter(String id) => find.byKey(ValueKey(VaultFilter.values.firstWhere((f) => f.labelId == id)));
  Finder search() => find.descendant(of: find.byType(SearchField), matching: find.byType(TextField));
  final start = find.byKey(const ValueKey('vault-start'));

  testWidgets('says what no backup holds, under the Security row and not in a search, and dismisses it for both tabs', (tester) async {
    final (app, _) = await open(tester);
    for (final issuer in ['Steam', 'Dropbox', 'Proton']) {
      await app.controller.addAccount(OtpAccount(id: issuer, issuer: issuer, label: '', secret: rfcSecret, addedAt: 0));
    }
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 10));
    // The login the vault opened with is in no backup either
    final nudge = find.text(t('accounts.backupNudge', {'count': 4}));

    expect(nudge, findsOneWidget);
    expect(tester.getTopLeft(nudge).dy, greaterThan(tester.getTopLeft(find.byKey(const ValueKey('security-entry'))).dy));
    await tester.enterText(search(), 'git');
    await tester.pumpAndSettle();
    expect(nudge, findsNothing);
    await tester.enterText(search(), '');
    await tester.pumpAndSettle();

    await tapOn(tester, find.byTooltip(t('accounts.backupNudge.dismiss')));
    expect(nudge, findsNothing);
    await tapOn(tester, tab('nav.codes'));
    expect(nudge, findsNothing);
  });

  test('the filter offers Logins first, in the extension’s order, with Keys and All last', () {
    expect(
      [for (final kind in VaultFilter.values) kind.name],
      ['logins', 'passkeys', 'notes', 'cards', 'identities', 'files', 'keys', 'all'],
    );
  });

  testWidgets('starts on Logins under the chip and lock button, and on Logins again once the tab is left', (tester) async {
    await open(tester, notes: [_note]);

    expect(find.text(t('accounts.encrypted')), findsOneWidget);
    expect(find.byTooltip(t('app.tooltip.lockVault')), findsOneWidget);
    expect(find.text(t('vault.section.logins').toUpperCase()), findsOneWidget);
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('Wi-Fi at home'), findsNothing);

    await tapOn(tester, filter('vault.filter.notes'));
    expect(find.text('Wi-Fi at home'), findsOneWidget);
    expect(find.text('GitHub'), findsNothing);

    await tapOn(tester, tab('nav.settings'));
    await tapOn(tester, tab('nav.vault'));
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('Wi-Fi at home'), findsNothing);
  });

  testWidgets('a search covers every kind whichever filter is on, and clearing it returns to the filter', (tester) async {
    await open(tester, notes: [_note]);

    await tester.enterText(search(), 'bookshelf');
    await tester.pumpAndSettle();
    expect(find.text('Wi-Fi at home'), findsOneWidget);
    expect(find.text('GitHub'), findsNothing);
    expect(find.text(t('accounts.section.results').toUpperCase()), findsOneWidget);

    await tester.enterText(search(), '');
    await tester.pumpAndSettle();
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('Wi-Fi at home'), findsNothing);
  });

  testWidgets('searches once typing pauses, and gives the list back at once when the field is emptied', (tester) async {
    await open(tester, notes: [_note]);

    await tester.enterText(search(), 'bookshelf');
    await tester.pump();
    expect(find.text('Wi-Fi at home'), findsNothing);
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('Wi-Fi at home'), findsOneWidget);

    await tester.enterText(search(), '');
    await tester.pump();
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('Wi-Fi at home'), findsNothing);
  });

  testWidgets('a search hides the kind filter and the actions of the Keys filter', (tester) async {
    await open(tester, notes: [_note]);
    await tapOn(tester, filter('vault.filter.keys'));
    final verify = find.byKey(const ValueKey('verify-ssh'));
    expect(find.byType(PgpActionsRow), findsOneWidget);
    expect(verify, findsOneWidget);

    await tester.enterText(search(), 'bookshelf');
    await tester.pumpAndSettle();
    expect(find.byType(SegmentedControl<VaultFilter>), findsNothing);
    expect(find.byType(PgpActionsRow), findsNothing);
    expect(verify, findsNothing);

    await tester.enterText(search(), '');
    await tester.pumpAndSettle();
    expect(find.byType(SegmentedControl<VaultFilter>), findsOneWidget);
    expect(find.byType(PgpActionsRow), findsOneWidget);
  });

  testWidgets('pops in the tags of the rows that rise, and shows the others’ at once', (tester) async {
    final logins = [for (var i = 0; i < 14; i++) Login(id: 'l$i', name: 'Login ${'$i'.padLeft(2, '0')}', password: 'same', addedAt: 0)];
    await open(tester, logins: logins);
    // The rows rise as the page arrives
    await tapOn(tester, tab('nav.codes'));
    await tapOn(tester, tab('nav.vault'));
    Finder popped(String title) => find.descendant(of: row(title), matching: find.byType(PopIn));

    expect(popped('Login 00'), findsOneWidget);
    expect(popped('Login 13'), findsNothing);
    expect(find.descendant(of: row('Login 13'), matching: find.byType(StatusTag)), findsOneWidget);
  });

  testWidgets('builds only the rows in view of a vault of 2,000 logins, and scrolling reaches the last', (tester) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final app = TestApp();
    await tester.runAsync(() async {
      final session = await app.createVault('pw');
      await app.vaultStore.saveLogins([
        for (var i = 0; i < 2000; i++) Login(id: 'l$i', name: 'Login ${'$i'.padLeft(4, '0')}', username: 'user$i', addedAt: 0),
      ], session);
    });
    await app.pump(tester);
    await app.unlock(tester, 'pw');

    expect(find.text('Login 0000'), findsOneWidget);
    expect(find.byType(GroupRow, skipOffstage: false).evaluate().length, lessThan(40));

    await tester.scrollUntilVisible(find.text('Login 1999'), 4000, scrollable: find.byType(Scrollable).first, maxScrolls: 80);
    expect(find.text('Login 1999'), findsOneWidget);
    expect(find.byType(GroupRow, skipOffstage: false).evaluate().length, lessThan(40));
  });

  testWidgets('a row scrolled away and back shows its tag at once', (tester) async {
    final logins = [for (var i = 0; i < 60; i++) Login(id: 'l$i', name: 'Login ${'$i'.padLeft(2, '0')}', password: 'same', addedAt: 0)];
    await open(tester, logins: logins);
    await tapOn(tester, tab('nav.codes'));
    await tapOn(tester, tab('nav.vault'));
    tester.view.physicalSize = const Size(393, 852) * 3;
    await tester.pumpAndSettle();
    final page = Scrollable.of(tester.element(find.text('Login 00'))).position;
    page.jumpTo(page.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(row('Login 00'), findsNothing);

    page.jumpTo(0);
    await tester.pump();

    expect(find.descendant(of: row('Login 00'), matching: find.byType(StatusTag)), findsOneWidget);
    expect(find.descendant(of: row('Login 00'), matching: find.byType(PopIn)), findsNothing);
  });

  testWidgets('a row copies the password, says so, lights up with a check and counts as a use', (tester) async {
    final (app, clipboard) = await open(tester);

    await tester.tap(copyIn('GitHub'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect([for (final copy in clipboard.copies) copy.text], [_github.password]);
    expect(find.text(t('logins.copied.password')), findsOneWidget);
    expect(find.descendant(of: row('GitHub'), matching: find.byIcon(Icons.check_rounded)), findsOneWidget);
    expect(app.container.read(lastUsedProvider), contains('l1'));
    // The row opened nothing
    expect(find.byType(LoginSheet), findsNothing);

    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.descendant(of: row('GitHub'), matching: find.byIcon(Icons.check_rounded)), findsNothing);
  });

  testWidgets('has no copy button for a login with no password, or one whose password a space hides', (tester) async {
    await open(
      tester,
      logins: [
        _bare,
        _github.copyWith(spaceId: 'a-space'),
      ],
    );

    expect(row('Harborlight Bank'), findsOneWidget);
    expect(copyIn('Harborlight Bank'), findsNothing);
    // A space whose chain isn't known hides its passwords
    expect(copyIn('GitHub'), findsNothing);
  });

  testWidgets('asks who it is before copying when Settings says so, and copies nothing for a no', (tester) async {
    final check = FakeOwnerCheck(passes: false);
    final (app, clipboard) = await open(tester, check: check);
    app.container.read(prefsProvider.notifier).update((prefs) => prefs.copyWith(askBeforeSecret: true));
    await tester.pumpAndSettle();

    await tapOn(tester, copyIn('GitHub'));
    expect(check.reasons, [t('logins.reveal.confirm')]);
    expect(clipboard.copies, isEmpty);

    check.passes = true;
    await tapOn(tester, copyIn('GitHub'));
    expect([for (final copy in clipboard.copies) copy.text], [_github.password]);
  });

  testWidgets('copies nothing when the vault locks while being asked', (tester) async {
    final check = FakeOwnerCheck();
    final (app, clipboard) = await open(tester, check: check);
    app.container.read(prefsProvider.notifier).update((prefs) => prefs.copyWith(askBeforeSecret: true));
    await tester.pumpAndSettle();
    check.whileAsking = () => app.controller.lock();

    await tapOn(tester, copyIn('GitHub'));

    expect(check.reasons, hasLength(1));
    expect(clipboard.copies, isEmpty);
  });

  testWidgets('copies nothing when the login is deleted while being asked', (tester) async {
    final check = FakeOwnerCheck();
    final (app, clipboard) = await open(tester, check: check);
    app.container.read(prefsProvider.notifier).update((prefs) => prefs.copyWith(askBeforeSecret: true));
    await tester.pumpAndSettle();
    check.whileAsking = () => app.controller.deleteLogin(app.state.logins.single);

    await tapOn(tester, copyIn('GitHub'));

    expect(clipboard.copies, isEmpty);
  });

  group('a vault that holds nothing', () {
    testWidgets('starts with the three steps, the way to move codes in and the PGP actions, with no search or filter', (tester) async {
      await open(tester, logins: const []);

      expect(start, findsOneWidget);
      expect(find.text('0/3'), findsOneWidget);
      expect(find.text(t('vault.start.none')), findsOneWidget);
      for (final step in ['import', 'autofill', 'login']) {
        expect(find.text(t('vault.start.$step')), findsOneWidget, reason: step);
      }
      expect(find.text(t('vault.start.also').toUpperCase()), findsOneWidget);
      expect(find.byType(PgpActionsRow), findsOneWidget);
      expect(find.byType(SearchField), findsNothing);
      expect(find.byType(SegmentedControl<VaultFilter>), findsNothing);
      // Sends and the Trash stay
      expect(find.byKey(const ValueKey('sends-entry')), findsOneWidget);
      expect(find.byKey(const ValueKey('trash-entry')), findsOneWidget);
    });

    testWidgets('each step opens the screen that does it', (tester) async {
      await open(tester, logins: const []);

      for (final (step, sheet) in [('import', ImportSheet), ('login', LoginEditSheet)]) {
        await tapOn(tester, find.text(t('vault.start.$step')));
        expect(find.byType(sheet), findsOneWidget, reason: step);
        Navigator.of(tester.element(find.byType(sheet))).pop();
        await tester.pumpAndSettle();
      }
      await tapOn(tester, find.text(t('vault.start.autofill')));
      expect(find.text(t('autofill.title')), findsWidgets);
    });

    testWidgets('the add-a-login step opens the form with a password the generator made', (tester) async {
      await open(tester, logins: const []);

      await tapOn(tester, find.text(t('vault.start.login')));

      final password = tester.widget<TextField>(
        find.descendant(of: find.byType(LoginEditSheet), matching: field(t('logins.field.password'))),
      );
      expect(password.controller!.text, hasLength(const PasswordChoices().length));
      expect(password.obscureText, isFalse);
    });

    testWidgets('ticks autofill once the phone fills this vault’s logins from Klavidor', (tester) async {
      final autofill = FakeAutofill(current: const AutofillStatus(supported: true, enabled: true, biometrics: true));
      final (app, _) = await open(tester, logins: const [], autofill: autofill);
      expect(find.text('0/3'), findsOneWidget);

      app.container.read(prefsProvider.notifier).update((prefs) => prefs.copyWith(passwords: true));
      await tester.pumpAndSettle();

      expect(find.text('1/3'), findsOneWidget);
      expect(find.text(t('vault.start.one')), findsOneWidget);
      final ticked = find.descendant(of: find.byKey(const ValueKey('start-autofill')), matching: find.byIcon(Icons.check_rounded));
      expect(ticked, findsOneWidget);
    });

    testWidgets('offers to move codes in only while there are none, and goes to Codes', (tester) async {
      final (app, _) = await open(tester, logins: const []);

      await tapOn(tester, find.text(t('vault.start.codes')));
      expect(location(app), '/accounts');

      await app.controller.addAccount(
        const OtpAccount(id: 'a1', issuer: 'GitHub', label: 'octocat', secret: 'JBSWY3DPEHPK3PXP', addedAt: 0),
      );
      await tester.pump(const Duration(seconds: 10));
      await tapOn(tester, tab('nav.vault'));

      expect(start, findsOneWidget);
      expect(find.text(t('vault.start.codes')), findsNothing);
    });
  });

  testWidgets('a vault with other things and no login keeps search and filter, and shows the steps under Logins alone', (tester) async {
    final (app, _) = await open(tester, logins: const [], notes: [_note]);

    expect(start, findsOneWidget);
    expect(find.byType(SearchField), findsOneWidget);
    expect(find.byType(SegmentedControl<VaultFilter>), findsOneWidget);
    expect(find.text(t('vault.noneOfKind')), findsNothing);
    expect(find.text(t('vault.start.codes')), findsNothing);
    expect(find.byType(PgpActionsRow), findsNothing);

    await tapOn(tester, filter('vault.filter.cards'));
    expect(start, findsNothing);
    expect(find.text(t('vault.noneOfKind')), findsOneWidget);

    await tapOn(tester, filter('vault.filter.logins'));
    await app.controller.addLogin(_github);
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();

    expect(start, findsNothing);
    expect(find.text('GitHub'), findsOneWidget);
  });
}
