// One renewal of a refresh token on the wire, however many hosts of however many vault openings ask for it at once: a
// server that takes a second use for a stolen session ends it. Keyed by the server's address and the request, which holds
// the token, so it is one account's session on one server.

import 'dart:typed_data';

import 'package:http/http.dart' as http;

typedef _Answer = ({int status, Map<String, String> headers, Uint8List body});

class OneRenewalClient extends http.BaseClient {
  OneRenewalClient(this.inner);

  final http.Client inner;

  /// The renewals out now. None is kept once answered: the answer holds the session's tokens.
  static final _out = <String, Future<_Answer>>{};

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request is! http.Request || !request.url.path.endsWith('/auth/token') || !request.body.contains('"refresh_token"')) {
      return inner.send(request);
    }
    final key = '${request.url}\n${request.body}';
    final answer = await (_out[key] ??= _ask(request).whenComplete(() {
      // A block, so that the removed future isn't returned and waited for by itself
      _out.remove(key);
    }));
    return http.StreamedResponse(
      Stream.value(answer.body),
      answer.status,
      contentLength: answer.body.length,
      headers: answer.headers,
      request: request,
    );
  }

  Future<_Answer> _ask(http.Request request) async {
    final response = await inner.send(request);
    return (status: response.statusCode, headers: response.headers, body: await response.stream.toBytes());
  }

  @override
  void close() => inner.close();
}
