import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../l10n/app_localizations.dart';
import '../platform/secret_clipboard.dart';
import '../sync/account_service.dart';
import '../sync/sync_engine.dart';
import '../sync/sync_server.dart';
import '../theme.dart';
import '../vault/vault.dart';
import 'account_page.dart';
import 'vault_screen.dart';

/// Runs [attempt] without a code; when the account has two-factor sign-in
/// on, asks for a code from the authenticator app and runs it again with
/// it. Cancelling the question rethrows [TotpRequired].
Future<T> withSecondFactor<T>(BuildContext context, Future<T> Function(String? code) attempt) async {
  try {
    return await attempt(null);
  } on TotpRequired {
    if (!context.mounted) rethrow;
    final code = await askTotpCode(context);
    if (code == null) rethrow;
    return attempt(code);
  }
}

/// A code from the authenticator app, or null when cancelled.
Future<String?> askTotpCode(BuildContext context, {String? title}) => showDialog<String>(
  context: context,
  builder: (_) => _CodeDialog(title: title),
);

Future<String?> askApprovalCode(BuildContext context, String device) {
  final t = AppLocalizations.of(context);
  return showDialog<String>(
    context: context,
    builder: (_) =>
        _CodeDialog(title: t.approveDeviceTitle(device), help: t.approveDeviceHelp, confirm: t.approveDevice),
  );
}

Future<bool> setUpTwoFactor(
  BuildContext context,
  AccountService accounts, {
  SyncAccount? account,
  bool required = false,
}) async {
  final setup = await accounts.startTwoFactor(account);
  if (!context.mounted) return false;
  final on = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _EnrollDialog(setup: setup, accounts: accounts, account: account, required: required),
  );
  if (on != true) return false;
  final engine = accounts.engine;
  if (account == null) {
    engine.reloadDetails().ignore();
    engine.sync().ignore();
  }
  return true;
}

Future<void> offerRequiredTwoFactor(BuildContext context, SyncServices services) async {
  if (services.engine.problem != SyncProblem.twoFactorRequired) return;
  final t = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  var said = t.problemTwoFactorRequired;
  try {
    if (await setUpTwoFactor(context, services.accounts, required: true)) said = t.totpTurnedOn;
  } on SyncFailure catch (e) {
    said = accountErrorText(t, e);
  }
  messenger.showSnackBar(SnackBar(content: Text(said)));
}

String? twoFactorDueText(AppLocalizations t, SyncEngine engine) {
  if (engine.problem == SyncProblem.twoFactorRequired) return null;
  final due = engine.details?.twoFactorDue;
  final left = due?.difference(DateTime.now());
  if (due == null || left == null || left.isNegative) return null;
  return t.twoFactorDue(left.inDays, momentText(t, due));
}

class _CodeDialog extends StatefulWidget {
  const _CodeDialog({this.title, this.help, this.confirm});

  final String? title;
  final String? help;
  final String? confirm;

  @override
  State<_CodeDialog> createState() => _CodeDialogState();
}

class _CodeDialogState extends State<_CodeDialog> {
  final _code = TextEditingController();

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  void _done() {
    final code = _code.text.replaceAll(' ', '');
    if (code.length == 6) Navigator.pop(context, code);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(widget.title ?? t.totpCodeTitle),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(widget.help ?? t.totpCodeHelp),
            const SizedBox(height: 16),
            _CodeField(controller: _code, onSubmitted: _done),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
        FilledButton(
          key: const ValueKey('totpCodeContinue'),
          onPressed: _done,
          child: Text(widget.confirm ?? t.continueButton),
        ),
      ],
    );
  }
}

class _CodeField extends StatelessWidget {
  const _CodeField({required this.controller, required this.onSubmitted});

  final TextEditingController controller;
  final VoidCallback onSubmitted;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return TextField(
      key: const ValueKey('totpCode'),
      controller: controller,
      autofocus: true,
      keyboardType: TextInputType.number,
      textDirection: TextDirection.ltr,
      textAlign: TextAlign.center,
      maxLength: 7,
      inputFormatters: [FilteringTextInputFormatter.allow(RegExp('[0-9 ]'))],
      style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 26, letterSpacing: 6),
      decoration: InputDecoration(labelText: t.totpCodeLabel, counterText: ''),
      onSubmitted: (_) => onSubmitted(),
    );
  }
}

class TwoFactorSettings extends StatefulWidget {
  const TwoFactorSettings({super.key, required this.services});

  final SyncServices services;

  @override
  State<TwoFactorSettings> createState() => _TwoFactorSettingsState();
}

