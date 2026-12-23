// Two hosts renewing one token send it once.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kemlock/features/sync/one_renewal_client.dart';

void main() {
  test('a second renewal of the same token gets the first’s answer', () async {
    final answer = Completer<http.Response>();
    var sent = 0;
    final server = MockClient((request) {
      sent++;
      return answer.future;
    });
    final url = Uri.parse('https://kem.example.com/kem/v1/auth/token');
    const body = '{"grantType":"refresh_token","refreshToken":"r1"}';

    final first = OneRenewalClient(server).post(url, body: body);
    final second = OneRenewalClient(server).post(url, body: body);
    answer.complete(http.Response('{"accessToken":"a2"}', 200));

    expect((await first).body, '{"accessToken":"a2"}');
    expect((await second).body, '{"accessToken":"a2"}');
    expect(sent, 1);
    // Nothing is kept: the next one is sent
    await OneRenewalClient(server).post(url, body: body);
    expect(sent, 2);
  });
}
