// Flutter's accessibility guidelines on the main pages: every control can be hit with a finger (48 by 48 on Android, 44 by 44 on
// iOS), every one has a label a screen reader can say, and text is readable against what is behind it, in both schemes.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/cards/card_sheet.dart';
import 'package:kemlock/features/generator/generator_sheet.dart';
import 'package:kemlock/features/generator/word_list.dart';
import 'package:kemlock/features/identities/identity_sheet.dart';
import 'package:kemlock/features/logins/login_sheet.dart';
import 'package:kemlock/models/identity.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock/models/otp_account.dart';
import 'package:kemlock/models/payment_card.dart';
import 'package:material_ui/material_ui.dart';

import '../features/vault/vault_kit.dart';
import '../flows/flow_kit.dart';
import '../helpers/app_harness.dart';
import '../helpers/test_app.dart';

const _account = OtpAccount(id: 'gh', issuer: 'GitHub', label: 'octocat', secret: rfcSecret, addedAt: 0);
const _login = Login(
  id: 'l1',
  name: 'Larkspur Mail',
  username: 'ada@example.org',
  password: 'hunter2-first',
  websites: ['larkspur.example'],
  tags: ['mail'],
  addedAt: 0,
);
const _card = PaymentCard(id: 'c1', name: 'Visa', cardholder: 'Ada Lovelace', number: '4111111111111111', addedAt: 0);
const _identity = Identity(id: 'i1', name: 'Me', givenName: 'Ada', familyName: 'Lovelace', email: 'ada@example.org', addedAt: 0);

/// The four guidelines, each named for its failure message.
final _tapGuidelines = {
  'Android tap targets (48)': androidTapTargetGuideline,
  'iOS tap targets (44)': iOSTapTargetGuideline,
  'labelled tap targets': labeledTapTargetGuideline,
};

/// Opens the app unlocked with something in each tab, in [brightness].
Future<TestApp> _open(WidgetTester tester, {Brightness brightness = Brightness.dark}) async {
  useTallPhone(tester);
  tester.platformDispatcher.platformBrightnessTestValue = brightness;
  addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
  final app = TestApp();
  await tester.runAsync(() => app.createVault('pw'));
  await app.pump(tester);
  return app;
}

Future<TestApp> _unlocked(WidgetTester tester, {Brightness brightness = Brightness.dark}) async {
  final app = await _open(tester, brightness: brightness);
  await app.unlock(tester, 'pw');
  await app.controller.addAccount(_account);
  await app.controller.addLogin(_login);
  await app.controller.addCard(_card);
  await app.controller.addIdentity(_identity);
  await tester.pumpAndSettle();
  return app;
}

/// Checks the tap target and label guidelines of what is on screen.
Future<void> _meetsTapGuidelines(WidgetTester tester) async {
  final semantics = tester.ensureSemantics();
  for (final MapEntry(:key, :value) in _tapGuidelines.entries) {
    await expectLater(tester, meetsGuideline(value), reason: key);
  }
  semantics.dispose();
}

/// Checks that the text on screen is readable against what is behind it.
Future<void> _meetsContrast(WidgetTester tester) async {
  final semantics = tester.ensureSemantics();
  await expectLater(tester, meetsGuideline(textContrastGuideline));
  semantics.dispose();
}

void main() {
  group('the lock screen', () {
    testWidgets('has targets a finger can hit, and labels', (tester) async {
      await _open(tester);

      await _meetsTapGuidelines(tester);
    });

    for (final brightness in Brightness.values) {
      testWidgets('is readable in the ${brightness.name} scheme', (tester) async {
        await _open(tester, brightness: brightness);

        await _meetsContrast(tester);
      });
    }
  });

  group('the Codes tab', () {
    testWidgets('has targets a finger can hit, and labels', (tester) async {
      await _unlocked(tester);

      await _meetsTapGuidelines(tester);
    });

    for (final brightness in Brightness.values) {
      testWidgets('is readable in the ${brightness.name} scheme', (tester) async {
        await _unlocked(tester, brightness: brightness);

        await _meetsContrast(tester);
      });
    }
  });

  group('the Vault tab', () {
    testWidgets('has targets a finger can hit, and labels', (tester) async {
      await _unlocked(tester);
      await tapOn(tester, tab('nav.vault'));

      await _meetsTapGuidelines(tester);
    });

    for (final brightness in Brightness.values) {
      testWidgets('is readable in the ${brightness.name} scheme', (tester) async {
        await _unlocked(tester, brightness: brightness);
        await tapOn(tester, tab('nav.vault'));

        await _meetsContrast(tester);
      });
    }
  });

  group('the item sheets', () {
    for (final (name, sheet, row) in [
      ('a login', LoginSheet, 'Larkspur Mail'),
      ('a card', CardSheet, 'Visa'),
      ('an identity', IdentitySheet, 'Me'),
    ]) {
      testWidgets('$name has targets a finger can hit, and labels', (tester) async {
        await _unlocked(tester);
        await tapOn(tester, tab('nav.vault'));
        await showKinds(tester);
        await tapOn(tester, find.text(row));
        expect(find.byType(sheet), findsOneWidget);

        await _meetsTapGuidelines(tester);
      });

      testWidgets('$name is readable in both schemes', (tester) async {
        for (final brightness in Brightness.values) {
          await _unlocked(tester, brightness: brightness);
          await tapOn(tester, tab('nav.vault'));
          await showKinds(tester);
          await tapOn(tester, find.text(row));

          await _meetsContrast(tester);
        }
      });
    }

    testWidgets('an account has targets a finger can hit, and labels', (tester) async {
      await _unlocked(tester);
      await tapOn(tester, tab('nav.codes'));
      await tapOn(tester, accountRow('GitHub'));
      expect(accountSheet, findsOneWidget);

      await _meetsTapGuidelines(tester);
    });
  });

  group('Settings', () {
    testWidgets('has targets a finger can hit, and labels', (tester) async {
      await _unlocked(tester);
      await tapOn(tester, tab('nav.settings'));

      await _meetsTapGuidelines(tester);
    });

    for (final brightness in Brightness.values) {
      testWidgets('is readable in the ${brightness.name} scheme', (tester) async {
        await _unlocked(tester, brightness: brightness);
        await tapOn(tester, tab('nav.settings'));

        await _meetsContrast(tester);
      });
    }
  });

  group('the generator', () {
    final words = parseWordList(File(effWordListAsset).readAsStringSync());

    Future<void> openGenerator(WidgetTester tester, Brightness brightness) async {
      useTallPhone(tester);
      await pumpScreen(
        tester,
        brightness: brightness,
        Scaffold(
          body: Builder(
            builder: (context) => FilledButton(onPressed: () => showGeneratorSheet(context), child: const Text('open')),
          ),
        ),
        overrides: [wordListProvider.overrideWith((ref) => words)],
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byType(GeneratorSheet), findsOneWidget);
    }

    testWidgets('has targets a finger can hit, and labels', (tester) async {
      await openGenerator(tester, Brightness.dark);

      await _meetsTapGuidelines(tester);
    });

    for (final brightness in Brightness.values) {
      testWidgets('is readable in the ${brightness.name} scheme', (tester) async {
        await openGenerator(tester, brightness);

        await _meetsContrast(tester);
      });
    }
  });
}
