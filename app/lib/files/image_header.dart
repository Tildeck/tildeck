import 'dart:typed_data';

const _megapixel = 1000 * 1000;
const _pixelsDecodedInFull = 16 * _megapixel;
const _pixelsDecodedReduced = 1000 * _megapixel;
const mostPixelsOfAnimation = 4 * _megapixel;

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
  String tag(int at) => at + 8 <= file.length ? String.fromCharCodes(file, at, at + 4) : '';
  if (tag(0) != 'RIFF' || tag(8) != 'WEBP') return false;
  var at = 12;
  while (tag(at) == 'VP8X' || tag(at) == 'ICCP') {
    final size = ByteData.sublistView(file).getUint32(at + 4, Endian.little);
    at += 8 + size + size % 2;
  }
  return tag(at) == 'VP8 ';
}