class _TwoFactorSettingsState extends State<TwoFactorSettings> {
  bool _loading = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool changed = false}) async {
    final engine = widget.services.engine;
    try {
      await (changed ? engine.reloadDetails() : engine.loadDetails());
    } catch (e) {
      if (mounted) setState(() => _error = accountErrorText(AppLocalizations.of(context), e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _turnOn() async {
    final t = AppLocalizations.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (await setUpTwoFactor(context, widget.services.accounts)) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t.totpTurnedOn)));
      }
    } catch (e) {
      if (e is SyncFailure && e.code == 'totp_already_enabled') await _load();
      if (mounted) setState(() => _error = accountErrorText(t, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _turnOff() async {
    final t = AppLocalizations.of(context);
    final code = await askTotpCode(context, title: t.totpTurnOffTitle);
    if (code == null || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      try {
        await widget.services.accounts.disableTwoFactor(code);
      } on SyncFailure catch (e) {
        if (e.code != 'totp_not_enabled') rethrow;
      }
      await _load(changed: true);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t.totpTurnedOff)));
    } catch (e) {
      if (e is SyncFailure && e.code == 'totp_required_by_server') await _load();
      if (mounted) setState(() => _error = accountErrorText(t, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: widget.services.engine, builder: _content);

  Widget _content(BuildContext context, Widget? _) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final details = widget.services.engine.details;
    final enabled = details?.twoFactorOn;
    final required = details?.twoFactorRequired ?? false;
    final due = twoFactorDueText(t, widget.services.engine);
    final Widget action;
    if (enabled == null && _loading) {
      action = const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5));
    } else if (enabled == null || (enabled && required)) {
      action = const SizedBox.shrink();
    } else if (enabled) {
      action = OutlinedButton(
        key: const ValueKey('totpTurnOff'),
        onPressed: _busy ? null : _turnOff,
        child: Text(t.turnOff),
      );
    } else {
      action = FilledButton(
        key: const ValueKey('totpTurnOn'),
        onPressed: _busy ? null : _turnOn,
        child: Text(t.turnOn),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          t.totpTitle,
                          style: TextStyle(fontWeight: FontWeight.w700, fontSize: context.shape.text(15)),
                        ),
                      ),
                      if (enabled == true) ...[
                        const SizedBox(width: 8),
                        Container(
                          key: const ValueKey('totpOn'),
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                            color: c.success.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(
                            t.totpOn,
                            style: TextStyle(color: c.success, fontWeight: FontWeight.w700, fontSize: 12),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    widget.services.vault.account == null ? t.totpNeedsAccount : t.totpHelp,
                    style: TextStyle(color: c.muted, fontSize: 13),
                  ),
                  if (required && enabled == true)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        t.totpRequiredHere,
                        key: const ValueKey('totpRequiredHere'),
                        style: TextStyle(color: c.muted, fontSize: 13),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 16),
            action,
          ],
        ),
        if (due != null) ...[
          const SizedBox(height: 12),
          NoticeBox(icon: Icons.schedule_rounded, color: c.brand, text: due),
        ],
        if (_error != null) ...[
          const SizedBox(height: 8),
          Text(
            _error!,
            key: const ValueKey('totpError'),
            style: TextStyle(color: c.danger),
          ),
        ],
      ],
    );
  }
}

class _EnrollDialog extends StatefulWidget {
  const _EnrollDialog({required this.setup, required this.accounts, this.account, required this.required});

  final TotpSetup setup;
  final AccountService accounts;
  final SyncAccount? account;
  final bool required;

  @override
  State<_EnrollDialog> createState() => _EnrollDialogState();
}

class _EnrollDialogState extends State<_EnrollDialog> {
  final _code = TextEditingController();
  bool _busy = false;
  bool _unanswered = false;
  String? _error;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _confirm() async {
    final t = AppLocalizations.of(context);
    if (_busy || _code.text.replaceAll(' ', '').length != 6) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.accounts.confirmTwoFactor(_code.text, widget.account);
      if (mounted) Navigator.maybePop(context, true);
    } catch (e) {
      if (!mounted) return;
      final code = e is SyncFailure ? e.code : null;
      if (_unanswered && code == 'totp_already_enabled') {
        Navigator.maybePop(context, true);
        return;
      }
      _unanswered = _unanswered || (e is SyncFailure && e.unreachable);
      setState(() => _error = code == 'totp_not_enabled' ? t.errorTotpSetupOver : accountErrorText(t, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return AlertDialog(
      title: Text(t.totpSetupTitle),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.required) ...[
                Text(t.totpSetupRequired, style: const TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 10),
              ],
              Text(t.totpSetupScan),
              const SizedBox(height: 16),
              Center(
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12)),
                  child: QrImageView(
                    key: const ValueKey('totpQr'),
                    data: widget.setup.uri,
                    size: 200,
                    backgroundColor: Colors.white,
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Text(t.totpSetupManual, style: TextStyle(color: c.muted, fontSize: 13)),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: SelectableText(
                      widget.setup.secret,
                      key: const ValueKey('totpSecret'),
                      textDirection: TextDirection.ltr,
                      style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 14),
                    ),
                  ),
                  IconButton(
                    tooltip: t.copy,
                    icon: const Icon(Icons.copy_rounded, size: 18),
                    onPressed: () => copySecret(widget.setup.secret),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Text(t.totpSetupConfirm),
              const SizedBox(height: 10),
              _CodeField(controller: _code, onSubmitted: _confirm),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  key: const ValueKey('totpSetupError'),
                  style: TextStyle(color: c.danger),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context, false), child: Text(t.cancel)),
        FilledButton(
          key: const ValueKey('totpConfirm'),
          onPressed: _busy ? null : _confirm,
          child: Text(_busy ? t.working : t.turnOn),
        ),
      ],
    );
  }
}
