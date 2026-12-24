import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/charsets.dart';

Future<String> read(TerminalCharset charset, List<int> bytes) => charset.decode(Stream.value(bytes)).join();

void main() {
  const samples = {
    TerminalCharset.utf8: ('\u05e9 \u20ac', [0xd7, 0xa9, 0x20, 0xe2, 0x82, 0xac]),
    TerminalCharset.latin1: ('caf\u00e9', [0x63, 0x61, 0x66, 0xe9]),
    TerminalCharset.windows1252: ('\u20ac \u201c\u00e9\u201d', [0x80, 0x20, 0x93, 0xe9, 0x94]),
    TerminalCharset.cp850: ('\u00e9\u00f1\u00a9 \u2554\u2550\u2557', [0x82, 0xa4, 0xb8, 0x20, 0xc9, 0xcd, 0xbb]),
    TerminalCharset.cp437: ('\u00e9\u00f1 \u2554\u2550\u2561', [0x82, 0xa4, 0x20, 0xc9, 0xcd, 0xb5]),
    TerminalCharset.windows1255: ('\u05e9\u05dc\u05d5\u05dd \u20aa', [0xf9, 0xec, 0xe5, 0xed, 0x20, 0xa4]),
    TerminalCharset.iso8859x8: ('\u05e9\u05dc\u05d5\u05dd \u00f7', [0xf9, 0xec, 0xe5, 0xed, 0x20, 0xba]),
    TerminalCharset.windows1251: ('\u041f\u0440\u0438\u0432\u0435\u0442', [0xcf, 0xf0, 0xe8, 0xe2, 0xe5, 0xf2]),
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
