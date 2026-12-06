import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/generator/generator.dart';
import 'package:kemlock/features/logins/login_health.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock/models/website_rule.dart';
import 'package:kemlock_core/features/reports/report_engine.dart';
import 'package:kemlock_core/features/reports/report_input_builder.dart';
import 'package:kemlock_core/models/health_ignore.dart';

import '../../helpers/test_app.dart' show bundledSuffixes, testNow, testReportLists, testStrengthData;

Login _login(
  String id,
  String? password, {
  List<String>? websites,
  List<WebsiteRule>? uris,
  String? accountId,
  bool? codeWarning,
  String? spaceId,
  int? passwordChangedAt,
  Map<String, Object?> extra = const {},
}) => Login(
  id: id,
  name: 'Login $id',
  password: password,
  websites: websites,
  uris: uris,
  accountId: accountId,
  codeWarning: codeWarning,
  spaceId: spaceId,
  passwordChangedAt: passwordChangedAt,
  addedAt: 0,
  extra: extra,
);

/// The warnings core's engine gives [logins], over the data sets that ship with the app, as the app lays them on the logins.
LoginHealth _health(List<Login> logins, {Set<String> hidden = const {}, Map<String, int> pwned = const {}}) {
  final sites = SiteMatcher(suffixes: bundledSuffixes);
  final input = reportInputFromVault(
    logins: logins,
    sites: sites,
    now: testNow.millisecondsSinceEpoch,
    hiddenPasswordIds: hidden,
    pwned: pwned,
    data: testReportLists.toData(sites),
  );
  return LoginHealth.of(report(input, strength: testStrengthData));
}

