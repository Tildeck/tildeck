final _invisibleControls = RegExp(
  '[\u0000-\u0008\u000e-\u001f\u007f-\u009f\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069\ufeff]',
);

final _controlKeys = RegExp('[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f-\u009f]');

String withoutControlKeys(String text) => text.replaceAll(_controlKeys, '');

String withoutControls(String text) {
  const mostCharacters = 256;
  final line = text.replaceAll(RegExp(r'[\t-\r\u0085\u2028\u2029]+'), ' ').replaceAll(_invisibleControls, '').trim();
  return line.length <= mostCharacters ? line : String.fromCharCodes(line.runes.take(mostCharacters));
}
