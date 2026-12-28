import 'package:flutter/material.dart';
import 'package:tildeck_api/api.dart' show ServerInfoRegistrationEnum;

import '../l10n/app_localizations.dart';
import '../platform/device_name.dart';
import '../server_check.dart';
import '../sync/account_service.dart';
import '../sync/sync_server.dart';
import '../theme.dart';
import '../vault/vault.dart';
import 'account_page.dart';
import 'choice_card.dart';
import 'file_texts.dart' show startOf;
import 'keep_account.dart';
import 'new_password_fields.dart';
import 'password_pages.dart';
import 'server_address_field.dart';
import 'vault_screen.dart';

enum _Step { address, account, create, recoveryKey, signIn, waiting }

class ConnectFlow extends StatefulWidget {
  const ConnectFlow({super.key, required this.services, this.onConnected, this.onOtherVault});

  final SyncServices services;
  final Future<void> Function({required bool newAccount})? onConnected;
  final ValueChanged<OtherVault>? onOtherVault;

  @override
  State<ConnectFlow> createState() => _ConnectFlowState();
}

class _ConnectFlowState extends State<ConnectFlow> {
  final _form = GlobalKey<FormState>();
  final _address = TextEditingController();
  final _email = TextEditingController();
  final _invite = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  var _step = _Step.address;
  var _busy = false;
  String? _error;
  ServerReady? _server;
  String? _recoveryKey;
  String? _maybeRegistered;
  PendingDevice? _pending;

  SyncServices get s => widget.services;
  late final bool _hasVault = s.vault.status != VaultStatus.missing;
  String get _serverAddress => _server!.address.toString();
  String get _normalEmail => _email.text.trim().toLowerCase();
  ServerInfoRegistrationEnum? get _registration => _server!.info.registration;

  @override
  void dispose() {
    _pending?.abandon();
    for (final c in [_address, _email, _invite, _password, _confirm]) {
      c.dispose();
    }
    super.dispose();
  }

  _Step? get _before => switch (_step) {
    _Step.address || _Step.waiting => null,
    _Step.account => _Step.address,
    _Step.create || _Step.signIn => _Step.account,
    _Step.recoveryKey => _Step.create,
  };

  void _go(_Step step) => setState(() {
    _step = step;
    _error = null;
  });

  void _choose(_Step step) {
    _password.clear();
    _confirm.clear();
    _go(step);
  }

  void _back() {
    final before = _before;
    if (before != null && !_busy) _go(before);
  }

  Future<void> _run(Future<void> Function() work) async {
    if (!_busy && _form.currentState!.validate()) await _whileBusy(work);
  }

