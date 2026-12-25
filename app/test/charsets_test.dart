import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/charsets.dart';

Future<String> read(TerminalCharset charset, List<int> bytes) => charset.decode(Stream.value(bytes)).join();

void main() {
  const samples = {
    TerminalCharset.utf8: ('\u05e9 \u20ac', [0xd7, 0xa9, 0x20, 0xe2, 0x82, 0xac]),
    TerminalCharset.latin1: ('caf\u00e9', [0x63, 0x61, 0x66, 0xe9]),
    TerminalCharset.windows1252: ('\u20ac \u201c\u00e9\u201d', [0x80, 0x20, 0x93, 0xe9, 0x94]),
    TerminalCharset.iso8859x15: ('\u20ac \u0153', [0xa4, 0x20, 0xbd]),
    TerminalCharset.cp850: ('\u00e9\u00f1\u00a9 \u2554\u2550\u2557', [0x82, 0xa4, 0xb8, 0x20, 0xc9, 0xcd, 0xbb]),
    TerminalCharset.cp437: ('\u00e9\u00f1 \u2554\u2550\u2561', [0x82, 0xa4, 0x20, 0xc9, 0xcd, 0xb5]),
    TerminalCharset.windows1255: ('\u05e9\u05dc\u05d5\u05dd \u20aa', [0xf9, 0xec, 0xe5, 0xed, 0x20, 0xa4]),
    TerminalCharset.iso8859x8: ('\u05e9\u05dc\u05d5\u05dd \u00f7', [0xf9, 0xec, 0xe5, 0xed, 0x20, 0xba]),
    TerminalCharset.windows1251: ('\u041f\u0440\u0438\u0432\u0435\u0442', [0xcf, 0xf0, 0xe8, 0xe2, 0xe5, 0xf2]),
    TerminalCharset.koi8r: ('\u041f\u0440\u0438\u0432\u0435\u0442', [0xf0, 0xd2, 0xc9, 0xd7, 0xc5, 0xd4]),
    TerminalCharset.koi8u: ('\u0407\u0436\u0430\u043a', [0xb7, 0xd6, 0xc1, 0xcb]),
    TerminalCharset.iso8859x5: ('\u041f\u0440\u0438\u0432\u0435\u0442', [0xbf, 0xe0, 0xd8, 0xd2, 0xd5, 0xe2]),
    TerminalCharset.cp866: ('\u041f\u0440\u0438 \u2554', [0x8f, 0xe0, 0xa8, 0x20, 0xc9]),
    TerminalCharset.windows1250: ('\u0141\u00f3d\u017a \u20ac', [0xa3, 0xf3, 0x64, 0x9f, 0x20, 0x80]),
    TerminalCharset.iso8859x2: ('\u0141\u00f3d\u017a', [0xa3, 0xf3, 0x64, 0xbc]),
    TerminalCharset.cp852: ('\u0141\u00f3d\u017a \u2554', [0x9d, 0xa2, 0x64, 0xab, 0x20, 0xc9]),
    TerminalCharset.windows1253: ('\u0393\u03b5\u03b9\u03ac \u20ac', [0xc3, 0xe5, 0xe9, 0xdc, 0x20, 0x80]),
    TerminalCharset.iso8859x7: ('\u0393\u03b5\u03b9\u03ac', [0xc3, 0xe5, 0xe9, 0xdc]),
    TerminalCharset.windows1254: ('\u015eifre \u0130', [0xde, 0x69, 0x66, 0x72, 0x65, 0x20, 0xdd]),
    TerminalCharset.iso8859x9: ('\u015eifre \u0130', [0xde, 0x69, 0x66, 0x72, 0x65, 0x20, 0xdd]),
    TerminalCharset.windows1257: ('\u0100\u017euols', [0xc2, 0xfe, 0x75, 0x6f, 0x6c, 0x73]),
    TerminalCharset.iso8859x13: ('\u0100\u017euols', [0xc2, 0xfe, 0x75, 0x6f, 0x6c, 0x73]),
    TerminalCharset.windows1256: ('\u0633\u0644\u0627\u0645 \u20ac', [0xd3, 0xe1, 0xc7, 0xe3, 0x20, 0x80]),
    TerminalCharset.iso8859x6: ('\u0633\u0644\u0627\u0645', [0xd3, 0xe4, 0xc7, 0xe5]),
  };

  for (final MapEntry(key: charset, value: (text, bytes)) in samples.entries) {
    test('${charset.label} is read and written', () async {
      expect(await read(charset, bytes), text);
      expect(charset.encode(text), bytes);
    });
  }

  test('every character set is in the samples', () => expect(samples.keys, TerminalCharset.values));

  test('what a character set lacks is sent as a question mark', () {
    for (final charset in TerminalCharset.values.skip(1)) {
      expect(charset.encode('a\u4e2d\u{1f600}\ufffdb'), 'a???b'.codeUnits, reason: charset.label);
    }
  });

  test('plain text and control bytes are the same in all of them', () async {
    final ascii = [for (var i = 0; i < 0x80; i++) i];
    for (final charset in TerminalCharset.values) {
      expect(await read(charset, ascii), String.fromCharCodes(ascii), reason: charset.label);
      expect(charset.encode(String.fromCharCodes(ascii)), ascii, reason: charset.label);
    }
  });

  test('a UTF-8 character split between two reads stays one', () async {
    expect(
      await TerminalCharset.utf8
          .decode(
            Stream.fromIterable([
              [0xd7],
              [0xa9],
            ]),
          )
          .join(),
      '\u05e9',
    );
  });
}
