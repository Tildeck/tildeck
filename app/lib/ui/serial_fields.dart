import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/serial.dart';
import '../ssh/serial_settings.dart';
import '../theme.dart';
import 'action_menu.dart';
import 'form_section.dart';

class SerialPortsButton extends StatelessWidget {
  const SerialPortsButton({super.key, required this.onSelected});

  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return ActionMenuButton<String>(
      key: const ValueKey('serialPorts'),
      icon: const Icon(Icons.usb_rounded),
      tooltip: t.serialPortsFound,
      onSelected: onSelected,
      itemBuilder: (_) {
        final ports = serialPortNames();
        return [
          if (ports.isEmpty) PopupMenuItem(enabled: false, child: Text(t.noSerialPorts)),
          for (final p in ports) PopupMenuItem(value: p, child: Text(p)),
        ];
      },
    );
  }
}

String _flowName(AppLocalizations t, SerialFlow flow) => switch (flow) {
  SerialFlow.none => t.flowNone,
  SerialFlow.hardware => t.flowHardware,
  SerialFlow.software => t.flowSoftware,
};

String _parityName(AppLocalizations t, SerialParity parity) => switch (parity) {
  SerialParity.none => t.parityNone,
  SerialParity.odd => t.parityOdd,
  SerialParity.even => t.parityEven,
  SerialParity.mark => t.parityMark,
  SerialParity.space => t.paritySpace,
};

class SerialLineFields extends StatelessWidget {
  const SerialLineFields({super.key, required this.settings, required this.onChanged});

  final SerialSettings settings;
  final ValueChanged<SerialSettings> onChanged;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return FormFold(
      key: const ValueKey('part-serialLine'),
      icon: Icons.tune_rounded,
      title: t.serialLine,
      summary: [settings.label, if (settings.flow != SerialFlow.none) _flowName(t, settings.flow)].join(' · '),
      children: [
        Row(
          children: [
            Expanded(
              child: _choice(
                context,
                key: 'dataBits',
                label: t.dataBits,
                value: settings.dataBits,
                names: {for (final bits in SerialSettings.dataBitChoices) bits: '$bits'},
                onChanged: (v) => settings.copyWith(dataBits: v),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _choice(
                context,
                key: 'stopBits-${settings.dataBits}',
                label: t.stopBits,
                value: settings.stopBits,
                names: {for (final bits in SerialSettings.stopBitChoices(settings.dataBits)) bits: bits.label},
                onChanged: (v) => settings.copyWith(stopBits: v),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        _choice(
          context,
          key: 'parity',
          label: t.parity,
          value: settings.parity,
          names: {for (final parity in SerialParity.values) parity: _parityName(t, parity)},
          onChanged: (v) => settings.copyWith(parity: v),
        ),
        const SizedBox(height: 14),
        _choice(
          context,
          key: 'flowControl',
          label: t.flowControl,
          value: settings.flow,
          names: {for (final flow in SerialFlow.values) flow: _flowName(t, flow)},
          onChanged: (v) => settings.copyWith(flow: v),
        ),
      ],
    );
  }

  Widget _choice<T extends Object>(
    BuildContext context, {
    required String key,
    required String label,
    required T value,
    required Map<T, String> names,
    required SerialSettings Function(T value) onChanged,
  }) => DropdownButtonFormField<T>(
    key: ValueKey(key),
    initialValue: value,
    isExpanded: true,
    decoration: InputDecoration(labelText: label, contentPadding: context.shape.choicePadding),
    items: [
      for (final MapEntry(key: value, value: name) in names.entries)
        DropdownMenuItem(
          value: value,
          child: Text(name, overflow: TextOverflow.ellipsis),
        ),
    ],
    onChanged: (v) => this.onChanged(onChanged(v!)),
  );
}
