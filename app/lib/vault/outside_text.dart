final _invisibleControls = RegExp(
  '[\u0000-\u0008\u000e-\u001f\u007f-\u009f\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069\ufeff]',
);

final _lineBreaksAndTabs = RegExp('[\t-\r\u0085\u2028\u2029]+');

final _drawnAsNothing = RegExp(
  r'(?![\u200c\u200d\ufe00-\ufe0f])[\p{Cc}\p{Default_Ignorable_Code_Point}\ufff9-\ufffb]',
  unicode: true,
);

final _joinersAfterAscii = RegExp(r'(?<![^\x00-\x7f])[\u200c\u200d\ufe00-\ufe0f]+', unicode: true);

final _controlKeys = RegExp('[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f-\u009f]');

String withoutControlKeys(String text) => text.replaceAll(_controlKeys, '');

String visibleCommand(String command) => command
    .replaceAll(_lineBreaksAndTabs, ' ')
    .replaceAll(_drawnAsNothing, '')
    .replaceAll(_joinersAfterAscii, '')
    .trim();

String withoutControls(String text) {
  const mostCharacters = 256;
  final line = text.replaceAll(_lineBreaksAndTabs, ' ').replaceAll(_invisibleControls, '').trim();
  return line.length <= mostCharacters ? line : String.fromCharCodes(line.runes.take(mostCharacters));
}
