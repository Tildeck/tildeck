import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/files/line_ends.dart';

void main() {
  String edited(String text, String Function(String plain) edit) =>
      LineEnds.of(text).restore(edit(LineEnds.plain(text)));

  test('unchanged text keeps every line end it had', () {
    for (final text in [
      '',
      'a',
      'a\n',
      'a\r\nb\r\n',
      '#!/bin/sh\necho a\r\necho b\n',
      'a\rb\n',
      'a\rb\r',
      '\n\r\n\r\n\n',
    ]) {
      expect(edited(text, (plain) => plain), text, reason: text.codeUnits.toString());
    }
  });

  test('lines that did not change keep their ends; new and changed ones take the usual one', () {
    const script = '#!/bin/sh\none\ntwo\r\nthree\nfour\r\nfive\n';
    expect(
      edited(script, (plain) => plain.replaceFirst('one', 'one\nadded').replaceFirst('five', '5')),
      '#!/bin/sh\none\nadded\ntwo\r\nthree\nfour\r\n5\n',
    );
    expect(edited(script, (plain) => plain.replaceFirst('three\n', '')), '#!/bin/sh\none\ntwo\r\nfour\r\nfive\n');
    expect(edited(script, (_) => ''), '');
    expect(edited(script, (_) => 'x\ny'), 'x\ny');
  });

  test('a file with one kind keeps to it', () {
    expect(edited('a\r\nb\r\n', (_) => 'x\ny\n'), 'x\r\ny\r\n');
    expect(edited('a\rb\r', (_) => 'x\ny\n'), 'x\ry\r');
    expect(LineEnds.of('a\r\nb\r\n').mixed, isFalse);
    expect(LineEnds.of('a\r\nb\n').mixed, isTrue);
  });
}
