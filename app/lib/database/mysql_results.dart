import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:mysql_dart/mysql_protocol.dart';

import 'database_connection.dart';

enum _Next { result, column, endOfColumns, row }

class MysqlResults extends StreamTransformerBase<Uint8List, Uint8List> {
  RunOutput? _output;
  var _next = _Next.result;
  var _columnsLeft = 0;
  var _columns = <MySQLColumnDefinitionPacket>[];
  final _unread = BytesBuilder(copy: false);
  final _split = BytesBuilder();

  int warnings = 0;
  bool inTransaction = false;

  void listen(RunOutput output) {
    _output = output;
    _next = _Next.result;
    warnings = 0;
  }

  void rest() => _output = null;

  @override
  Stream<Uint8List> bind(Stream<Uint8List> stream) =>
      stream.map((chunk) => _output == null ? chunk : _withoutRows(chunk)).where((data) => data.isNotEmpty);

  static const _header = 4;
  static const _longestPacket = 0xffffff;
  var _wanted = _header;

  Uint8List _withoutRows(Uint8List chunk) {
    _unread.add(chunk);
    if (_unread.length < _wanted) return Uint8List(0);
    final data = _unread.takeBytes();
    final passedOn = BytesBuilder();
    var start = 0;
    while (true) {
      final left = data.length - start;
      final length = left < _header ? 0 : data[start] | data[start + 1] << 8 | data[start + 2] << 16;
      _wanted = _header + length;
      if (left < _wanted) break;
      final packet = Uint8List.sublistView(data, start, start + _wanted);
      final body = Uint8List.sublistView(packet, _header);
      start += _wanted;
      if (length == _longestPacket || _split.isNotEmpty) {
        _split.add(body);
        if (length < _longestPacket) _hear(_split.takeBytes());
      } else if (_hear(body)) {
        passedOn.add(packet);
      }
    }
    if (start < data.length) _unread.add(data.sublist(start));
    return passedOn.takeBytes();
  }

  static const _ok = 0x00;
  static const _endOfRows = 0xfe;
  static const _error = 0xff;
  static const _longestEndOfRows = 8;

  bool _hear(Uint8List packet) {
    final output = _output!;
    final first = packet.first;
    switch (_next) {
      case _Next.result || _Next.endOfColumns || _Next.row when first == _error:
        final error = MySQLPacketError.decode(packet);
        output.message(DatabaseMessage(messageOf('Error', '${error.errorCode}', error.errorMessage), isError: true));
      case _Next.result when first == _ok:
        final fields = _Fields(packet, 1);
        final affected = fields.number();
        fields.number();
        _finish(status: fields.two(), warnings: fields.two());
        output.finish(fields.isAtEnd ? '' : utf8.decode(fields.value()!, allowMalformed: true), affected: affected);
      case _Next.result:
        _columns = [];
        _columnsLeft = _Fields(packet).number();
        _next = _Next.column;
      case _Next.column:
        _columns.add(MySQLColumnDefinitionPacket.decode(packet));
        if (--_columnsLeft == 0) _next = _Next.endOfColumns;
      case _Next.endOfColumns:
        output.startTable([
          for (final column in _columns) (name: column.name, isNumber: _numbers.contains(column.type.intVal)),
        ]);
        _next = _Next.row;
      case _Next.row when first == _endOfRows && packet.length <= _longestEndOfRows:
        final fields = _Fields(packet, 1);
        final warnings = fields.two();
        _finish(status: fields.two(), warnings: warnings);
        output.finish('');
      case _Next.row:
        final fields = _Fields(packet);
        output.row([for (final column in _columns) _shown(column, fields.value(), output.limits.bytesInCell)]);
        return false;
    }
    return true;
  }

  static const _transactionIsOpen = 0x0001;

  void _finish({required int status, required int warnings}) {
    inTransaction = status & _transactionIsOpen != 0;
    this.warnings = warnings;
    _next = _Next.result;
  }

  static String messageOf(String level, String code, String text) => '$level $code: $text';

  static const _numbers = {
    mysqlColumnTypeDecimal,
    mysqlColumnTypeNewDecimal,
    mysqlColumnTypeTiny,
    mysqlColumnTypeShort,
    mysqlColumnTypeInt24,
    mysqlColumnTypeLong,
    mysqlColumnTypeLongLong,
    mysqlColumnTypeFloat,
    mysqlColumnTypeDouble,
  };

  static const _binaryCharset = 63;
  static const _mayBeBinary = {
    mysqlColumnTypeBit,
    mysqlColumnTypeTinyBlob,
    mysqlColumnTypeBlob,
    mysqlColumnTypeMediumBlob,
    mysqlColumnTypeLongBlob,
    mysqlColumnTypeVarChar,
    mysqlColumnTypeVarString,
    mysqlColumnTypeString,
    mysqlColumnTypeGeometry,
  };

  static Uint8List? _shown(MySQLColumnDefinitionPacket column, Uint8List? value, int most) =>
      value == null || column.charset != _binaryCharset || !_mayBeBinary.contains(column.type.intVal)
      ? value
      : _hexadecimal(value, most);

  static const _digits = [48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 65, 66, 67, 68, 69, 70];

  static Uint8List _hexadecimal(Uint8List value, int most) {
    final length = min(value.length, most ~/ 2);
    final text = Uint8List(2 + 2 * length)..setAll(0, const [48, 120]);
    for (var i = 0; i < length; i++) {
      text[2 + 2 * i] = _digits[value[i] >> 4];
      text[3 + 2 * i] = _digits[value[i] & 0xf];
    }
    return text;
  }
}

class _Fields {
  _Fields(this._packet, [this._at = 0]);

  final Uint8List _packet;
  int _at;

  static const _null = 0xfb;
  static const _bytesOfLength = {0xfc: 2, 0xfd: 3, 0xfe: 8};

  bool get isAtEnd => _at >= _packet.length;

  int two() => _little(2);

  int number() {
    final first = _packet[_at++];
    if (first < _null) return first;
    return _little(_bytesOfLength[first] ?? (throw const FormatException('not a number')));
  }

  Uint8List? value() {
    if (_packet[_at] == _null) {
      _at++;
      return null;
    }
    final length = number();
    return Uint8List.sublistView(_packet, _at, _at += length);
  }

  int _little(int bytes) {
    var number = 0;
    for (var i = 0; i < bytes; i++) {
      number |= _packet[_at++] << 8 * i;
    }
    return number;
  }
}
