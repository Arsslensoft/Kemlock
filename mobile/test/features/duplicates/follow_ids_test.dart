// What is stored about duplicates follows an item given a new id.
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/duplicates/follow_ids.dart';

void main() {
  test('a dismissal and a merge record name the new id', () {
    final next = withIdsIn(
      {
        'v': 1,
        'dismissed': ['a|b'],
        'merges': [
          {
            'kept': {'id': 'b'},
            'removed': [
              {'id': 'z'},
            ],
          },
        ],
        'shared': {'a|b': 'server-1'},
      },
      {'b': '0'},
    );

    expect(next, {
      'v': 1,
      'dismissed': ['0|a'],
      'merges': [
        {
          'kept': {'id': '0'},
          'removed': [
            {'id': 'z'},
          ],
        },
      ],
      'shared': {'0|a': 'server-1'},
    });
  });
}
