import 'package:flutter/services.dart';

/// A word found in a picture, with the edges of its box in pixels, the origin at the top left.
typedef PictureWord = ({String text, double left, double top, double right, double bottom});

const pictureTextChannel = MethodChannel('com.kemlock.app/picture_text');

/// The lines of text in the picture file at [path], each its words left to right.
Future<List<List<PictureWord>>> readPictureText(String path) async {
  final lines = await pictureTextChannel.invokeListMethod<Object?>('read', {'path': path});
  return [
    for (final line in lines ?? const <Object?>[]) [for (final word in line! as List<Object?>) _word(word! as List<Object?>)],
  ];
}

/// A word as the phone sends it: the text, then left, top, right and bottom.
PictureWord _word(List<Object?> word) => (
  text: word[0]! as String,
  left: (word[1]! as num).toDouble(),
  top: (word[2]! as num).toDouble(),
  right: (word[3]! as num).toDouble(),
  bottom: (word[4]! as num).toDouble(),
);
