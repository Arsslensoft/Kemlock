import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/export/export_sheet.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock/models/otp_account.dart';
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

Future<FakeFiles> _open(WidgetTester tester, {FakeOwnerCheck? ownerCheck}) async {
  final files = FakeFiles();
  await openSheet(
    tester,
    showExportSheet,
    files: files,
    ownerCheck: ownerCheck,
    vault: RecordingVault(accounts: const [_account], logins: const [_login]),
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
    expect(file.name, startsWith('kemlock-logins-'));
    expect(file.name, endsWith('.csv'));
    final text = utf8.decode(file.bytes);
    expect(text, startsWith('folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp'));
    expect(text, contains('hunter2'));
    expect(text, contains('otpauth://totp/'));
    expect(find.text(t('export.plain.done')), findsOneWidget);
  });

  testWidgets('saves the codes as a list of otpauth links', (tester) async {
    final files = await _open(tester);

    await tapOn(tester, find.text(t('export.plain.links')));
    await tapOn(tester, find.byType(AppSwitch));
    await tapOn(tester, find.text(t('export.plaintext.button')));

    final file = files.saved.single;
    expect(file.name, startsWith('kemlock-codes-'));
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
    expect(file.name, startsWith('kemlock-bitwarden-'));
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