// docs/security-reports.md, sections 3 and 4: the findings, laid over the logins they name
void main() {
  const strong = 'kT9#vq2L-wPz8!mR4x';

  group('reused', () {
    test('marks every login sharing a password, and names the others', () {
      final health = _health([_login('a', strong), _login('b', strong), _login('c', strong), _login('d', 'Other#Pass9word')]);

      expect(health.idsWith(LoginWarning.reused), ['a', 'b', 'c']);
      expect(health.reusedWith('a'), ['b', 'c']);
      expect(health.reusedWith('d'), isEmpty);
      expect(health.count(LoginWarning.reused), 3);
    });

    test('counts the logins of the vault’s spaces with its own', () {
      final health = _health([_login('mine', strong), _login('shared', strong, spaceId: 'fam')]);

      expect(health.idsWith(LoginWarning.reused), ['mine', 'shared']);
    });

    test('is gone once one of them changes', () {
      expect(_health([_login('a', strong), _login('b', '$strong!')]).count(LoginWarning.reused), 0);
    });

    test('never counts logins without a password, or a password a space hides', () {
      expect(_health([_login('a', null), _login('b', null), _login('c', '')]).isEmpty, isTrue);
      expect(_health([_login('a', strong), _login('b', strong)], hidden: {'b'}).count(LoginWarning.reused), 0);
    });
  });

  group('weak', () {
    test('is an estimator score below 3, the one the meters show', () {
      // The scores are those of core's strength.json: 'summer2024!' 2, 'password' 0, 'Abcdefghij1!' 3
      expect(_health([_login('a', 'summer2024!')]).of('a'), contains(LoginWarning.weak));
      expect(_health([_login('a', 'password')]).of('a'), contains(LoginWarning.weak));
      expect(_health([_login('a', 'Abcdefghij1!')]).of('a'), isNot(contains(LoginWarning.weak)));
    });

    test('counts the login’s own name and username as guessable', () {
      // strength.json: 'larkspur2024' scores 1 with the name and the site as inputs
      final login = Login(
        id: 'l',
        name: 'Larkspur Mail',
        username: 'alex@larkspur.example',
        password: 'larkspur2024',
        websites: const ['larkspur.example'],
        addedAt: 0,
      );
      expect(_health([login]).of('l'), contains(LoginWarning.weak));
    });

    test('never is a password the generator made with its defaults', () {
      for (var i = 0; i < 20; i++) {
        final password = generatePassword(SecureByteSource(), const PasswordChoices());
        expect(_health([_login('a', password)]).of('a'), isNot(contains(LoginWarning.weak)));
      }
    });
  });

  group('exposed', () {
    test('is a password Pwned Passwords counted, and nothing while no count is passed', () {
      expect(_health([_login('a', strong)], pwned: {strong: 42}).idsWith(LoginWarning.breached), ['a']);
      expect(_health([_login('a', strong)]).idsWith(LoginWarning.breached), isEmpty);
    });

    test('skips a password a space hides', () {
      expect(_health([_login('a', strong)], hidden: {'a'}, pwned: {strong: 42}).isEmpty, isTrue);
    });
  });

  group('compromised site', () {
    // Adobe's breach of 2013-10-04 took passwords, and is in the bundled list
    test('is a site breached after the password was set', () {
      final before = DateTime.utc(2010).millisecondsSinceEpoch;
      final after = DateTime.utc(2020).millisecondsSinceEpoch;

      expect(
        _health([
          _login('old', strong, websites: ['adobe.com'], passwordChangedAt: before),
        ]).of('old'),
        {LoginWarning.siteBreached},
      );
      expect(
        _health([
          _login('new', strong, websites: ['adobe.com'], passwordChangedAt: after),
        ]).isEmpty,
        isTrue,
      );
    });

    test('is gone once the person dismissed it for that breach', () {
      final login = _login(
        'old',
        strong,
        websites: ['adobe.com'],
        passwordChangedAt: DateTime.utc(2010).millisecondsSinceEpoch,
        extra: {
          healthIgnoreKey: {
            'compromisedSite': HealthIgnoreEntry(at: DateTime.utc(2025).millisecondsSinceEpoch, context: '2013-10-04').toJson(),
          },
        },
      );

      expect(_health([login]).isEmpty, isTrue);
    });
  });

  group('unsecured', () {
    test('is an explicit http:// address, and only that', () {
      final insecure = _login('a', strong, uris: [const WebsiteRule('http://larkspur.example/login')]);
      final bare = _login('b', strong, websites: ['larkspur.example']);
      final local = _login('c', strong, uris: [const WebsiteRule('http://192.168.1.10/admin')]);
      final never = _login('d', strong, uris: [const WebsiteRule('http://larkspur.example', match: WebsiteMatch.never)]);

      expect(_health([insecure, bare, local, never]).idsWith(LoginWarning.unsecured), ['a']);
    });
  });

  group('without its code', () {
    test('is a site the 2FA Directory lists, with no code linked', () {
      final health = _health([
        _login('gh', strong, websites: ['gist.github.com']),
        _login('linked', strong, websites: ['github.com'], accountId: 'acc'),
        _login('blog', strong, websites: ['larkspur.example']),
        _login('app', strong),
      ]);

      expect(health.idsWith(LoginWarning.noCode), ['gh']);
    });

    test('is not when the person asked not to be warned, as healthIgnore or as the older codeWarning', () {
      final dismissed = _login(
        'a',
        strong,
        websites: ['github.com'],
        extra: {
          healthIgnoreKey: {'noTwoStep': const HealthIgnoreEntry(at: 1).toJson()},
        },
      );
      // Another password, or the two would be one reused finding
      final quiet = _login('b', 'Zq8!mW3#rT6-vB1?', websites: ['github.com'], codeWarning: false);

      expect(_health([dismissed, quiet]).isEmpty, isTrue);
      expect(Login.fromJson(quiet.toJson()).codeWarning, isFalse, reason: 'kept, so it syncs');
    });
  });

  test('counts each kind, and has nothing to say when no login has a warning', () {
    final health = _health(
      [
        _login('a', strong),
        _login('b', strong),
        _login('c', 'summer2024!', websites: ['github.com']),
      ],
      pwned: {'summer2024!': 5},
    );

    // exposed, compromised site, reused, weak, unsecured, no code
    expect([for (final warning in LoginWarning.values) health.count(warning)], [1, 0, 2, 1, 0, 1]);
    expect(_health([_login('a', strong)]).isEmpty, isTrue);
  });
}
