import 'dart:convert';
import 'dart:typed_data';

enum DnsType {
  a(1),
  ptr(12),
  srv(33);

  const DnsType(this.code);

  final int code;
}

typedef DnsQuestion = (String name, DnsType type);

class DnsRecord {
  const DnsRecord(this.name, this.type, {this.target = '', this.port = 0});

  final String name;
  final DnsType type;
  final String target;
  final int port;
}

Uint8List dnsQuery(int id, List<DnsQuestion> questions) {
  const internet = 1;
  final out = BytesBuilder();
  void number(int value) => out.add([value >> 8 & 0xff, value & 0xff]);
  number(id);
  number(0);
  number(questions.length);
  number(0);
  number(0);
  number(0);
  for (final (name, type) in questions) {
    for (final label in name.split('.')) {
      final bytes = utf8.encode(label);
      out
        ..addByte(bytes.length)
        ..add(bytes);
    }
    out.addByte(0);
    number(type.code);
    number(internet);
  }
  return out.takeBytes();
}

List<DnsRecord> dnsRecords(Uint8List message) {
  final records = <DnsRecord>[];
  try {
    final reader = _Reader(message)..at = 4;
    final questions = reader.number();
    final answers = reader.number() + reader.number() + reader.number();
    for (var i = 0; i < questions; i++) {
      reader
        ..name()
        ..at += 4;
    }
    for (var i = 0; i < answers; i++) {
      final name = reader.name();
      final code = reader.number();
      reader.at += 6;
      final length = reader.number();
      final end = reader.at + length;
      final type = DnsType.values.where((t) => t.code == code).firstOrNull;
      switch (type) {
        case DnsType.a when length == 4:
          records.add(DnsRecord(name, type!, target: message.sublist(reader.at, end).join('.')));
        case DnsType.ptr:
          records.add(DnsRecord(name, type!, target: reader.name()));
        case DnsType.srv:
          reader.at += 4;
          final port = reader.number();
          records.add(DnsRecord(name, type!, port: port, target: reader.name()));
        default:
          break;
      }
      reader.at = end;
    }
  } on RangeError {
    return records;
  }
  return records;
}

class _Reader {
  _Reader(this.message);

  final Uint8List message;
  int at = 0;

  int number() {
    final value = message[at] << 8 | message[at + 1];
    at += 2;
    return value;
  }

  String name() {
    const pointer = 0xc0, mostJumps = 32;
    final labels = <String>[];
    var position = at;
    int? afterName;
    for (var jumps = 0; jumps < mostJumps;) {
      final length = message[position];
      if (length == 0) {
        at = afterName ?? position + 1;
        return labels.join('.');
      }
      if (length & pointer == pointer) {
        afterName ??= position + 2;
        position = (length & ~pointer) << 8 | message[position + 1];
        jumps++;
        continue;
      }
      labels.add(utf8.decode(message.sublist(position + 1, position + 1 + length), allowMalformed: true));
      position += 1 + length;
    }
    throw RangeError('a name that points at itself');
  }
}