  Future<void> _whileBusy(Future<void> Function() work) async {
    final t = AppLocalizations.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await work();
    } catch (e) {
      if (mounted) setState(() => _error = _textOf(t, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _textOf(AppLocalizations t, Object error) => switch (error) {
    SyncFailure(code: 'invalid_credentials') when _hasVault => t.errorAccountPassword,
    SyncFailure(code: 'email_taken' || 'invalid_invite') when _step == _Step.recoveryKey => t.errorProbablyRegistered,
    _ when _step == _Step.recoveryKey => t.errorMaybeRegistered,
    _ => accountErrorText(t, error),
  };

  Future<void> _find() => _run(() async {
    final check = await s.checker.check(_address.text);
    if (check is! ServerReady) throw check;
    if (!mounted) return;
    if (check.address != _server?.address) {
      _recoveryKey = _maybeRegistered = null;
      _invite.clear();
    }
    _server = check;
    _go(_Step.account);
  });

  Future<void> _showRecoveryKey() => _run(() async {
    final key = await s.accounts.newRecoveryKey(_password.text);
    if (!mounted) return;
    if (_maybeRegistered != null && _maybeRegistered != _normalEmail) _recoveryKey = _maybeRegistered = null;
    _recoveryKey ??= key;
    _go(_Step.recoveryKey);
  });

  Future<void> _register() {
    final locale = Localizations.localeOf(context).languageCode == 'he' ? 'he' : 'en';
    final invite = _registration == ServerInfoRegistrationEnum.open ? '' : _invite.text.trim();
    final account = _normalEmail;
    return _run(() async {
      try {
        await s.accounts.register(
          address: _serverAddress,
          email: _email.text.trim(),
          password: _password.text,
          recoveryKey: _recoveryKey!,
          locale: locale,
          deviceName: await deviceName(),
          inviteCode: invite.isEmpty ? null : invite,
        );
      } catch (e) {
        final refused = e is SyncFailure && !e.unreachable;
        final usedUp = refused && (e.code == 'email_taken' || e.code == 'invalid_invite');
        if (!refused) _maybeRegistered = account;
        if (refused && !(usedUp && _maybeRegistered == account) && mounted) _go(_Step.create);
        rethrow;
      }
      await _connected(newAccount: true);
    });
  }

  Future<void> _signIn() => _run(() async {
    final name = await deviceName();
    if (!mounted) return;
    final onOtherVault = widget.onOtherVault;
    try {
      final pending = await signInOrKeepAccount(
        context,
        s.accounts,
        address: _serverAddress,
        email: _email.text.trim(),
        password: _password.text,
        deviceName: name,
      );
      if (pending == null) return await _connected(newAccount: false);
      if (!mounted) return pending.abandon();
      _password.clear();
      _pending = pending;
      _go(_Step.waiting);
    } on DifferentVault catch (e) {
      if (e.choice == null || onOtherVault == null) rethrow;
      onOtherVault(e.choice!);
    }
  });

  Future<void> _connected({required bool newAccount}) async {
    final finished = widget.onConnected?.call(newAccount: newAccount);
    s.engine.sync();
    await finished;
  }

  void _stoppedWaiting() {
    final approved = s.vault.account != null;
    if (!mounted) {
      if (approved) s.engine.sync();
      return;
    }
    _pending = null;
    _go(_Step.signIn);
    if (approved) _whileBusy(() => _connected(newAccount: false));
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final hasBarArrow = ModalRoute.of(context)?.impliesAppBarDismissal ?? false;
    return PopScope(
      canPop: _before == null || _busy,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Form(
        key: _form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_before != null && !hasBarArrow)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: TextButton.icon(
                    key: const ValueKey('connectBack'),
                    icon: const Icon(Icons.arrow_back_rounded, size: 18),
                    label: Text(t.backAction),
                    onPressed: _busy ? null : _back,
                  ),
                ),
              ),
            ...switch (_step) {
              _Step.address => _addressStep(t),
              _Step.account => _accountStep(t),
              _Step.create => _createStep(t),
              _Step.recoveryKey => [
                RecoveryKeyView(recoveryKey: _recoveryKey!, onDone: _register, busy: _busy, error: _error),
              ],
              _Step.signIn => _signInStep(t),
              _Step.waiting => [
                PendingDeviceView(pending: _pending!, onDone: _stoppedWaiting, onOtherVault: widget.onOtherVault),
              ],
            },
          ],
        ),
      ),
    );
  }

  Widget _title(String text, {TextDirection? direction}) => Padding(
    padding: const EdgeInsets.only(bottom: 20),
    child: Text(
      text,
      textDirection: direction,
      textAlign: startOf(context),
      style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800, height: 1.15),
    ),
  );

  List<Widget> _submit(String key, String label, VoidCallback onPressed) => [
    if (_error != null) ErrorLine(_error, key: const ValueKey('syncError')),
    const SizedBox(height: 20),
    FilledButton(
      key: ValueKey(key),
      onPressed: _busy ? null : onPressed,
      child: Text(_busy ? AppLocalizations.of(context).working : label),
    ),
  ];

  Widget _latinField(
    String key,
    TextEditingController controller,
    String label, {
    TextInputType? keyboard,
    bool required = true,
    bool hidden = false,
    String? help,
    VoidCallback? onSubmitted,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: TextFormField(
      key: ValueKey(key),
      controller: controller,
      textDirection: TextDirection.ltr,
      keyboardType: keyboard,
      autocorrect: false,
      enableSuggestions: !hidden,
      obscureText: hidden,
      enabled: !_busy,
      validator: (v) => required && (v ?? '').trim().isEmpty ? AppLocalizations.of(context).fieldRequired : null,
      onFieldSubmitted: (_) => onSubmitted?.call(),
      decoration: InputDecoration(labelText: label, helperText: help),
    ),
  );

  List<Widget> _addressStep(AppLocalizations t) => [
    _title(t.connectTitle),
    if (s.vault.sharedVaults.isNotEmpty) ...[
      NoticeBox(
        key: const ValueKey('sharedVaultsLeave'),
        icon: Icons.warning_amber_rounded,
        color: context.colors.danger,
        text: t.teamNoticeOtherAccount,
      ),
      const SizedBox(height: 20),
    ],
    ServerAddressField(
      fieldKey: const ValueKey('syncAddress'),
      controller: _address,
      allowsLocalHttp: s.checker.allowsLocalHttp,
      enabled: !_busy,
      onSubmitted: _find,
    ),
    ..._submit('connectContinue', t.continueButton, _find),
  ];

  List<Widget> _accountStep(AppLocalizations t) {
    final closed = _registration == ServerInfoRegistrationEnum.closed;
    final c = context.colors;
    return [
      _title(serverName(_serverAddress), direction: TextDirection.ltr),
      Row(
        children: [
          Icon(Icons.check_circle_outline_rounded, color: c.success, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              t.serverFound,
              style: TextStyle(color: c.success, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
      const SizedBox(height: 20),
      ChoiceCard(
        key: const ValueKey('chooseCreate'),
        icon: Icons.person_add_alt_rounded,
        title: t.createAccountButton,
        help: closed ? t.errorRegistrationClosed : t.createAccountHelp,
        main: !closed,
        onTap: closed ? null : () => _choose(_Step.create),
      ),
      ChoiceCard(
        key: const ValueKey('chooseSignIn'),
        icon: Icons.login_rounded,
        title: t.signInExisting,
        help: t.signInExistingHelp,
        onTap: () => _choose(_Step.signIn),
      ),
    ];
  }

  List<Widget> _createStep(AppLocalizations t) => [
    _title(t.createAccountButton),
    _latinField('syncEmail', _email, t.emailLabel, keyboard: TextInputType.emailAddress),
    if (_registration != ServerInfoRegistrationEnum.open)
      _latinField(
        'syncInvite',
        _invite,
        t.inviteCodeLabel,
        required: _registration == ServerInfoRegistrationEnum.invite,
        help: _registration == null ? t.inviteCodeHelp : null,
      ),
    if (_hasVault)
      _latinField('syncPassword', _password, t.masterPasswordLabel, hidden: true, onSubmitted: _showRecoveryKey)
    else
      Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: NewPasswordFields(
          password: _password,
          confirm: _confirm,
          common: s.commonPasswords,
          enabled: !_busy,
          label: t.masterPasswordLabel,
          onSubmitted: _showRecoveryKey,
          passwordKey: const ValueKey('syncPassword'),
          confirmKey: const ValueKey('syncPasswordAgain'),
        ),
      ),
    Text(t.masterPasswordOpens, style: TextStyle(color: context.colors.muted, height: 1.5)),
    ..._submit('createContinue', t.continueButton, _showRecoveryKey),
  ];

  List<Widget> _signInStep(AppLocalizations t) => [
    _title(t.signInTitle),
    _latinField('syncEmail', _email, t.emailLabel, keyboard: TextInputType.emailAddress),
    _latinField('syncPassword', _password, t.masterPasswordLabel, hidden: true, onSubmitted: _signIn),
    Align(
      alignment: AlignmentDirectional.centerStart,
      child: TextButton(
        key: const ValueKey('signInForgot'),
        onPressed: _busy
            ? null
            : () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => RecoveryPage(services: s, address: _serverAddress, email: _email.text.trim()),
                ),
              ),
        child: Text(t.forgotPassword),
      ),
    ),
    ..._submit('syncSignIn', t.signInButton, _signIn),
  ];
}
