import 'package:flutter/services.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:kemlock/app/tab_bar.dart';
import 'package:kemlock/features/accounts/account_sheet.dart';
import 'package:kemlock/features/accounts/add_account_sheet.dart';
import 'package:kemlock/features/accounts/service_tile.dart';
import 'package:kemlock/features/generator/generator_sheet.dart';
import 'package:kemlock/features/generator/word_list.dart';
import 'package:kemlock/features/lock/gate_widgets.dart';
import 'package:kemlock/features/logins/login_edit_sheet.dart';
import 'package:kemlock/features/logins/login_inbox.dart';
import 'package:kemlock/features/logins/login_sheet.dart';
import 'package:kemlock/features/settings/prefs.dart';
import 'package:kemlock/features/sync/sync_merge.dart' show Lists;
import 'package:kemlock/features/vault/vault_items.dart';
import 'package:kemlock/models/generated_password.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock/models/otp_account.dart';
import 'package:kemlock/platform/autofill.dart';
import 'package:kemlock/platform/secret_selection.dart';
import 'package:kemlock/ui/ui.dart';
import 'package:kemlock/vault/vault_controller.dart';
import 'package:material_ui/material_ui.dart';

import '../../fakes/fake_clipboard.dart';
import '../../fakes/fake_owner_check.dart';
import '../../flows/flow_kit.dart';
import '../../helpers/app_harness.dart';
import '../../helpers/test_app.dart';
import '../backup/backup_test_kit.dart' show realDirectory;

const _larkspur = Login(
  id: 'l1',
  name: 'Larkspur Mail',
  username: 'ada@example.org',
  password: 'kT9#vq2L-wPz8!mR4x',
  websites: ['larkspur.example'],
  addedAt: 0,
);

const _account = OtpAccount(id: 'a1', issuer: 'Larkspur Mail', label: 'ada@example.org', secret: 'JBSWY3DPEHPK3PXP', addedAt: 0);

