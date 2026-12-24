import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/export/export_sheet.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock/models/otp_account.dart';
import 'package:kemlock/models/website_rule.dart';
import 'package:kemlock/ui/ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../fakes/fake_files.dart';
import '../../fakes/fake_owner_check.dart';
import '../../helpers/test_app.dart';
import 'transfer_harness.dart';

const _account = OtpAccount(id: 'acc', issuer: 'GitHub', label: 'octocat', secret: 'JBSWY3DPEHPK3PXP', addedAt: 0);
const _login = Login(id: 'l1', name: 'GitHub', username: 'octocat', password: 'hunter2', accountId: 'acc', addedAt: 0);

/// Whether the button labelled [label] is switched off.
bool _disabled(WidgetTester tester, String label) {
  final button = find.ancestor(of: find.text(label), matching: find.bySubtype<FilledButton>());
  return tester.widget<FilledButton>(button).onPressed == null;
}

Future<FakeFiles> _open(WidgetTester tester, {FakeOwnerCheck? ownerCheck, List<Login> logins = const [_login]}) async {
  final files = FakeFiles();
  await openSheet(
    tester,
    showExportSheet,
    files: files,
    ownerCheck: ownerCheck,
    vault: RecordingVault(accounts: const [_account], logins: logins),
  );
  await tapOn(tester, find.text(t('export.plain.row.button')));
  return files;
}

void main() {
  testWidgets('writes nothing until the person has said the file is not encrypted, then saves the logins as a CSV', (tester) async {
    final files = await _open(tester);

    expect(find.text(t('export.plain.warning')), findsOneWidget);
    expect(_disabled(tester, t('export.plaintext.button')), isTrue);
    expect(files.saved, isEmpty);

    await tapOn(tester, find.byType(AppSwitch));
    expect(_disabled(tester, t('export.plaintext.button')), isFalse);
    await tapOn(tester, find.text(t('export.plaintext.button')));

    final file = files.saved.single;
    expect(file.name, startsWith('klavidor-logins-'));
    expect(file.name, endsWith('.csv'));
    final text = utf8.decode(file.bytes);
    expect(text, startsWith('folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp'));
    expect(text, contains('hunter2'));
    expect(text, contains('otpauth://totp/'));
    expect(find.text(t('export.plain.done')), findsOneWidget);
  });

  testWidgets('says how many website rules the CSV cannot hold, before and after saving, and writes only the sites that fill', (
    tester,
  ) async {
    const busy = Login(
      id: 'l2',
      name: 'Busy',
      username: 'ada',
      password: 'p4ss',
      uris: [
        WebsiteRule('example.com'),
        WebsiteRule('bank.example.org', match: WebsiteMatch.never),
        WebsiteRule(r'^https://pay\.example\.net/', match: WebsiteMatch.regularExpression),
      ],
      addedAt: 0,
    );
    final files = await _open(tester, logins: const [_login, busy]);

    expect(find.text(t('export.plain.csv.rules', {'count': 2})), findsOneWidget);

    await tapOn(tester, find.byType(AppSwitch));
    await tapOn(tester, find.text(t('export.plaintext.button')));

    final text = utf8.decode(files.saved.single.bytes);
    expect(text, contains('example.com'));
    expect(text, isNot(contains('bank.example.org')));
    expect(text, isNot(contains('pay.example')));
    expect(find.text(t('export.plain.done')), findsOneWidget);
    expect(find.text(t('export.plain.csv.rules', {'count': 2})), findsOneWidget, reason: 'the result still says what was left out');
  });

  testWidgets('says nothing of website rules when the CSV holds them all', (tester) async {
    await _open(tester);
    expect(find.byKey(const ValueKey('csv-left-out-rules')), findsNothing);
  });

  testWidgets('says nothing of the CSV’s website rules on the other formats', (tester) async {
    const never = Login(
      id: 'l3',
      name: 'Never',
      username: 'ada',
      password: 'p4ss',
      uris: [WebsiteRule('bank.example.org', match: WebsiteMatch.never)],
      addedAt: 0,
    );
    await _open(tester, logins: const [never]);
    expect(find.byKey(const ValueKey('csv-left-out-rules')), findsOneWidget);

    await tapOn(tester, find.text(t('export.plain.bitwarden')));

    expect(find.byKey(const ValueKey('csv-left-out-rules')), findsNothing);
  });

  testWidgets('saves the codes as a list of otpauth links', (tester) async {
    final files = await _open(tester);

    await tapOn(tester, find.text(t('export.plain.links')));
    await tapOn(tester, find.byType(AppSwitch));
    await tapOn(tester, find.text(t('export.plaintext.button')));

    final file = files.saved.single;
    expect(file.name, startsWith('klavidor-codes-'));
    expect(file.name, endsWith('.txt'));
    final text = utf8.decode(file.bytes);
    expect(text, startsWith('otpauth://totp/'));
    expect(text, contains('secret=JBSWY3DPEHPK3PXP'));
  });

  testWidgets('saves a Bitwarden JSON that Bitwarden’s own layout holds the login in', (tester) async {
    final files = await _open(tester);

    await tapOn(tester, find.text(t('export.plain.bitwarden')));
    await tapOn(tester, find.byType(AppSwitch));
    await tapOn(tester, find.text(t('export.plaintext.button')));

    final file = files.saved.single;
    expect(file.name, startsWith('klavidor-bitwarden-'));
    expect(file.name, endsWith('.json'));
    final json = jsonDecode(utf8.decode(file.bytes)) as Map<String, Object?>;
    expect(json['encrypted'], false);
    final item = (json['items']! as List<Object?>).single! as Map<String, Object?>;
    expect(item['name'], 'GitHub');
    expect((item['login']! as Map<String, Object?>)['password'], 'hunter2');
  });

  testWidgets('saves nothing when the person does not pass the owner check', (tester) async {
    final ownerCheck = FakeOwnerCheck(passes: false);
    final files = await _open(tester, ownerCheck: ownerCheck);

    await tapOn(tester, find.byType(AppSwitch));
    await tapOn(tester, find.text(t('export.plaintext.button')));

    expect(ownerCheck.reasons, isNotEmpty);
    expect(files.saved, isEmpty);
    expect(find.text(t('export.plain.done')), findsNothing);
  });
}
