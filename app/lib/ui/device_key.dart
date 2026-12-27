import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../platform/biometric.dart';
import '../ssh/signer.dart';
import '../theme.dart';
import '../vault/device_keys.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'asks_before_closing.dart';
import 'key_editor.dart' show busyLabel, dialogProblem;

String keyLabel(AppLocalizations t, KeyEntry key) => switch (key.deviceKey) {
  DeviceKey(:final device) => t.keyWithDevice(key.name, device),
  null => key.name,
};

String deviceKeyLostText(AppLocalizations t) =>
    defaultTargetPlatform == TargetPlatform.windows ? t.deviceKeyLostWindows : t.deviceKeyLostAndroid;

String? deviceKeyProblemText(AppLocalizations t, KeyEntry key, DeviceKeyState state) => switch (state) {
  DeviceKeyState.here => null,
  DeviceKeyState.elsewhere => t.deviceKeyNotHere(key.name, key.deviceKey!.device),
  DeviceKeyState.lost => deviceKeyLostText(t),
  DeviceKeyState.unavailable => t.deviceKeyUnavailable,
};

ExternalSigner deviceKeySigner(AppLocalizations t, Vault vault, KeyEntry key) => DeviceKeys.of(vault.personal).signer(
  key,
  (server) => BiometricPromptText(
    title: t.deviceKeyPromptTitle,
    subtitle: t.deviceKeyPromptSubtitle(key.name, server),
    cancel: t.cancel,
  ),
);

class DeviceKeyStateBuilder extends StatefulWidget {
  const DeviceKeyStateBuilder({super.key, required this.vault, required this.keyEntry, required this.builder});

  final Vault vault;
  final KeyEntry keyEntry;
  final Widget Function(BuildContext context, DeviceKeyState? state) builder;

  @override
  State<DeviceKeyStateBuilder> createState() => _DeviceKeyStateBuilderState();
}

class _DeviceKeyStateBuilderState extends State<DeviceKeyStateBuilder> {
  late final _lifecycle = AppLifecycleListener(onResume: _look);
  DeviceKeyState? _state;

  @override
  void initState() {
    super.initState();
    _lifecycle;
    _look();
  }

  @override
  void didUpdateWidget(DeviceKeyStateBuilder old) {
    super.didUpdateWidget(old);
    if (old.keyEntry.deviceKey?.id != widget.keyEntry.deviceKey?.id) _look();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _look() async {
    final key = widget.keyEntry;
    final state = key.deviceKey == null ? null : await DeviceKeys.of(widget.vault.personal).stateOf(key);
    if (mounted && key.deviceKey?.id == widget.keyEntry.deviceKey?.id && state != _state) {
      setState(() => _state = state);
    }
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _state);
}

class DeviceKeyPlace extends StatelessWidget {
  const DeviceKeyPlace({super.key, required this.device, required this.state});

  final DeviceKey device;
  final DeviceKeyState? state;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final (text, color) = switch (state) {
      DeviceKeyState.here => (t.deviceKeyHere, c.success),
      DeviceKeyState.elsewhere => (t.deviceKeyElsewhere(device.device), c.muted),
      DeviceKeyState.lost => (deviceKeyLostText(t), c.danger),
      DeviceKeyState.unavailable => (t.deviceKeyUnavailable, c.muted),
      null => ('', c.muted),
    };
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Text(text, style: TextStyle(fontSize: 12, height: 1.4, color: color)),
    );
  }
}

Future<String?> showDeviceKeyCreator(BuildContext context, Vault vault) => showDialog<String>(
  context: context,
  builder: (_) => _CreateDeviceKey(vault: vault),
);

class _CreateDeviceKey extends StatefulWidget {
  const _CreateDeviceKey({required this.vault});

  final Vault vault;

  @override
  State<_CreateDeviceKey> createState() => _CreateDeviceKeyState();
}

class _CreateDeviceKeyState extends State<_CreateDeviceKey> {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController();
  var _working = false;
  BiometricFailure? _failure;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    if (_working || !_form.currentState!.validate()) return;
    setState(() {
      _working = true;
      _failure = null;
    });
    try {
      final entry = await DeviceKeys.of(widget.vault.personal).create(_name.text.trim());
      if (mounted) closeRouteOf(context, entry.id);
    } catch (e) {
      if (mounted) setState(() => _failure = e is BiometricException ? e.failure : BiometricFailure.failed);
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return AsksBeforeClosing(
      typedIn: [_name],
      hasTyped: () => !_working && _name.text.isNotEmpty,
      child: AlertDialog(
        title: Text(t.deviceKeyCreate),
        content: SizedBox(
          width: 440,
          child: Form(
            key: _form,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 6),
                  TextFormField(
                    key: const ValueKey('keyName'),
                    controller: _name,
                    autofocus: true,
                    enabled: !_working,
                    validator: (v) => (v ?? '').trim().isEmpty ? t.fieldRequired : null,
                    onFieldSubmitted: (_) => _create(),
                    decoration: InputDecoration(labelText: t.keyNameLabel),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    defaultTargetPlatform == TargetPlatform.windows ? t.deviceKeyHelpWindows : t.deviceKeyHelpAndroid,
                    style: TextStyle(color: c.muted, height: 1.4),
                  ),
                  if (_failure case final failure?)
                    dialogProblem(
                      context,
                      failure == BiometricFailure.unprotected ? t.deviceKeyNoHardware : t.deviceKeyCreateFailed,
                    ),
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: _working ? null : () => Navigator.maybePop(context), child: Text(t.cancel)),
          FilledButton(
            key: const ValueKey('createDeviceKey'),
            onPressed: _working ? null : _create,
            child: busyLabel(_working, t.create),
          ),
        ],
      ),
    );
  }
}
