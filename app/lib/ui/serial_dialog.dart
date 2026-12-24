import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/serial.dart';
import '../ssh/ssh_connector.dart';

const _fastestBaudRate = 4000000;

Future<ConnectionTarget?> askSerialPort(BuildContext context) =>
    showDialog<ConnectionTarget>(context: context, builder: (_) => const _SerialDialog());

class _SerialDialog extends StatefulWidget {
  const _SerialDialog();

  @override
  State<_SerialDialog> createState() => _SerialDialogState();
}

class _SerialDialogState extends State<_SerialDialog> {
  final _form = GlobalKey<FormState>();
  final _ports = serialPortNames();
  late final _port = TextEditingController(text: _ports.firstOrNull ?? '');
  final _baudRate = TextEditingController(text: '$defaultBaudRate');

  @override
  void dispose() {
    _port.dispose();
    _baudRate.dispose();
    super.dispose();
  }

  void _connect() {
    if (!_form.currentState!.validate()) return;
    Navigator.pop(
      context,
      ConnectionTarget(
        host: _port.text.trim(),
        port: int.parse(_baudRate.text.trim()),
        username: '',
        protocol: ConnectionProtocol.serial,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(t.serialConnection),
      content: SizedBox(
        width: 420,
        child: Form(
          key: _form,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: TextFormField(
                  key: const ValueKey('serialPort'),
                  controller: _port,
                  autofocus: true,
                  textDirection: TextDirection.ltr,
                  autocorrect: false,
                  validator: (v) => (v ?? '').trim().isEmpty ? t.fieldRequired : null,
                  onFieldSubmitted: (_) => _connect(),
                  decoration: InputDecoration(
                    labelText: t.serialPortLabel,
                    hintText: 'COM3',
                    helperText: _ports.isEmpty ? t.noSerialPorts : null,
                    suffixIcon: _ports.length < 2
                        ? null
                        : PopupMenuButton<String>(
                            icon: const Icon(Icons.usb_rounded),
                            tooltip: t.serialPortsFound,
                            onSelected: (port) => _port.text = port,
                            itemBuilder: (_) => [
                              for (final port in _ports) PopupMenuItem(value: port, child: Text(port)),
                            ],
                          ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              SizedBox(
                width: 120,
                child: TextFormField(
                  key: const ValueKey('serialBaudRate'),
                  controller: _baudRate,
                  textDirection: TextDirection.ltr,
                  keyboardType: TextInputType.number,
                  validator: (v) {
                    final rate = int.tryParse(v?.trim() ?? '');
                    return rate == null || rate < 1 || rate > _fastestBaudRate ? t.baudRateInvalid : null;
                  },
                  onFieldSubmitted: (_) => _connect(),
                  decoration: InputDecoration(labelText: t.baudRateLabel, errorMaxLines: 3),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
        FilledButton(key: const ValueKey('connectSerial'), onPressed: _connect, child: Text(t.connectButton)),
      ],
    );
  }
}
