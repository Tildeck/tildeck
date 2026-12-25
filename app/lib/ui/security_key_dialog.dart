import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../platform/security_keys.dart';
import '../ssh/security_key_pair.dart';
import '../ssh/signer.dart';
import '../theme.dart';
import '../vault/when_unlocked.dart';
import 'asks_before_closing.dart' show closeRouteOf;
import 'file_texts.dart' show ltr;
import 'key_editor.dart' show dialogProblem;

class SecurityKeysScope extends InheritedWidget {
  const SecurityKeysScope({super.key, required this.keys, required super.child});

  final SecurityKeys? keys;

  static SecurityKeys? of(BuildContext context) => context.getInheritedWidgetOfExactType<SecurityKeysScope>()?.keys;

  @override
  bool updateShouldNotify(SecurityKeysScope old) => keys != old.keys;
}

typedef UseWithPin<T> = SecurityKeyOperation<T> Function(Uint8List? pin);

Future<SecurityKeyAnswer?> askSecurityKeyToSign(
  BuildContext context,
  SecurityKeys keys,
  SecurityKeyPair key,
  SignRequest request, {
  required UnlockedSpan during,
}) {
  final t = AppLocalizations.of(context);
  final server = ltr(request.server);
  return _show(
    context,
    keys,
    purpose: request.forwarded ? t.securityKeyForwarded(server) : t.securityKeyToSignIn(server),
    asksFirst: request.forwarded,
    needsPin: key.needsPin,
    during: during,
    use: (pin) => keys.sign(key, request.data, pin: pin),
  );
}

Future<SecurityKeyPair?> askSecurityKeyToCreate(
  BuildContext context,
  SecurityKeys keys,
  SecurityKeyKind kind, {
  required bool needsPin,
  required String name,
}) => _show(
  context,
  keys,
  purpose: AppLocalizations.of(context).securityKeyToCreate,
  needsPin: needsPin,
  use: (pin) {
    final creation = keys.create(kind: kind, needsPin: needsPin, pin: pin);
    return SecurityKeyOperation(
      creation.answer.then((data) => _created(data, needsPin: needsPin, name: name)),
      cancel: () => creation.stop().ignore(),
    );
  },
);

SecurityKeyPair _created(Uint8List authenticatorData, {required bool needsPin, required String name}) {
  const otherAlgorithm = SecurityKeyException(SecurityKeyFailure.algorithm);
  try {
    return SecurityKeyPair.created(authenticatorData, needsPin: needsPin, comment: name);
  } on FormatException {
    throw otherAlgorithm;
  } on RangeError {
    throw otherAlgorithm;
  }
}

Future<T?> _show<T>(
  BuildContext context,
  SecurityKeys keys, {
  required String purpose,
  required bool needsPin,
  required UseWithPin<T> use,
  bool asksFirst = false,
  UnlockedSpan? during,
}) async {
  SecurityKeyOperation<T>? latest;
  final answer = await showDialog<T>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _SecurityKeyDialog<T>(
      keys: keys,
      purpose: purpose,
      asksFirst: asksFirst,
      needsPin: needsPin,
      during: during,
      use: (pin) => latest = use(pin),
    ),
  );
  await latest?.stop();
  return answer;
}

class _SecurityKeyDialog<T> extends StatefulWidget {
  const _SecurityKeyDialog({
    required this.keys,
    required this.purpose,
    required this.asksFirst,
    required this.needsPin,
    required this.during,
    required this.use,
  });

  final SecurityKeys keys;
  final String purpose;
  final bool asksFirst;
  final bool needsPin;
  final UnlockedSpan? during;
  final UseWithPin<T> use;

  @override
  State<_SecurityKeyDialog<T>> createState() => _SecurityKeyDialogState<T>();
}

class _SecurityKeyDialogState<T> extends State<_SecurityKeyDialog<T>> {
  static const _shortestPin = 4, _longestPinInBytes = 63;

  final _pin = TextEditingController();
  late final _lifecycle = AppLifecycleListener(onResume: _lookAtNfc);
  late var _asksPin = widget.needsPin && !widget.keys.systemAsks;
  SecurityKeyOperation<T>? _running;
  SecurityKeyException? _problem;
  var _nfc = NfcState.none;

  bool get _asks => _running == null && _problem == null;

  @override
  void initState() {
    super.initState();
    _lifecycle;
    _lookAtNfc();
    widget.during?.over.then((_) => _leave()).ignore();
    final tooLate = widget.during?.isOver ?? false;
    if (!_asksPin && !widget.asksFirst && !tooLate) _start();
  }

  @override
  void dispose() {
    _running?.stop().ignore();
    _lifecycle.dispose();
    _pin.dispose();
    super.dispose();
  }

  void _leave([T? answer]) {
    if (mounted) closeRouteOf(context, answer);
  }

  Future<void> _lookAtNfc() async {
    final state = await widget.keys.nfc();
    if (mounted) setState(() => _nfc = state);
  }