void main() {
  Future<TestApp> openLogins(
    WidgetTester tester, {
    List<Login> logins = const [_larkspur],
    List<OtpAccount> accounts = const [],
    List<Override> overrides = const [],
  }) async {
    final app = TestApp();
    await startApp(tester, app, overrides: overrides);
    await createVault(tester);
    final controller = app.container.read(vaultControllerProvider.notifier);
    for (final account in accounts) {
      await controller.addAccount(account);
    }
    // The vault gives an account an id of its own: a login linked to 'a1' is linked to it
    final firstAccount = app.container.read(vaultControllerProvider).accounts.firstOrNull?.id;
    for (final login in logins) {
      await controller.addLogin(login.accountId == 'a1' ? login.copyWith(accountId: firstAccount) : login);
    }
    await tester.pump(const Duration(seconds: 10));
    await tapOn(tester, tab('nav.vault'));
    // An empty vault shows no filters
    if (logins.isNotEmpty) await tapOn(tester, find.byKey(const ValueKey(VaultFilter.logins)));
    return app;
  }

  List<Login> logins(TestApp app) => app.container.read(vaultControllerProvider).logins;
  String accountId(TestApp app) => app.container.read(vaultControllerProvider).accounts.single.id;
  Finder inSheet(Finder finder) => find.descendant(of: find.byType(LoginSheet), matching: finder);
  Finder inEdit(Finder finder) => find.descendant(of: find.byType(LoginEditSheet), matching: finder);

  testWidgets('says the year a password was changed', (tester) async {
    final changed = DateTime(2023, 3, 14).millisecondsSinceEpoch;
    final app = await openLogins(tester);
    // As a sync brings it: a login added here has its password's date set to now
    await app.container
        .read(vaultControllerProvider.notifier)
        .applySynced(Lists(logins: [logins(app).single.copyWith(passwordChangedAt: changed)]));
    await tester.pumpAndSettle();

    await tapOn(tester, find.text('Larkspur Mail'));

    expect(inSheet(find.textContaining(DateFormat.yMMMMd('en').format(DateTime(2023, 3, 14)))), findsOneWidget);
  });

  testWidgets('lists logins under their filter, found by website, with their tags', (tester) async {
    final autofilled = _larkspur.copyWith(
      id: 'l2',
      name: 'Mastodon',
      username: 'ada',
      // A password of its own: a shared one would tag both Reused first
      password: 'Mq4!vX9#tR2-kW7?',
      websites: ['example.social'],
      source: Login.fromAutofill,
    );
    await openLogins(
      tester,
      logins: [
        _larkspur.copyWith(accountId: 'a1'),
        autofilled,
      ],
      accounts: [_account],
    );

    expect(find.text('Larkspur Mail'), findsOneWidget);
    expect(find.text(t('vault.login.tag.code').toUpperCase()), findsOneWidget);
    expect(find.text(t('vault.login.tag.new').toUpperCase()), findsOneWidget);
    expect(find.textContaining('AutoFill'), findsOneWidget);

    await tester.enterText(find.descendant(of: find.byType(SearchField), matching: find.byType(TextField)), 'larkspur.example');
    await tester.pumpAndSettle();
    expect(find.text('Larkspur Mail'), findsOneWidget);
    expect(find.text('Mastodon'), findsNothing);
  });

  testWidgets('shows the code that names the login, as the web vault ties them', (tester) async {
    final app = await openLogins(tester, accounts: [_account]);
    final controller = app.container.read(vaultControllerProvider.notifier);
    final account = app.container.read(vaultControllerProvider).accounts.single;
    await controller.updateAccount(account.copyWith(linkedLoginId: logins(app).single.id));
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    await tapOn(tester, find.text('Larkspur Mail'));

    expect(inSheet(find.byType(CodeDigits)), findsOneWidget);
    expect(inSheet(find.text(t('logins.linkCode'))), findsNothing);
  });

  testWidgets('links a code added from a login to that login', (tester) async {
    final app = await openLogins(
      tester,
      logins: [
        _larkspur.copyWith(name: 'GitHub', websites: ['github.com']),
      ],
      overrides: [realDirectory],
    );
    await tapOn(tester, find.text('GitHub'));
    await tapOn(tester, inSheet(find.text(t('health.login.addCode'))));
    await tapOn(tester, find.text(t('addAccount.tab.manual')));
    Finder field(String id) => find.widgetWithText(TextField, t(id)).last;
    await tester.enterText(field('addAccount.field.issuer'), 'GitHub');
    await tester.enterText(find.descendant(of: find.byType(AddAccountSheet), matching: find.byType(TextField)).at(3), 'JBSWY3DPEHPK3PXP');
    await tester.pump();
    await tapOn(tester, find.text(t('addAccount.add')));

    expect(logins(app).single.accountId, accountId(app));
  });

  testWidgets('does not link a code of the other kind when the one added from a login was already there', (tester) async {
    final app = await openLogins(
      tester,
      logins: [
        _larkspur.copyWith(name: 'GitHub', websites: ['github.com']),
      ],
      accounts: const [
        OtpAccount(id: 'c1', issuer: 'GitHub', label: '', secret: 'JBSWY3DPEHPK3PXP', type: OtpType.hotp, counter: 0, addedAt: 0),
      ],
      overrides: [realDirectory],
    );
    await tapOn(tester, find.text('GitHub'));
    await tapOn(tester, inSheet(find.text(t('health.login.addCode'))));
    await tapOn(tester, find.text(t('addAccount.tab.manual')));
    Finder field(String id) => find.widgetWithText(TextField, t(id)).last;
    await tester.enterText(field('addAccount.field.issuer'), 'GitHub');
    await tester.enterText(find.descendant(of: find.byType(AddAccountSheet), matching: find.byType(TextField)).at(3), 'JBSWY3DPEHPK3PXP');
    await tester.pump();
    await tapOn(tester, find.text(t('addAccount.add')));

    expect(logins(app).single.accountId, isNull);
  });

  testWidgets('does not say AutoFill is on for a login while the phone does not fill from Klavidor', (tester) async {
    final app = await openLogins(tester);
    // Passwords are asked for here, but the phone's own setting is off
    app.container.read(prefsProvider.notifier).update((prefs) => prefs.copyWith(passwords: true));
    await tester.pumpAndSettle();
    await tapOn(tester, find.text('Larkspur Mail'));

    expect(inSheet(find.byType(ServiceTile)), findsOneWidget);
    expect(inSheet(find.text(t('logins.autofill.active'))), findsNothing);
  });

  testWidgets('shows the password only when asked, and copies it to the clipboard that clears', (tester) async {
    final copies = <String>[];
    answerSensitiveCopies(copies.add);
    await openLogins(tester);
    await tapOn(tester, find.text('Larkspur Mail'));

    expect(inSheet(find.text('ada@example.org')), findsOneWidget);
    expect(inSheet(find.text(_larkspur.password!)), findsNothing);
    await tapOn(tester, inSheet(find.byType(RevealPasswordButton)).first);
    expect(inSheet(find.text(_larkspur.password!)), findsOneWidget);

    await tapOn(tester, inSheet(find.byTooltip(t('logins.copy.password'))));
    expect(copies, contains(_larkspur.password));
    expect(find.text(t('logins.copied.password')), findsOneWidget);
  });

  testWidgets('heads the login with its tile, and copies its password with the main button and its code with a tap', (tester) async {
    final copies = <String>[];
    answerSensitiveCopies(copies.add);
    final app = await openLogins(
      tester,
      logins: [_larkspur.copyWith(accountId: 'a1')],
      accounts: [_account],
    );
    app.autofill.current = const AutofillStatus(supported: true, enabled: true, biometrics: true);
    app.container.read(prefsProvider.notifier).update((prefs) => prefs.copyWith(passwords: true));
    await tester.pumpAndSettle();
    await tapOn(tester, find.text('Larkspur Mail'));

    expect(inSheet(find.byType(ServiceTile)), findsOneWidget);
    expect(inSheet(find.text(t('logins.autofill.active'))), findsOneWidget);
    expect(inSheet(find.text(t('logins.autofill.on', {'domain': 'larkspur.example'}))), findsOneWidget);

    await tapOn(tester, inSheet(find.byKey(const ValueKey('login-copy-password'))));
    expect(copies, [_larkspur.password]);
    expect(find.text(t('logins.copied.password')), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();

    final code = tester.widget<CodeDigits>(inSheet(find.byType(CodeDigits))).code;
    await tapOn(tester, inSheet(find.byKey(const ValueKey('login-code'))));
    expect(copies.last, code);
    expect(find.text(t('logins.copied.code')), findsOneWidget);
  });

  testWidgets('asks who it is before showing or copying a password when Settings says so', (tester) async {
    final copies = <String>[];
    answerSensitiveCopies(copies.add);
    final check = FakeOwnerCheck(passes: false);
    const old = 'Old-larkspur-2025';
    final app = await openLogins(
      tester,
      logins: [
        _larkspur.copyWith(previousPasswords: [const PreviousPassword(password: old, until: 0)]),
      ],
      overrides: [check.asOverride],
    );
    app.container.read(prefsProvider.notifier).update((prefs) => prefs.copyWith(askBeforeSecret: true));
    await tapOn(tester, find.text('Larkspur Mail'));
    Finder reveal() => inSheet(find.byType(RevealPasswordButton));

    // Refused, the password and the previous one stay hidden
    await tapOn(tester, reveal().first);
    await tapOn(tester, reveal().last);
    expect(check.reasons, [t('logins.reveal.confirm'), t('logins.reveal.confirm')]);
    expect(inSheet(find.text(_larkspur.password!)), findsNothing);
    expect(inSheet(find.text(old)), findsNothing);

    // Nor is either copied, from its row or from the main button
    final copy = inSheet(find.byTooltip(t('logins.copy.password')));
    final main = inSheet(find.byKey(const ValueKey('login-copy-password')));
    await tapOn(tester, copy.first);
    await tapOn(tester, copy.last);
    await tapOn(tester, main);
    expect(copies, isEmpty);
    expect(check.reasons, hasLength(5));

    check.passes = true;
    await tapOn(tester, copy.first);
    await tapOn(tester, copy.last);
    await tapOn(tester, main);
    expect(copies, [_larkspur.password, old, _larkspur.password]);
    expect(check.reasons, hasLength(8));

    await tapOn(tester, reveal().first);
    expect(inSheet(find.text(_larkspur.password!)), findsOneWidget);
    await tapOn(tester, reveal().last);
    expect(inSheet(find.text(old)), findsOneWidget);
    expect(check.reasons, hasLength(10));

    // One that shows was asked about already, and hiding asks nothing
    await tapOn(tester, main);
    expect(copies, hasLength(4));
    await tapOn(tester, reveal().first);
    expect(inSheet(find.text(_larkspur.password!)), findsNothing);
    expect(check.reasons, hasLength(10));

    // Locked while the question is up, no password is copied: the lock only empties the clipboard
    check.whileAsking = () => app.container.read(vaultControllerProvider.notifier).lock();
    await tapOn(tester, main);
    expect(copies.where((copy) => copy.isNotEmpty), hasLength(4));
  });

  testWidgets('the edit sheet asks before showing the saved password, and not one the person typed', (tester) async {
    final check = FakeOwnerCheck(passes: false);
    final app = await openLogins(tester, overrides: [check.asOverride]);
    app.container.read(prefsProvider.notifier).update((prefs) => prefs.copyWith(askBeforeSecret: true));
    await tapOn(tester, find.text('Larkspur Mail'));
    await tapOn(tester, inSheet(find.text(t('logins.edit'))));
    final password = inEdit(field(t('logins.field.password')));
    bool obscured() => tester.widget<TextField>(password).obscureText;

    await tapOn(tester, inEdit(find.byType(RevealPasswordButton)));
    expect(check.reasons, [t('logins.reveal.confirm')]);
    expect(obscured(), isTrue);

    // Emptied, the field holds only what is typed next
    await tester.enterText(password, '');
    await tester.enterText(password, 'typed-just-now-2026');
    await tester.pump();
    await tapOn(tester, inEdit(find.byType(RevealPasswordButton)));
    expect(check.reasons, hasLength(1));
    expect(obscured(), isFalse);
  });

  testWidgets('adds a login from Add to vault, offering the code found in the vault', (tester) async {
    final app = await openLogins(tester, logins: const [], accounts: [_account]);
    await tapOn(tester, find.descendant(of: find.byType(AppTabBar), matching: find.bySemanticsLabel(t('nav.add'))));
    await tapOn(tester, find.text(t('vault.add.login')));

    await tester.enterText(inEdit(field(t('logins.field.name'))), 'Larkspur Mail');
    await tester.enterText(inEdit(field(t('logins.field.website'))), 'https://Mail.Larkspur.example/login');
    await tester.pump();
    expect(inEdit(find.text(t('logins.code.found', {'name': 'Larkspur Mail'}))), findsOneWidget);
    // Neither a username nor a password yet
    expect(inEdit(find.text(t('logins.needsSecret'))), findsOneWidget);
    expect(tester.widget<FilledButton>(inEdit(find.widgetWithText(FilledButton, t('logins.save')))).onPressed, isNull);

    await tester.enterText(inEdit(field(t('logins.field.username'))), 'ada@example.org');
    await tester.enterText(inEdit(field(t('logins.field.password'))), 'kT9#vq2L-wPz8!mR4x');
    await tester.pump();
    await tapOn(tester, inEdit(find.widgetWithText(FilledButton, t('logins.save'))));

    final added = logins(app).single;
    expect(added.websites, ['mail.larkspur.example']);
    expect(added.accountId, accountId(app));
    expect(added.password, 'kT9#vq2L-wPz8!mR4x');
  });

  testWidgets('keeps the website, username and password typed from the phone’s password manager', (tester) async {
    await openLogins(tester, logins: const []);
    await tapOn(tester, find.descendant(of: find.byType(AppTabBar), matching: find.bySemanticsLabel(t('nav.add'))));
    await tapOn(tester, find.text(t('vault.add.login')));

    for (final id in ['logins.field.website', 'logins.field.username', 'logins.field.password']) {
      // Null keeps it out of autofill, which the empty default doesn't
      expect(tester.widget<TextField>(inEdit(field(t(id)))).autofillHints, isNull, reason: id);
    }
  });

  testWidgets('copies a password selected in the edit sheet to the clipboard that clears, as Copy does', (tester) async {
    final copies = <String>[];
    answerSensitiveCopies(copies.add);
    // What reaches Flutter's plain clipboard
    final plain = <String?>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') plain.add((call.arguments as Map<Object?, Object?>)['text'] as String?);
      if (call.method == 'Clipboard.hasStrings') return {'value': false};
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await openLogins(tester);
    await tapOn(tester, find.text('Larkspur Mail'));
    await tapOn(tester, inSheet(find.text(t('logins.edit'))));
    final password = inEdit(field(t('logins.field.password')));
    // The selection toolbar's Copy and Cut go the same way
    expect(tester.widget<TextField>(password).contextMenuBuilder, secretTextMenu);

    await tapOn(tester, inEdit(find.byType(RevealPasswordButton)));
    // The field may sit below what the sheet shows: brought into view and focused, not tapped at a guess
    await tester.ensureVisible(password);
    await tester.showKeyboard(password);
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();

    expect(copies, [_larkspur.password]);
    expect(plain, isEmpty);
  });

  testWidgets('refuses a website field that isn’t a website', (tester) async {
    await openLogins(tester, logins: const []);
    await tapOn(tester, find.descendant(of: find.byType(AppTabBar), matching: find.bySemanticsLabel(t('nav.add'))));
    await tapOn(tester, find.text(t('vault.add.login')));

    await tester.enterText(inEdit(field(t('logins.field.name'))), 'Bank');
    await tester.enterText(inEdit(field(t('logins.field.website'))), 'my bank');
    await tester.enterText(inEdit(field(t('logins.field.password'))), 'secret');
    await tester.pump();

    expect(inEdit(find.text(t('websiteDialog.invalid'))), findsOneWidget);
    expect(tester.widget<FilledButton>(inEdit(find.widgetWithText(FilledButton, t('logins.save')))).onPressed, isNull);
  });

  testWidgets('a previous password that moved in place of a shown one stays hidden', (tester) async {
    const old = 'Old-larkspur-2025';
    final app = await openLogins(
      tester,
      logins: [
        _larkspur.copyWith(previousPasswords: [const PreviousPassword(password: old, until: 0)]),
      ],
    );
    await tapOn(tester, find.text('Larkspur Mail'));
    await tapOn(tester, inSheet(find.byType(RevealPasswordButton)).last);
    expect(inSheet(find.text(old)), findsOneWidget);

    // As a sync brings another device's change: the password until now goes in front
    final controller = app.container.read(vaultControllerProvider.notifier);
    await controller.updateLogin(logins(app).single.copyWith(password: 'New-larkspur-2026'));
    await tester.pump(const Duration(seconds: 10));

    expect(inSheet(find.text(old)), findsOneWidget);
    expect(inSheet(find.text(_larkspur.password!)), findsNothing);
  });

  testWidgets('a changed password is listed under Previous passwords', (tester) async {
    final app = await openLogins(tester);
    await tapOn(tester, find.text('Larkspur Mail'));
    await tapOn(tester, inSheet(find.text(t('logins.edit'))));

    await tester.enterText(inEdit(field(t('logins.field.password'))), 'new-password-2026');
    await tester.pump();
    await tapOn(tester, inEdit(find.widgetWithText(FilledButton, t('logins.save'))));

    expect(logins(app).single.password, 'new-password-2026');
    expect(logins(app).single.previousPasswords!.single.password, _larkspur.password);
    expect(inSheet(find.text(t('logins.previous').toUpperCase())), findsOneWidget);
  });

  testWidgets('deleting asks first, and Undo brings the login back', (tester) async {
    final app = await openLogins(tester);
    await tapOn(tester, find.text('Larkspur Mail'));
    await tester.scrollUntilVisible(inSheet(find.text(t('logins.delete'))), 200, scrollable: inSheet(find.byType(Scrollable)).first);
    await tapOn(tester, inSheet(find.text(t('logins.delete'))));
    expect(find.text(t('logins.delete.title')), findsOneWidget);
    // It has no code, so nothing is said of one
    expect(find.text(t('logins.delete.body.noCode', {'name': 'Larkspur Mail'})), findsOneWidget);
    await tapOn(tester, find.descendant(of: find.byType(Dialog), matching: find.text(t('logins.delete.confirm'))));

    expect(logins(app), isEmpty);
    await tapOn(tester, find.text(t('app.undo')));
    expect(logins(app).single.id, 'l1');
  });

  testWidgets('an account’s sheet adds the login its code goes with, linked', (tester) async {
    final app = TestApp();
    await startApp(tester, app);
    await createVault(tester);
    await app.container.read(vaultControllerProvider.notifier).addAccount(_account);
    await tester.pump(const Duration(seconds: 10));
    await tapOn(tester, tab('nav.codes'));
    await tapOn(tester, accountRow('Larkspur Mail'));

    final row = find.descendant(of: find.byType(AccountSheet), matching: find.text(t('accountLogin.link')));
    await tester.scrollUntilVisible(
      row,
      200,
      scrollable: find.descendant(of: find.byType(AccountSheet), matching: find.byType(Scrollable)).first,
    );
    await tapOn(tester, row);
    expect(inEdit(find.text('Larkspur Mail')), findsWidgets);
    await tester.enterText(inEdit(field(t('logins.field.password'))), 'secret-one');
    await tester.pump();
    await tapOn(tester, inEdit(find.widgetWithText(FilledButton, t('logins.save'))));

    expect(logins(app).single.accountId, accountId(app));
    expect(logins(app).single.name, 'Larkspur Mail');
  });

  // openspec: add-passwords, task 4.6
  testWidgets('the generator lists what AutoFill generated, to copy or save as a login', (tester) async {
    final copies = <String>[];
    answerSensitiveCopies(copies.add);
    final app = await openLogins(tester);
    final at = DateTime(2026, 11, 19, 9).millisecondsSinceEpoch;
    await app.container.read(vaultControllerProvider.notifier).takeLoginRecords([
      LoginInboxRecord.generated(password: 'Xk9-news-generated', site: 'news.example', at: at),
      LoginInboxRecord.generated(password: 'Qz4-app-generated', at: at + 1),
    ]);
    await tapOn(tester, find.descendant(of: find.byType(AppTabBar), matching: find.bySemanticsLabel(t('nav.add'))));
    await tapOn(tester, find.text(t('vault.add.login')));
    await tapOn(tester, inEdit(find.text(t('generator.open'))));

    Finder inGenerator(Finder finder) => find.descendant(of: find.byType(GeneratorSheet), matching: finder);
    Finder row(String primary) => inGenerator(find.ancestor(of: find.text(primary), matching: find.byType(GroupRow)));
    // Newest first, with the day each was made; the passwords themselves stay hidden
    await tester.ensureVisible(inGenerator(find.text(t('generator.recent').toUpperCase())));
    expect(tester.getTopLeft(row(t('generator.recent.app'))).dy, lessThan(tester.getTopLeft(row('news.example')).dy));
    expect(
      find.descendant(of: row('news.example'), matching: find.text(t('generator.recent.at', {'date': 'November 19'}))),
      findsOneWidget,
    );
    expect(inGenerator(find.text('Xk9-news-generated')), findsNothing);

    await tapOn(tester, find.descendant(of: row('news.example'), matching: find.byTooltip(t('logins.copy.password'))));
    expect(copies, contains('Xk9-news-generated'));

    await tapOn(tester, find.descendant(of: row('news.example'), matching: find.byTooltip(t('generator.recent.save'))));
    final saved = logins(app).firstWhere((login) => login.name == 'news.example');
    expect(saved.password, 'Xk9-news-generated');
    expect(saved.websites, ['news.example']);
    expect(app.container.read(vaultControllerProvider).generated.map((item) => item.password), ['Qz4-app-generated']);
    expect(row('news.example'), findsNothing);
    expect(find.text(t('vault.snack.loginAdded', {'name': 'news.example'})), findsOneWidget);
  });

  testWidgets('copying a username from the generator history says "Username copied"', (tester) async {
    final copies = <String>[];
    answerSensitiveCopies(copies.add);
    final app = await openLogins(tester);
    final at = DateTime(2026, 11, 19, 9).millisecondsSinceEpoch;
    await app.container
        .read(vaultControllerProvider.notifier)
        .rememberGenerated(GeneratedPassword(password: 'word-alias@example.com', at: at, kind: GeneratedKind.username));
    await tapOn(tester, find.descendant(of: find.byType(AppTabBar), matching: find.bySemanticsLabel(t('nav.add'))));
    await tapOn(tester, find.text(t('vault.add.login')));
    await tapOn(tester, inEdit(find.text(t('generator.open'))));
    // The usernames are listed on the Username tab; the Password tab lists passwords only
    await tapOn(tester, find.descendant(of: find.byType(GeneratorSheet), matching: find.text(t('generator.mode.username'))));

    await tapOn(tester, find.descendant(of: find.byType(GeneratorSheet), matching: find.byTooltip(t('logins.copy.username'))));

    expect(copies, contains('word-alias@example.com'));
    expect(find.text(t('logins.copied.username')), findsOneWidget);
  });

  Future<void> enterWebsite(WidgetTester tester) async {
    await tester.enterText(inEdit(field(t('logins.field.website'))), 'https://www.larkspur.example/login');
    await tester.pump();
  }

  testWidgets('Next on the username goes to the password, past the dice between them', (tester) async {
    await openLogins(tester, logins: const []);
    await tapOn(tester, find.descendant(of: find.byType(AppTabBar), matching: find.bySemanticsLabel(t('nav.add'))));
    await tapOn(tester, find.text(t('vault.add.login')));
    await tapOn(tester, inEdit(field(t('logins.field.username'))));
    await tester.testTextInput.receiveAction(TextInputAction.next);
    await tester.pumpAndSettle();

    expect(tester.widget<TextField>(inEdit(field(t('logins.field.password')))).focusNode!.hasFocus, isTrue);
  });

  testWidgets('the username field generates a username, puts it in the field and keeps it in the history', (tester) async {
    final app = await openLogins(
      tester,
      logins: const [],
      overrides: [
        wordListProvider.overrideWith((ref) => const ['alpha', 'bravo']),
      ],
    );
    await tapOn(tester, find.descendant(of: find.byType(AppTabBar), matching: find.bySemanticsLabel(t('nav.add'))));
    await tapOn(tester, find.text(t('vault.add.login')));
    await enterWebsite(tester);
    await tapOn(tester, inEdit(find.byTooltip(t('generator.username.action'))));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text(t('generator.username.use')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(t('generator.username.use')));
    await tester.pumpAndSettle();

    final username = tester.widget<TextField>(inEdit(field(t('logins.field.username')))).controller!.text;
    expect(username, anyOf('alpha', 'bravo'));
    final history = app.container.read(vaultControllerProvider).generated;
    expect(history.single.password, username);
    expect(history.single.isUsername, isTrue);
    expect(history.single.site, 'larkspur.example');
  });
}
