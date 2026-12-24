import 'dart:typed_data';

enum SerialParity {
  none,
  odd,
  even,
  mark,
  space;

  String get letter => name[0].toUpperCase();
}

enum SerialStopBits {
  one('1'),
  onePointFive('1.5'),
  two('2');

  const SerialStopBits(this.label);

  final String label;
}

enum SerialFlow { none, hardware, software }

class SerialSettings {
  const SerialSettings({
    this.dataBits = 8,
    this.parity = SerialParity.none,
    this.stopBits = SerialStopBits.one,
    this.flow = SerialFlow.none,
  });

  final int dataBits;
  final SerialParity parity;
  final SerialStopBits stopBits;
  final SerialFlow flow;

  static const usual = SerialSettings();
  static const dataBitChoices = [5, 6, 7, 8];

  static List<SerialStopBits> stopBitChoices(int dataBits) => [
    SerialStopBits.one,
    dataBits == 5 ? SerialStopBits.onePointFive : SerialStopBits.two,
  ];

  String get label => '$dataBits${parity.letter}${stopBits.label}';

  SerialSettings copyWith({int? dataBits, SerialParity? parity, SerialStopBits? stopBits, SerialFlow? flow}) {
    final bits = dataBits ?? this.dataBits;
    final stop = stopBits ?? this.stopBits;
    return SerialSettings(
      dataBits: bits,
      parity: parity ?? this.parity,
      stopBits: stopBitChoices(bits).contains(stop) ? stop : stopBitChoices(bits).last,
      flow: flow ?? this.flow,
    );
  }

  Map<String, Object?>? toJson() => this == usual
      ? null
      : {'data_bits': dataBits, 'parity': parity.name, 'stop_bits': stopBits.name, 'flow': flow.name};

  static SerialSettings fromJson(Map<String, dynamic>? json) {
    if (json == null) return usual;
    final dataBits = json['data_bits'];
    return SerialSettings(
      dataBits: dataBitChoices.contains(dataBits) ? dataBits as int : usual.dataBits,
      parity: SerialParity.values.asNameMap()[json['parity']] ?? usual.parity,
      flow: SerialFlow.values.asNameMap()[json['flow']] ?? usual.flow,
    ).copyWith(stopBits: SerialStopBits.values.asNameMap()[json['stop_bits']]);
  }

  void writeTo(ByteData dcb, int baudRate) {
    const binary = 1, checkParity = 1 << 1, waitForCts = 1 << 2, dtrOn = 1 << 4;
    const xOnOffOut = 1 << 8, xOnOffIn = 1 << 9, rtsOn = 1 << 12, rtsHandshake = 2 << 12;
    dcb
      ..setUint32(4, baudRate, Endian.little)
      ..setUint32(
        8,
        binary |
            dtrOn |
            (parity == SerialParity.none ? 0 : checkParity) |
            switch (flow) {
              SerialFlow.none => rtsOn,
              SerialFlow.hardware => waitForCts | rtsHandshake,
              SerialFlow.software => rtsOn | xOnOffOut | xOnOffIn,
            },
        Endian.little,
      )
      ..setUint8(18, dataBits)
      ..setUint8(19, parity.index)
      ..setUint8(20, stopBits.index);
    if (flow == SerialFlow.software) {
      dcb
        ..setUint8(21, 0x11)
        ..setUint8(22, 0x13);
    }
  }

  @override
  bool operator ==(Object other) =>
      other is SerialSettings &&
      other.dataBits == dataBits &&
      other.parity == parity &&
      other.stopBits == stopBits &&
      other.flow == flow;

  @override
  int get hashCode => Object.hash(dataBits, parity, stopBits, flow);
}
