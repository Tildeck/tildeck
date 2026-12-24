import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/mosh/ocb.dart';
import 'package:tildeck/mosh/prediction.dart';
import 'package:tildeck/mosh/screen.dart';
import 'package:tildeck/mosh/start.dart';
import 'package:tildeck/mosh/transport.dart';
import 'package:tildeck/mosh/wire.dart';
import 'package:xterm/xterm.dart';

final _key = Uint8List.fromList(List.generate(16, (i) => i * 7));

class _Server {
  final _ocb = AesOcb(_key);
  final _fragments = Fragments();
  int _sequence = 0;

  Uint8List _part(int field, List<int> content) => Uint8List.fromList([field << 3 | 2, content.length, ...content]);

  List<Uint8List> say({
    required int from,
    required int to,
    int ack = 0,
    int throwaway = 0,
    String text = '',
    int version = 2,
    int now = 0,
    int? reply,
    int? sequence,
  }) => [
    for (final part in _fragments.split(
      Instruction(
        oldNum: from,
        newNum: to,
        ackNum: ack,
        throwawayNum: throwaway,
        version: version,
        diff: text.isEmpty ? Uint8List(0) : _part(1, _part(2, _part(4, utf8.encode(text)))),
      ).encode(),
    ))
      Packet(
        sequence: (sequence ?? _sequence++) | 1 << 63,
        timestamp: now & 0xffff,
        reply: reply,
        payload: part,
      ).seal(_ocb),
  ];

  Instruction hear(List<Uint8List> datagrams) {
    Uint8List? message;
    for (final datagram in datagrams) {
      final nonce = Uint8List(12)..setRange(4, 12, datagram);
      final plain = _ocb.open(nonce, Uint8List.sublistView(datagram, 8))!;
      message = _heard.join(Uint8List.sublistView(plain, 4));
    }
    return Instruction.decode(message!);
  }

  final _heard = Fragments();
}