  void _start() => _use().ignore();

  Future<void> _use() async {
    final pin = _asksPin ? Uint8List.fromList(utf8.encode(_pin.text)) : null;
    final operation = widget.use(pin);
    setState(() {
      _running = operation;
      _problem = null;
    });
    try {
      final answer = await operation.answer;
      _running = null;
      _leave(answer);
    } catch (e) {
      _running = null;
      final problem = e is SecurityKeyException ? e : const SecurityKeyException(SecurityKeyFailure.failed);
      if (problem.failure == SecurityKeyFailure.cancelled) return _leave();
      if (mounted) setState(() => _failed(problem));
    } finally {
      pin?.fillRange(0, pin.length, 0);
    }
  }

  void _failed(SecurityKeyException e) {
    switch (e.failure) {
      case SecurityKeyFailure.pinNeeded:
        _asksPin = true;
      case SecurityKeyFailure.pinWrong:
        _asksPin = true;
        _pin.clear();
        _problem = e;
      case SecurityKeyFailure.pinLocked:
        _pin.clear();
        _problem = e;
      default:
        _problem = e;
    }
  }

  bool get _pinFits => _pin.text.length >= _shortestPin && utf8.encode(_pin.text).length <= _longestPinInBytes;

  String _problemText(AppLocalizations t, SecurityKeyException problem) => switch (problem.failure) {
    SecurityKeyFailure.pinWrong => switch (problem.triesLeft) {
      final tries? => t.securityKeyPinWrong(tries),
      null => t.securityKeyPinWrongOnly,
    },
    SecurityKeyFailure.pinLocked => t.securityKeyPinLocked,
    SecurityKeyFailure.pinBlocked => t.securityKeyPinBlocked,
    SecurityKeyFailure.noPin => t.securityKeyNoPin,
    SecurityKeyFailure.otherKey => t.securityKeyOther,
    SecurityKeyFailure.algorithm => t.securityKeyAlgorithm,
    SecurityKeyFailure.tooOld => t.securityKeyTooOld,
    SecurityKeyFailure.notTouched => t.securityKeyNotTouched,
    SecurityKeyFailure.lost => t.securityKeyLost,
    SecurityKeyFailure.unavailable => t.securityKeyUnavailable,
    SecurityKeyFailure.cancelled ||
    SecurityKeyFailure.pinNeeded ||
    SecurityKeyFailure.failed => t.securityKeyFailed(ltr(problem.detail ?? '')),
  };

  String _waitingText(AppLocalizations t) => widget.keys.systemAsks
      ? t.securityKeyWaitWindows
      : _nfc == NfcState.on
      ? t.securityKeyWaitUsbNfc
      : t.securityKeyWaitUsb;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final problem = _problem;
    final failure = problem?.failure;
    final wrongPin = failure == SecurityKeyFailure.pinWrong;
    final showsPin = (_asks || wrongPin) && _asksPin;
    final hopeless = failure == SecurityKeyFailure.pinBlocked || failure == SecurityKeyFailure.unavailable;
    return AlertDialog(
      key: const ValueKey('securityKeyDialog'),
      title: Text(t.securityKeyTitle),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(widget.purpose, style: TextStyle(color: c.muted, height: 1.4)),
              if (showsPin) ...[
                const SizedBox(height: 16),
                TextField(
                  key: const ValueKey('securityKeyPin'),
                  controller: _pin,
                  autofocus: true,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  textDirection: TextDirection.ltr,
                  onSubmitted: (_) => _pinFits ? _start() : null,
                  decoration: InputDecoration(labelText: t.securityKeyPin),
                ),
              ],
              if (_running != null) ...[
                const SizedBox(height: 18),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Text(
                        _waitingText(t),
                        key: const ValueKey('securityKeyWaiting'),
                        style: const TextStyle(height: 1.4),
                      ),
                    ),
                  ],
                ),
                if (_nfc == NfcState.off) ...[
                  const SizedBox(height: 12),
                  Text(t.securityKeyNfcOff, style: TextStyle(color: c.muted, fontSize: 12.5, height: 1.4)),
                ],
              ],
              if (problem != null) dialogProblem(context, _problemText(t, problem)),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('cancelSecurityKey'),
          onPressed: _leave,
          child: Text(hopeless ? t.close : t.cancel),
        ),
        if (_asks || wrongPin)
          ListenableBuilder(
            listenable: _pin,
            builder: (_, _) => FilledButton(
              key: const ValueKey('continueSecurityKey'),
              onPressed: !_asksPin || _pinFits ? _start : null,
              child: Text(t.continueButton),
            ),
          )
        else if (problem != null && !hopeless)
          FilledButton(
            key: const ValueKey('retrySecurityKey'),
            onPressed: _asksPin ? () => setState(() => _problem = null) : _start,
            child: Text(t.tryAgain),
          ),
      ],
    );
  }
}
