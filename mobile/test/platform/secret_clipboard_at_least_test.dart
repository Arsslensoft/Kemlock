// A copy meant to be pasted elsewhere stays long enough to get there.
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/platform/secret_clipboard.dart';

import '../fakes/fake_clipboard.dart';

void main() {
  test('an invitation outlasts a short clipboard delay, and a longer or no delay stands', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final channel = FakeSensitiveClipboard();
    Duration? chosen = const Duration(seconds: 10);
    final clipboard = SecretClipboard(() => chosen, channel: channel);
    addTearDown(clipboard.dispose);
    const atLeast = Duration(minutes: 2);

    await clipboard.copy('invite', atLeast: atLeast);
    chosen = const Duration(minutes: 5);
    await clipboard.copy('invite', atLeast: atLeast);
    chosen = null;
    await clipboard.copy('invite', atLeast: atLeast);

    expect([for (final copy in channel.copies) copy.seconds], [120, 300, null]);
  });
}
