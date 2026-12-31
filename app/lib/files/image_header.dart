import 'dart:typed_data';

const _pixelsDecodedInFull = 16 << 20;
const _pixelsDecodedReduced = 64 * _pixelsDecodedInFull;
const mostPixelsOfAnimation = _pixelsDecodedInFull ~/ 4;

int mostPixelsToDecode(Uint8List file) =>
    _isJpegReadInOnePass(file) || _isLossyWebp(file) ? _pixelsDecodedReduced : _pixelsDecodedInFull;

bool _isJpegReadInOnePass(Uint8List file) {
  const baselineFrame = 0xc0, scan = 0xda;
  if (file.length < 2 || file[0] != 0xff || file[1] != 0xd8) return false;
  int? colorsInFrame;
  var at = 2;
  while (at + 9 < file.length && file[at] == 0xff) {
    final marker = file[at + 1], length = file[at + 2] << 8 | file[at + 3];
    final hasLength = marker >= 0xc0 && marker != 0xff && (marker < 0xd0 || marker > 0xd9);
    if (!hasLength || length < 2) return false;
    if (marker == scan) return file[at + 4] == colorsInFrame;
    if (marker == baselineFrame) colorsInFrame = file[at + 9];
    at += 2 + length;
  }
  return false;
}

bool _isLossyWebp(Uint8List file) {
  if (file.length < 16) return false;
  String tag(int at) => String.fromCharCodes(file, at, at + 4);
  return tag(0) == 'RIFF' && tag(8) == 'WEBP' && tag(12) == 'VP8 ';
}