void main() {
  late _Server server;
  late List<HostState> states;
  late MoshTransport client;

  setUp(() {
    server = _Server();
    states = [];
    client = MoshTransport(_key, now: 0, onState: states.add);
  });

  void deliver(List<Uint8List> datagrams, int now) {
    for (final d in datagrams) {
      client.receive(d, now);
    }
  }

  KeysEvent keys(String text) => KeysEvent(utf8.encode(text));

  group('sending', () {
    test('keys that come together leave together, and are sent again until acknowledged', () {
      client
        ..add(keys('l'), 0)
        ..add(keys('s'), 2);
      expect(client.poll(2), isEmpty);
      final first = server.hear(client.poll(8));
      expect((first.oldNum, first.newNum), (0, 1));
      expect(first.diff, encodeUserEvents([keys('ls')]));

      expect(client.nextAt, 8 + 1000 + 100);
      final again = server.hear(client.poll(client.nextAt));
      expect((again.oldNum, again.newNum), (0, 1));
      expect(again.diff, first.diff);

      deliver(server.say(from: 0, to: 0, ack: 1), 1200);
      client.add(keys('x'), 2000);
      final next = server.hear(client.poll(client.nextAt));
      expect((next.oldNum, next.newNum, next.throwawayNum), (1, 2, 1));
      expect(next.diff, encodeUserEvents([keys('x')]));
    });

    test('a quiet session says something every three seconds', () {
      expect(client.nextAt, 3000);
      expect(client.poll(3000), hasLength(1));
      expect(client.nextAt, 6000);
    });

    test('output is acknowledged within a tenth of a second', () {
      client.poll(3000);
      deliver(server.say(from: 0, to: 1, text: 'hi'), 3500);
      expect(client.nextAt, 3600);
      expect(server.hear(client.poll(3600)).ackNum, 1);
      expect(client.nextAt, 6600);
    });

    test('the time a datagram waited here is not counted as the network', () {
      deliver(server.say(from: 0, to: 0, now: 5000), 100);
      final datagram = client.poll(3000).isEmpty ? null : 'sent';
      expect(datagram, 'sent');
      client.receive(server.say(from: 0, to: 0, reply: 3000).single, 3080);
      expect(client.rtt, 80);
    });

    test('waiting for an answer is counted from the first message without one', () {
      expect(client.unansweredFor(2900), 0);
      client.poll(3000);
      client.poll(6000);
      expect(client.unansweredFor(7000), 4000);
      deliver(server.say(from: 0, to: 0, ack: 1), 7100);
      expect(client.unansweredFor(7200), 1200);
      deliver(server.say(from: 0, to: 0, ack: 2), 7300);
      expect(client.unansweredFor(7400), 0);
    });

    test('the end is told until it is acknowledged', () {
      client.close(10);
      expect(server.hear(client.poll(10)).newNum, shutdownState);
      expect(client.closeAcknowledged, isFalse);
      expect(server.hear(client.poll(client.nextAt)).newNum, shutdownState);
      deliver(server.say(from: 0, to: 0, ack: shutdownState), 500);
      expect(client.closeAcknowledged, isTrue);
    });
  });

  group('receiving', () {
    test('a damaged, foreign, or own datagram changes nothing', () {
      final datagram = server.say(from: 0, to: 1, text: 'hi').single;
      client
        ..receive(Uint8List.fromList(datagram)..[20] ^= 1, 10)
        ..receive(Uint8List(5), 10)
        ..receive(client.poll(3000).single, 3000);
      expect(client.heard, isFalse);
      expect(states, isEmpty);
      client.receive(datagram, 3001);
      expect(states.single.change.text, 'hi');
    });

    test('a state is taken once, and never after a newer one', () {
      final first = server.say(from: 0, to: 1, text: 'one');
      final second = server.say(from: 0, to: 2, text: 'two');
      deliver(second, 1);
      deliver(first, 2);
      deliver(second, 3);
      expect([for (final s in states) s.newNum], [2]);
    });

    test('a change from a state that is not here waits for one that is', () {
      deliver(server.say(from: 4, to: 5, text: 'lost'), 1);
      expect(states, isEmpty);
      deliver(server.say(from: 0, to: 5, text: 'whole'), 2);
      expect(states.single.newNum, 5);
    });

    test('a server that hears nothing does not make the kept states grow', () {
      for (var state = 1; state <= 500; state++) {
        deliver(server.say(from: state == 1 ? 0 : state - 1, to: state, text: 'x'), state);
      }
      expect(states, hasLength(500));
      expect(states.last.kept, hasLength(lessThan(40)));
      expect(states.last.kept, containsAll(<int>[0, 499, 500]));
    });

    test('a small datagram that unpacks to a huge message is refused', () {
      final bomb = zlib.encode(Uint8List(64 * 1024 * 1024));
      expect(() => Instruction.decode(Uint8List.fromList(bomb)), throwsFormatException);
    });

    test('another version of the protocol is told apart', () {
      deliver(server.say(from: 0, to: 1, version: 3), 1);
      expect(client.incompatible, isTrue);
      expect(states, isEmpty);
    });

    test('a message in several datagrams, in any order', () {
      final fragments = Fragments();
      final message = Uint8List.fromList(List.generate(5000, (i) => i * 31 & 0xff));
      final parts = Fragments().split(message);
      expect(parts.length, 5);
      for (final part in parts.reversed.take(4)) {
        expect(fragments.join(part), isNull);
      }
      expect(fragments.join(parts.first), message);
    });
  });

  group('the screen', () {
    late Terminal terminal;
    late ServerScreen server;

    void change(int from, int to, String text, {(int, int)? size}) {
      server
        ..apply(
          HostChange(text: text, size: size),
          from: from,
          to: to,
          keep: [0, 1, 2, 3],
        )
        ..showOn(terminal);
    }

    setUp(() {
      terminal = Terminal()
        ..write('\x1b[?1049h')
        ..resize(20, 4);
      terminal.onResize = (_, _, _, _) => server.showOn(terminal);
      server = ServerScreen(terminal);
      change(0, 0, '', size: (20, 4));
    });

    List<String> rows() => [
      for (var y = 0; y < terminal.viewHeight; y++) terminal.buffer.lines[y].getText().trimRight(),
    ];

    test('a change from an older state than the one shown draws over that state', () {
      change(0, 1, '\x1b[1;1Hfirst\x1b[2;1H\x1b[31mred');
      change(1, 2, '\x1b[1;1H\x1b[0mXXXXX\x1b[3;1Hthird\x1b[?25l');
      expect(rows(), ['XXXXX', 'red', 'third', '']);
      change(1, 3, 'der');
      expect(rows(), ['first', 'redder', '', '']);
      expect(terminal.cursorVisibleMode, isTrue);
      expect(terminal.buffer.lines[1].getForeground(5), terminal.buffer.lines[1].getForeground(0));
    });

    test('output for the old size while the window is smaller is whole when the window returns', () {
      change(0, 1, '\x1b[1;1Hone\r\ntwo\r\nthree\r\nfour');
      terminal.resize(5, 2);
      expect(rows(), ['three', 'four']);
      change(1, 2, '\x1b[1;1Hfirst line here\x1b[4;5H, five');
      expect(rows(), ['three', 'four,']);
      terminal.resize(20, 4);
      expect(rows(), ['first line here', 'two', 'three', 'four, five']);
      expect((terminal.buffer.cursorX, terminal.buffer.cursorY), (10, 3));
    });

    test('a new size from the server applies to the states made after it', () {
      change(0, 1, '\x1b[4;1Hlast');
      change(1, 2, '\x1b[6;1Hlower', size: (20, 6));
      terminal.resize(20, 6);
      expect(rows()[5], 'lower');
      change(1, 3, '\x1b[9;1Hstill last');
      expect(server.terminal.viewHeight, 4);
      expect(rows().sublist(3), ['still last', '', '']);
    });

    test('a line that wrapped is still one line', () {
      change(0, 1, '\x1b[1;1H${'x' * 25}');
      expect([for (var y = 0; y < 3; y++) terminal.buffer.lines[y].isWrapped], [false, true, false]);
    });

    test('a bell from the server rings', () {
      var rings = 0;
      ServerScreen(Terminal(onBell: () => rings++)).apply(const HostChange(text: '\x07'), from: 0, to: 1, keep: [1]);
      expect(rings, 1);
    });

    test('a title, a copied text and a link reach the window', () {
      final got = <Object>[];
      final window = Terminal(onTitleChange: got.add, onPrivateOSC: (code, arguments) => got.add([code, ...arguments]))
        ..write('\x1b]8;;https://before.example\x07before\x1b]8;;\x07');
      ServerScreen(window)
        ..apply(
          const HostChange(
            text: '\x1b]0;build\x07\x1b]52;c;aGk=\x07\x1b[1;1H\x1b]8;;https://example.com/a\x07here\x1b]8;;\x07',
          ),
          from: 0,
          to: 1,
          keep: [1],
        )
        ..showOn(window);
      expect(got, [
        'build',
        ['52', 'c', 'aGk='],
      ]);
      expect(window.linkAt(const CellOffset(1, 0)), 'https://example.com/a');
      expect(window.linkAt(const CellOffset(5, 0)), isNull);
    });

    test('text below the cursor tells a program that fills the screen from a prompt', () {
      change(0, 1, '\x1b[1;1Houtput\r\n\$ ls');
      expect(server.hasTextBelowCursor, isFalse);
      change(1, 2, '\x1b[1;1H\x1b[2Jtext\x1b[2;1H~\x1b[1;3H');
      expect(server.hasTextBelowCursor, isTrue);
      change(2, 3, '\x1b[1;1H\x1b[2J${'x' * 25}\x1b[1;3H');
      expect(server.hasTextBelowCursor, isFalse, reason: 'the rest of the same line');
    });

    test('the last screen stays above what comes next', () {
      final window = Terminal()
        ..resize(20, 4)
        ..write('before')
        ..write('\x1b[?1049h\x1b[2J\x1b[H\x1b[31mred\x1b[0m\r\n${'y' * 25}');
      keepScreenInScrollback(window);
      window.write('after');
      expect(window.isUsingAltBuffer, isFalse);
      final lines = window.buffer.lines;
      final text = [for (var y = 0; y < lines.length; y++) lines[y].getText().trimRight()];
      expect(text, ['before', 'red', 'y' * 20, 'y' * 5, 'after']);
      expect(lines[3].isWrapped, isTrue);
      expect(lines[1].getForeground(0), isNot(lines[0].getForeground(0)));
    });
  });

  group('typing ahead', () {
    late Terminal terminal;
    late ServerScreen server;
    late TypingPredictor predictor;
    var state = 0;

    void draw() {
      server.showOn(terminal);
      predictor.draw(terminal);
    }

    void output(String text) {
      server.apply(
        HostChange(text: text),
        from: state,
        to: state + 1,
        keep: [state + 1],
      );
      state++;
    }

    setUp(() {
      state = 0;
      terminal = Terminal();
      server = ServerScreen(terminal);
      output(r'$ ');
      predictor = TypingPredictor(server.terminal);
      draw();
    });

    String line() => terminal.buffer.currentLine.getText().trimRight();

    void type(String text, int stateNum, {double rtt = 200}) {
      predictor.typed(text, stateNum: stateNum, rtt: rtt, now: 0);
      draw();
    }

    void answer(String text, int? echoAck, {double rtt = 200}) {
      output(text);
      predictor.answered(echoAck, rtt: rtt, now: 0);
      draw();
    }

    test('starts once the server has echoed a character, and only when the network is slow', () {
      type('l', 1);
      expect(line(), r'$');
      answer('l', 1);
      type('s', 2);
      expect(line(), r'$ ls');
      type('\x7f', 3);
      expect(line(), r'$ l');
      expect(terminal.buffer.cursorX, 3);
    });

    test('a fast network shows only what the server draws', () {
      type('l', 1, rtt: 5);
      answer('l', 1, rtt: 5);
      type('s', 2, rtt: 5);
      expect(line(), r'$ l');
    });

    test('a password that is not echoed never shows', () {
      type('l', 1);
      answer('l', 1);
      type('\r', 2);
      answer('\r\nPassword:', 2);
      type('s', 3);
      type('e', 4);
      expect(line(), 'Password:');
      answer('', 4);
      type('c', 5);
      expect(line(), 'Password:');
    });

    test('a password asked for right after a confirmed key never shows', () {
      type('l', 1);
      answer('l', 1);
      type('y', 2);
      answer('y Password: ', 2);
      type('s', 3);
      expect(line(), r'$ ly Password:');
      answer('', 3);
      type('e', 4);
      expect(line(), r'$ ly Password:');
    });

    test('a prompt that appears while keys are on their way takes back what was shown', () {
      type('l', 1);
      answer('l', 1);
      type('ab', 2);
      expect(line(), r'$ lab');
      answer('\r\nPassword: ', null);
      expect(line(), 'Password:');
      type('c', 3);
      expect(line(), 'Password:');
    });

    test('an echo that arrives before it is acknowledged keeps the rest shown', () {
      type('l', 1);
      answer('l', 1);
      type('s', 2);
      type('x', 3);
      answer('s', null);
      expect(line(), r'$ lsx');
      type('y', 4);
      expect(line(), r'$ lsxy');
    });

    test('typing over text is left to the server, and deleting stops at the prompt', () {
      type('l', 1);
      answer('l', 1);
      answer('\x1b[1;1H', null);
      type('x', 2);
      expect(line(), r'$ l');
      answer('', 2);
      type('\x7f', 3);
      expect(line(), r'$ l');
    });
  });

  test('the line that says where mosh-server waits', () {
    const key = '4NeCCgvZFe2RnPgrcU1PQw';
    final server = readMoshConnect('Welcome\r\n\r\nMOSH CONNECT 60001 $key\r\n\r\nmosh-server detached\r\n')!;
    expect(server.port, 60001);
    expect(base64.encode(server.key), '$key==');
    expect(readMoshConnect('MOSH CONNECT 60001 short'), isNull);
    expect(readMoshConnect('MOSH CONNECT 70000 $key'), isNull);
    expect(readMoshConnect('mosh-server: command not found'), isNull);
  });
}
