import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/security/security_actions.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock/models/website_rule.dart';
import 'package:kemlock_core/features/reports/report_types.dart';

Finding _twoStep(Object? documentation) =>
    Finding(kind: FindingKind.noTwoStep, itemIds: const ['l'], detail: {'domain': 'example.com', 'documentation': documentation});

void main() {
  group('switching to https', () {
    test('moves only the http:// addresses the finding names, keeping each rule’s number and keys', () {
      const rules = [
        WebsiteRule('http://a.example/login'),
        WebsiteRule('HTTP://B.example/Path', match: WebsiteMatch.startsWith, extra: {'note': 1}),
        WebsiteRule('http://c.example/never', match: WebsiteMatch.never),
        WebsiteRule('https://d.example/'),
        WebsiteRule('e.example'),
      ];

      final next = switchedToHttps(rules, ['http://a.example/login', ' http://b.example/path ', 'http://c.example/never'])!;

      expect(next[0].uri, 'https://a.example/login');
      expect(next[1].uri, 'https://B.example/Path', reason: 'the rest of the address keeps its case');
      expect(next[1].match, WebsiteMatch.startsWith);
      expect(next[1].extra, {'note': 1});
      // A rule the finding names that fills nowhere is switched too, so the engine alone decides what is named
      expect(next[2].uri, 'https://c.example/never');
      expect(next[2].match, WebsiteMatch.never);
      expect(next[3].uri, 'https://d.example/');
      expect(next[4].uri, 'e.example');
    });

    test('leaves a rule alone that the finding does not name, and gives null when nothing changes', () {
      const rules = [WebsiteRule('http://a.example/'), WebsiteRule('http://b.example/')];

      expect(
        [
          for (final rule in switchedToHttps(rules, ['http://a.example/'])!) rule.uri,
        ],
        ['https://a.example/', 'http://b.example/'],
      );
      expect(switchedToHttps(rules, const []), isNull);
      expect(switchedToHttps(rules, ['https://a.example/']), isNull);
    });

    test('never touches a bare host or an address that is only http:// in the middle', () {
      const rules = [WebsiteRule('http.example'), WebsiteRule('https://x.example/?next=http://y.example')];

      expect(switchedToHttps(rules, ['http.example', 'https://x.example/?next=http://y.example']), isNull);
    });

    test('edits the login’s rules, and the hosts follow from them', () {
      const login = Login(id: 'l', name: 'L', uris: [WebsiteRule('http://a.example/login'), WebsiteRule('https://b.example/')], addedAt: 0);

      final next = loginSwitchedToHttps(login, ['http://a.example/login']);

      expect([for (final rule in next.rules) rule.uri], ['https://a.example/login', 'https://b.example/']);
      expect(next.websites, ['a.example', 'b.example']);
      expect(identical(loginSwitchedToHttps(login, const []), login), isTrue);
    });
  });

  group('the two-step documentation link', () {
    test('opens only as a plain https:// address', () {
      expect(twoStepDocumentation(_twoStep('https://example.com/help/2fa')), Uri.parse('https://example.com/help/2fa'));
      for (final bad in [
        'http://example.com/help',
        'javascript:alert(1)',
        'intent://example.com#Intent;scheme=https;end',
        'https://user:pass@example.com/',
        'https:///no-host',
        'example.com/help',
        '',
        null,
        42,
      ]) {
        expect(twoStepDocumentation(_twoStep(bad)), isNull, reason: '$bad');
      }
    });
  });

  test('the finding’s addresses are the ones its detail lists, text only', () {
    final finding = Finding(
      kind: FindingKind.unsecured,
      itemIds: const ['l'],
      detail: {
        'uris': ['http://a.example/', 7, 'http://b.example/'],
      },
    );

    expect(unsecuredUris(finding), ['http://a.example/', 'http://b.example/']);
  });
}
