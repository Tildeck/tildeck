import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:tildeck_api/api.dart' as api;

import '../l10n/app_localizations.dart';
import '../platform/secret_clipboard.dart';
import '../server_check.dart';
import '../sync/account_service.dart';
import '../sync/sync_engine.dart';
import '../sync/sync_server.dart';
import '../teams/teams.dart';
import '../theme.dart';
import '../vault/password_rules.dart';
import '../vault/vault.dart';
import '../vault/vault_crypto.dart' show UnsafeKdf;
import 'account_actions.dart';
import 'keep_account.dart';
import 'master_password_dialog.dart';
import 'other_vault_view.dart';
import 'two_factor.dart';
import 'vault_screen.dart';

class SyncServices {
  const SyncServices({
    required this.vault,
    required this.engine,
    required this.accounts,
    required this.checker,
    required this.commonPasswords,
    this.teams,
  });

  final PersonalVault vault;
  final SyncEngine engine;
  final AccountService accounts;
  final ServerChecker checker;
  final CommonPasswords commonPasswords;
  final Teams? teams;
}

String momentText(AppLocalizations t, DateTime time) => DateFormat.yMMMd(t.localeName).add_Hm().format(time.toLocal());

bool _refused(Object error) => error is SyncFailure && error.code == 'invalid_credentials';

/// The localized message for a failed account request.
String accountErrorText(AppLocalizations t, Object error) => switch (error) {
  WrongMasterPassword() => t.errorWrongMasterPassword,
  InvalidRecoveryKey() => t.errorInvalidRecoveryKey,
  DifferentVault() => t.errorDifferentVault,
  TotpRequired() => t.errorTotpRequired,
  PasswordChangedElsewhere() => t.errorPasswordElsewhere,
  DeletionScheduled(:final eraseAt) ||
  SyncFailure(code: 'account_deletion_scheduled', :final eraseAt?) => t.errorDeletionScheduled(momentText(t, eraseAt)),
  UnsafeKdf() => t.errorUnsafeKdf,
  ServerFailed(:final problem) => switch (problem) {
    ServerProblem.invalidAddress => t.errorInvalidAddress,
    ServerProblem.insecureAddress => t.errorInsecureAddress,
    ServerProblem.unreachable => t.errorUnreachable,
    ServerProblem.notTildeck => t.errorNotTildeck,
    ServerProblem.unsupportedProtocol => t.errorUnsupportedProtocol,
    ServerProblem.databaseUnavailable => t.errorDatabaseUnavailable,
  },
  SyncFailure(unreachable: true, code: null) => t.errorUnreachable,
  SyncFailure(:final code) => switch (code) {
    'invalid_credentials' => t.errorInvalidCredentials,
    'recovery_failed' => t.errorRecoveryFailed,
    'invalid_totp' => t.errorInvalidTotp,
    'totp_setup_required' => t.errorTwoFactorRequired,
    'totp_required_by_server' => t.totpRequiredHere,
    'totp_already_enabled' => t.errorTotpAlreadyOn,
    'email_unavailable' => t.errorEmailUnavailable,
    'email_taken' => t.errorEmailTaken,
    'registration_closed' => t.errorRegistrationClosed,
    'registration_invite_required' => t.errorRegistrationInvite,
    'invalid_invite' => t.errorInvalidInvite,
    'registration_needs_email' => t.errorRegistrationNeedsEmail,
    'invalid_email' => t.errorInvalidEmail,
    'rate_limited' => t.errorRateLimited,
    'account_disabled' => t.errorAccountDisabled,
    'deletion_days_changed' => t.errorDeletionDaysChanged,
    'device_revoked' => t.errorDeviceRevoked,
    'unsupported_protocol' => t.errorUnsupportedProtocol,
    _ => t.errorSyncFailed,
  },
  _ => t.errorSyncFailed,
};

String? syncProblemText(AppLocalizations t, SyncProblem? problem, SyncAccount account) => switch (problem) {
  null => null,
  SyncProblem.emailNotConfirmed => t.problemEmailNotConfirmed(account.email),
  SyncProblem.twoFactorRequired => t.problemTwoFactorRequired,
  SyncProblem.deletionScheduled => t.problemDeletionScheduled(momentText(t, account.eraseAt!)),
  SyncProblem.signedOut => switch (account.eraseAt) {
    null => t.problemSignedOut,
    final eraseAt => t.problemSignedOutAfterDeletion(momentText(t, eraseAt)),
  },
  SyncProblem.unreachable => t.problemUnreachable,
  SyncProblem.unsupportedProtocol => t.errorUnsupportedProtocol,
  SyncProblem.failed => t.errorSyncFailed,
  SyncProblem.notSaved => t.problemNotSaved,
  SyncProblem.serverBehind => t.problemServerBehind,
};

/// The sync screen: sign in or create an account; once signed in, the sync
/// status and the account's devices.
class AccountPage extends StatefulWidget {
  const AccountPage({super.key, required this.services});

  final SyncServices services;

  @override
  State<AccountPage> createState() => _AccountPageState();
}

class _AccountPageState extends State<AccountPage> {
  PendingDevice? _pending;
  OtherVault? _other;

  String? _recoveryKey;
  Completer<bool>? _keySaved;

  SyncServices get s => widget.services;

  @override
  void initState() {
    super.initState();
    s.vault.addListener(_onVault);
  }

  @override
  void dispose() {
    s.vault.removeListener(_onVault);
    _pending?.abandon();
    _other?.abandon();
    _answerRecoveryKey(false);
    super.dispose();
  }

  void _onVault() {
    if (s.vault.status != VaultStatus.unlocked && _other != null) _leaveOther();
  }

  void _leaveOther() {
    _other?.abandon();
    setState(() => _other = null);
  }

  Future<bool> _confirmRecoveryKey(String key) {
    final saved = _keySaved = Completer<bool>();
    setState(() => _recoveryKey = key);
    return saved.future;
  }

  void _answerRecoveryKey(bool saved) {
    _keySaved?.complete(saved);
    _keySaved = null;
    _recoveryKey = null;
  }

  void _choose(OtherVault other) {
    if (!mounted) {
      other.abandon();
      return;
    }
    setState(() {
      _pending = null;
      _other = other;
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);

    return PopScope(
      canPop: _recoveryKey == null && _other == null,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_other?.switching ?? false) return;
        if (_other != null) return _leaveOther();
        setState(() => _answerRecoveryKey(false));
      },
      child: Scaffold(
        appBar: AppBar(title: Text(t.settingsAccount)),
        body: SafeArea(
          child: ListenableBuilder(
            listenable: Listenable.merge([s.vault, s.engine]),
            builder: (context, _) => _Page(child: _content(context)),
          ),
        ),
      ),
    );
  }

  Widget _content(BuildContext context) {
    final other = _other, pending = _pending, recoveryKey = _recoveryKey;
    if (other != null) {
      return OtherVaultView(
        other: other,
        hosts: s.vault.hosts.length,
        onCancel: _leaveOther,
        onDone: (said) {
          if (!mounted) return;
          setState(() => _other = null);
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(said)));
          s.engine.sync();
        },
      );
    }
    if (pending != null) {
      return PendingDeviceView(
        pending: pending,
        deviceName: pending.deviceName,
        onOtherVault: _choose,
        onDone: () {
          setState(() => _pending = null);
          if (s.vault.account != null) s.engine.sync();
        },
      );
    }
    if (s.vault.account != null) {
      return _SignedInView(services: s, onPending: (p) => setState(() => _pending = p), onOtherVault: _choose);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (recoveryKey != null)
          RecoveryKeyView(
            recoveryKey: recoveryKey,
            onDone: () => setState(() => _answerRecoveryKey(true)),
            onBack: () => setState(() => _answerRecoveryKey(false)),
          ),
        Offstage(
          key: const ValueKey('accountForm'),
          offstage: recoveryKey != null,
          child: ExcludeFocus(
            excluding: recoveryKey != null,
            child: AccountForm(
              services: s,
              confirmRecoveryKey: _confirmRecoveryKey,
              onPending: (p) => setState(() => _pending = p),
              onOtherVault: _choose,
            ),
          ),
        ),
      ],
    );
  }
}

class _Page extends StatelessWidget {
  const _Page({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 560),
      child: SingleChildScrollView(padding: const EdgeInsets.fromLTRB(24, 32, 24, 32), child: child),
    ),
  );
}

/// The sign-in or registration form. With no vault on the device yet, only
/// sign-in is offered: the vault comes from the account.
class AccountForm extends StatefulWidget {
  const AccountForm({
    super.key,
    required this.services,
    this.confirmRecoveryKey,
    required this.onPending,
    this.onSignedIn,
    this.onOtherVault,
  });

  final SyncServices services;

  final Future<bool> Function(String key)? confirmRecoveryKey;
  final ValueChanged<PendingDevice> onPending;
  final VoidCallback? onSignedIn;

  final ValueChanged<OtherVault>? onOtherVault;

  bool get allowRegister => confirmRecoveryKey != null;

  @override
  State<AccountForm> createState() => _AccountFormState();
}

class _AccountFormState extends State<AccountForm> {
  final _form = GlobalKey<FormState>();
  final _address = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _deviceName = TextEditingController(text: AccountService.defaultDeviceName());
  final _invite = TextEditingController();
  bool _busy = false;
  String? _error;

  String? _savedRecoveryKey;

  @override
  void dispose() {
    _address.dispose();
    _email.dispose();
    _password.dispose();
    _deviceName.dispose();
    _invite.dispose();
    super.dispose();
  }

  Future<void> _submit({required bool register}) async {
    if (_busy || !_form.currentState!.validate()) return;
    final t = AppLocalizations.of(context);
    final locale = Localizations.localeOf(context).languageCode;
    setState(() {
      _busy = true;
      _error = null;
    });
    final s = widget.services;
    // Read everything now: signing in switches the page away from this
    // form, which may be gone by the time the server answers.
    final input = _address.text;
    final email = _email.text.trim();
    final password = _password.text;
    final deviceName = _deviceName.text.trim();
    final invite = _invite.text.trim();
    final onPending = widget.onPending, onSignedIn = widget.onSignedIn, onOtherVault = widget.onOtherVault;
    try {
      final check = await s.checker.check(input);
      if (check is ServerFailed) throw check;
      final address = ServerChecker.parseAddress(input).toString();
      if (register) {
        var recoveryKey = _savedRecoveryKey;
        if (recoveryKey == null) {
          recoveryKey = await s.accounts.newRecoveryKey(password);
          if (!mounted || !await widget.confirmRecoveryKey!(recoveryKey) || !mounted) return;
          _savedRecoveryKey = recoveryKey;
        }
        await s.accounts.register(
          address: address,
          email: email,
          password: password,
          recoveryKey: recoveryKey,
          locale: locale == 'he' ? 'he' : 'en',
          deviceName: deviceName,
          inviteCode: invite.isEmpty ? null : invite,
        );
        s.engine.sync();
      } else {
        if (!mounted) return;
        final pending = await signInOrKeepAccount(
          context,
          s.accounts,
          address: address,
          email: email,
          password: password,
          deviceName: deviceName,
        );
        if (mounted) _password.clear();
        if (pending != null) {
          onPending(pending);
        } else {
          onSignedIn?.call();
          s.engine.sync();
        }
      }
    } on DifferentVault catch (e) {
      final choice = e.choice;
      if (choice != null && onOtherVault != null) {
        onOtherVault(choice);
      } else if (mounted) {
        setState(() => _error = accountErrorText(t, e));
      }
    } catch (e) {
      if (!mounted) return;
      final hasOwnPassword = widget.allowRegister && _refused(e);
      setState(() => _error = hasOwnPassword ? t.errorAccountPassword : accountErrorText(t, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    String? required(String? v) => (v ?? '').trim().isEmpty ? t.fieldRequired : null;

    return Form(
      key: _form,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            widget.allowRegister ? t.connectTitle : t.signInTitle,
            style: text.headlineMedium?.copyWith(fontWeight: FontWeight.w800, height: 1.15),
          ),
          const SizedBox(height: 10),
          Text(
            widget.allowRegister ? t.syncIntro : t.signInIntro,
            style: text.bodyLarge?.copyWith(color: c.muted, height: 1.5),
          ),
          if (widget.services.vault.sharedVaults.isNotEmpty) ...[
            const SizedBox(height: 16),
            NoticeBox(
              key: const ValueKey('sharedVaultsLeave'),
              icon: Icons.warning_amber_rounded,
              color: c.danger,
              text: t.teamNoticeOtherAccount,
            ),
          ],
          const SizedBox(height: 28),
          // Addresses and email are Latin content end to end: always LTR,
          // even in a Hebrew interface.
          TextFormField(
            key: const ValueKey('syncAddress'),
            controller: _address,
            textDirection: TextDirection.ltr,
            keyboardType: TextInputType.url,
            autocorrect: false,
            enabled: !_busy,
            validator: required,
            decoration: InputDecoration(labelText: t.serverAddressLabel, hintText: t.serverAddressHint),
          ),
          const SizedBox(height: 14),
          TextFormField(
            key: const ValueKey('syncEmail'),
            controller: _email,
            textDirection: TextDirection.ltr,
            keyboardType: TextInputType.emailAddress,
            autocorrect: false,
            enabled: !_busy,
            validator: required,
            decoration: InputDecoration(labelText: t.emailLabel),
          ),
          const SizedBox(height: 14),
          TextFormField(
            key: const ValueKey('syncPassword'),
            controller: _password,
            obscureText: true,
            textDirection: TextDirection.ltr,
            enabled: !_busy,
            validator: required,
            onFieldSubmitted: (_) => _submit(register: false),
            decoration: InputDecoration(
              labelText: t.masterPasswordLabel,
              helperText: widget.allowRegister ? t.accountOrVaultPassword : t.masterPasswordProof,
              helperMaxLines: 4,
            ),
          ),
          const SizedBox(height: 14),
          TextFormField(
            key: const ValueKey('syncDeviceName'),
            controller: _deviceName,
            enabled: !_busy,
            maxLength: 100,
            validator: required,
            decoration: InputDecoration(labelText: t.deviceNameLabel),
          ),
          if (widget.allowRegister) ...[
            const SizedBox(height: 6),
            TextFormField(
              key: const ValueKey('syncInvite'),
              controller: _invite,
              textDirection: TextDirection.ltr,
              autocorrect: false,
              enabled: !_busy,
              decoration: InputDecoration(labelText: t.inviteCodeLabel, helperText: t.inviteCodeHelp),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 6),
            Text(
              _error!,
              key: const ValueKey('syncError'),
              style: TextStyle(color: c.danger, height: 1.4),
            ),
          ],
          const SizedBox(height: 18),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              FilledButton(
                key: const ValueKey('syncSignIn'),
                onPressed: _busy ? null : () => _submit(register: false),
                child: Text(_busy ? t.working : t.signInButton),
              ),
              if (widget.allowRegister)
                OutlinedButton(
                  key: const ValueKey('syncRegister'),
                  onPressed: _busy ? null : () => _submit(register: true),
                  child: Text(t.createAccountButton),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class RecoveryKeyView extends StatefulWidget {
  const RecoveryKeyView({
    super.key,
    required this.recoveryKey,
    required this.onDone,
    this.onBack,
    this.intro,
    this.action,
    this.back,
    this.error,
    this.busy = false,
  });

  final String recoveryKey;
  final VoidCallback onDone;
  final VoidCallback? onBack;
  final String? intro;
  final String? action;
  final String? back;
  final String? error;
  final bool busy;

  @override
  State<RecoveryKeyView> createState() => _RecoveryKeyViewState();
}

class _RecoveryKeyViewState extends State<RecoveryKeyView> {
  bool _saved = false;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final text = Theme.of(context).textTheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(t.recoveryTitle, style: text.headlineMedium?.copyWith(fontWeight: FontWeight.w800, height: 1.15)),
        const SizedBox(height: 10),
        Text(widget.intro ?? t.recoveryIntro, style: text.bodyLarge?.copyWith(color: c.muted, height: 1.5)),
        const SizedBox(height: 24),
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: c.panel,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: c.cardLine),
          ),
          child: SelectableText(
            widget.recoveryKey,
            key: const ValueKey('recoveryKey'),
            textDirection: TextDirection.ltr,
            textAlign: TextAlign.center,
            style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 18, height: 1.6, letterSpacing: 0.5),
          ),
        ),
        const SizedBox(height: 10),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            icon: const Icon(Icons.copy_rounded, size: 18),
            label: Text(t.copy),
            onPressed: () {
              copySecret(widget.recoveryKey);
              ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t.copied)));
            },
          ),
        ),
        CheckboxListTile(
          key: const ValueKey('recoverySaved'),
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          value: _saved,
          onChanged: (v) => setState(() => _saved = v ?? false),
          title: Text(t.recoverySaved),
        ),
        ErrorLine(widget.error, key: const ValueKey('recoveryError')),
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            FilledButton(
              key: const ValueKey('recoveryContinue'),
              onPressed: _saved && !widget.busy ? widget.onDone : null,
              child: Text(widget.busy ? t.working : widget.action ?? t.createAccountButton),
            ),
            if (widget.onBack != null)
              TextButton(
                key: const ValueKey('recoveryBack'),
                onPressed: widget.busy ? null : widget.onBack,
                child: Text(widget.back ?? t.backAction),
              ),
          ],
        ),
      ],
    );
  }
}

/// A new device waiting for approval: asks the server every few seconds
/// and continues by itself once approved.
class PendingDeviceView extends StatefulWidget {
  const PendingDeviceView({
    super.key,
    required this.pending,
    required this.deviceName,
    required this.onDone,
    this.onOtherVault,
    this.pollEvery = const Duration(seconds: 5),
  });

  final PendingDevice pending;
  final String deviceName;

  /// Called once approved, or when the wait is cancelled.
  final VoidCallback onDone;

  final ValueChanged<OtherVault>? onOtherVault;
  final Duration pollEvery;

  @override
  State<PendingDeviceView> createState() => _PendingDeviceViewState();
}

class _PendingDeviceViewState extends State<PendingDeviceView> {
  Timer? _timer;
  bool _asking = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(widget.pollEvery, (_) => _ask());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _ask() async {
    if (_asking) return;
    _asking = true;
    final t = AppLocalizations.of(context);
    final onOtherVault = widget.onOtherVault;
    try {
      if (await widget.pending.collect()) {
        _timer?.cancel();
        widget.onDone();
      } else if (_error != null && mounted) {
        setState(() => _error = null);
      }
    } on SyncFailure catch (e) {
      // No answer: keep asking. A refusal ends the wait.
      if (!e.unreachable) _timer?.cancel();
      if (mounted) setState(() => _error = accountErrorText(t, e));
    } on DifferentVault catch (e) {
      _timer?.cancel();
      final choice = e.choice;
      if (choice != null && onOtherVault != null) {
        onOtherVault(choice);
      } else if (mounted) {
        setState(() => _error = accountErrorText(t, e));
      }
    } catch (e) {
      _timer?.cancel();
      if (mounted) setState(() => _error = accountErrorText(t, e));
    } finally {
      _asking = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final pending = widget.pending.pending;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(t.pendingTitle, style: text.headlineMedium?.copyWith(fontWeight: FontWeight.w800, height: 1.15)),
        const SizedBox(height: 10),
        Text(
          pending.emailApproval ? t.pendingBodyEmail(widget.deviceName) : t.pendingBody(widget.deviceName),
          style: text.bodyLarge?.copyWith(height: 1.5),
        ),
        const SizedBox(height: 20),
        Row(
          children: [
            const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2.5)),
            const SizedBox(width: 12),
            Expanded(
              child: Text(t.pendingWaiting, style: text.bodyMedium?.copyWith(color: c.muted)),
            ),
          ],
        ),
        if (_error != null) ...[
          const SizedBox(height: 14),
          Text(_error!, style: TextStyle(color: c.danger, height: 1.4)),
        ],
        const SizedBox(height: 24),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: OutlinedButton(
            onPressed: () {
              _timer?.cancel();
              widget.pending.abandon();
              widget.onDone();
            },
            child: Text(t.cancel),
          ),
        ),
      ],
    );
  }
}

class _SignedInView extends StatefulWidget {
  const _SignedInView({required this.services, required this.onPending, required this.onOtherVault});

  final SyncServices services;
  final ValueChanged<PendingDevice> onPending;
  final ValueChanged<OtherVault> onOtherVault;

  @override
  State<_SignedInView> createState() => _SignedInViewState();
}

class _SignedInViewState extends State<_SignedInView> {
  bool _loading = true;
  bool _sent = false;
  bool _syncingNow = false;
  bool _signingIn = false;
  bool _settingUpTwoFactor = false;

  SyncServices get s => widget.services;

  @override
  void initState() {
    super.initState();
    _loadDevices(opening: true);
  }

  Future<void> _loadDevices({bool opening = false}) async {
    try {
      await (opening ? s.engine.loadDetails() : s.engine.reloadDetails());
    } catch (e) {
      final refused = e is SyncFailure && !e.unreachable;
      if (refused && s.engine.problem == null) s.engine.sync().ignore();
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _deviceAction(Future<void> Function(SyncServer, String) action) async {
    final account = s.vault.account;
    if (account == null) return;
    try {
      await action(s.engine.serverFor(account.server), account.token);
    } on SyncFailure catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(accountErrorText(AppLocalizations.of(context), e))));
      }
    }
    await _loadDevices();
  }

  Future<void> _syncNow() async {
    setState(() => _syncingNow = true);
    await s.engine.sync();
    if (!mounted) return;
    setState(() => _syncingNow = false);
    await _loadDevices();
  }

  Future<void> _signOutOthers() async {
    final t = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(t.signOutOtherDevicesTitle),
        content: SizedBox(width: 420, child: Text(t.signOutOtherDevicesBody)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(t.cancel)),
          FilledButton(
            key: const ValueKey('signOutOtherDevicesConfirm'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(t.signOutOtherDevices),
          ),
        ],
      ),
    );
    if (ok != true || s.vault.account == null) return;
    try {
      await s.accounts.signOutOtherDevices();
      messenger.showSnackBar(SnackBar(content: Text(t.otherDevicesSignedOut)));
    } on SyncFailure catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(accountErrorText(t, e))));
    }
    await _loadDevices();
  }

  Future<void> _remove(api.DeviceView device) async {
    final t = AppLocalizations.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(t.removeDeviceTitle(device.name)),
        content: Text(t.removeDeviceBody),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(t.cancel)),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(t.removeDevice)),
        ],
      ),
    );
    if (ok == true) await _deviceAction((server, token) => server.revoke(token, device.id));
  }

  Future<void> _signInAgain() async {
    final t = AppLocalizations.of(context);
    final account = s.vault.account!;
    final typed = await askMasterPassword(context, title: t.signInButton, action: t.signInButton);
    if (typed == null || typed.isEmpty || !mounted) return;
    await _signedInAgain(
      account,
      signInOrKeepAccount(
        context,
        s.accounts,
        address: account.server,
        email: account.email,
        password: typed,
        deviceName: account.deviceName,
      ),
    );
  }

  Future<void> _keepAccount() async {
    final t = AppLocalizations.of(context);
    final account = s.vault.account!;
    final typed = await askMasterPassword(
      context,
      title: t.keepAccountTitle,
      body: t.keepAccountBody(momentText(t, account.eraseAt!)),
      action: t.keepAccount,
    );
    if (typed == null || typed.isEmpty || !mounted) return;
    await _signedInAgain(
      account,
      withSecondFactor(
        context,
        (code) => s.accounts.signIn(
          address: account.server,
          email: account.email,
          password: typed,
          deviceName: account.deviceName,
          totpCode: code,
          restore: true,
        ),
      ),
      said: t.accountKept,
    );
  }

  Future<void> _setUpTwoFactor({required bool required}) async {
    final t = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _settingUpTwoFactor = true);
    try {
      final on = await setUpTwoFactor(context, s.accounts, required: required);
      if (on) messenger.showSnackBar(SnackBar(content: Text(t.totpTurnedOn)));
    } on SyncFailure catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(accountErrorText(t, e))));
      if (e.code == 'totp_already_enabled') s.engine.sync().ignore();
      await _loadDevices();
    } finally {
      if (mounted) setState(() => _settingUpTwoFactor = false);
    }
  }

  Future<void> _cancelEmailChange() async {
    final t = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await s.accounts.cancelEmailChange();
    } on SyncFailure catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(accountErrorText(t, e))));
    }
    await _loadDevices();
  }

  Future<void> _signedInAgain(SyncAccount account, Future<PendingDevice?> signingIn, {String? said}) async {
    final t = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _signingIn = true);
    try {
      final pending = await signingIn;
      if (pending == null) await s.engine.sync();
      if (said != null) messenger.showSnackBar(SnackBar(content: Text(said)));
      if (pending == null) {
        await _loadDevices();
      } else if (mounted) {
        widget.onPending(pending);
      } else {
        pending.abandon();
      }
    } on DifferentVault catch (e) {
      if (e.choice != null) widget.onOtherVault(e.choice!);
    } catch (e) {
      final reason = _refused(e) ? t.errorAccountRefused(account.email) : accountErrorText(t, e);
      if (mounted) {
        messenger.showSnackBar(SnackBar(content: Text(reason), duration: const Duration(seconds: 10)));
      }
    } finally {
      if (mounted) setState(() => _signingIn = false);
    }
  }

  Future<void> _signOut() async {
    final t = AppLocalizations.of(context);
    final eraseAt = s.engine.problem == SyncProblem.deletionScheduled ? s.vault.account?.eraseAt : null;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(t.signOutOfSync),
        content: SizedBox(
          width: 420,
          child: Text(eraseAt == null ? t.signOutBody : t.signOutScheduledBody(momentText(t, eraseAt))),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(t.cancel)),
          FilledButton(
            key: const ValueKey('signOutConfirm'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(t.signOutOfSync),
          ),
        ],
      ),
    );
    if (ok == true) await s.accounts.signOut();
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final account = s.vault.account!;
    final engine = s.engine;

    final synced = engine.lastSynced;
    final lastSynced = synced == null
        ? t.notSyncedYet
        : DateTime.now().difference(synced) < const Duration(minutes: 1)
        ? t.syncedJustNow
        : t.lastSynced(momentText(t, synced));
    final working = _syncingNow || (engine.running && synced == null && engine.problem == null);
    final problem = working ? null : syncProblemText(t, engine.problem, account);
    final waiting = s.vault.waitingChanges;
    final ending = engine.problem == SyncProblem.deletionScheduled;
    final blocked = engine.problem == SyncProblem.twoFactorRequired;
    final details = engine.details;
    final devices = [
      for (final d in details?.devices ?? const <api.DeviceView>[])
        if (d.status != api.DeviceViewStatusEnum.revoked) d,
    ];
    final due = twoFactorDueText(t, engine);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          t.signedInAs(account.email),
          style: text.headlineSmall?.copyWith(fontWeight: FontWeight.w800, height: 1.2),
        ),
        const SizedBox(height: 4),
        Text(t.onServer(account.server), style: text.bodyMedium?.copyWith(color: c.muted)),
        const SizedBox(height: 22),
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: c.panel,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: problem == null ? c.cardLine : c.danger),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: problem != null
                            ? c.danger
                            : working || synced == null
                            ? c.muted
                            : c.success,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          working ? t.syncing : problem ?? lastSynced,
                          key: const ValueKey('syncStatus'),
                          style: text.titleMedium?.copyWith(height: 1.4),
                        ),
                        if (problem != null) ...[
                          const SizedBox(height: 4),
                          Text(
                            [lastSynced, if (waiting > 0) t.syncWaiting(waiting)].join(' · '),
                            key: const ValueKey('syncDetails'),
                            style: text.bodyMedium?.copyWith(color: c.muted, height: 1.4),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                children: [
                  if (ending)
                    FilledButton(
                      key: const ValueKey('keepAccount'),
                      onPressed: _signingIn ? null : _keepAccount,
                      child: Text(_signingIn ? t.working : t.keepAccount),
                    )
                  else if (blocked)
                    FilledButton(
                      key: const ValueKey('setUpTwoFactor'),
                      onPressed: _settingUpTwoFactor ? null : () => _setUpTwoFactor(required: true),
                      child: Text(t.totpSetupTitle),
                    )
                  else
                    FilledButton(
                      key: const ValueKey('syncNow'),
                      onPressed: working ? null : _syncNow,
                      child: Text(t.syncNow),
                    ),
                  if (engine.problem == SyncProblem.serverBehind)
                    OutlinedButton(
                      key: const ValueKey('uploadAgain'),
                      onPressed: () async {
                        final ok = await showDialog<bool>(
                          context: context,
                          builder: (context) => AlertDialog(
                            title: Text(t.uploadAgainTitle),
                            content: SizedBox(width: 420, child: Text(t.uploadAgainBody)),
                            actions: [
                              TextButton(onPressed: () => Navigator.pop(context, false), child: Text(t.cancel)),
                              FilledButton(
                                key: const ValueKey('uploadAgainConfirm'),
                                onPressed: () => Navigator.pop(context, true),
                                child: Text(t.uploadAgain),
                              ),
                            ],
                          ),
                        );
                        if (ok != true) return;
                        await s.vault.uploadAgain();
                        await engine.sync();
                      },
                      child: Text(t.uploadAgain),
                    ),
                  if (engine.problem == SyncProblem.signedOut)
                    OutlinedButton(
                      key: const ValueKey('signInAgain'),
                      onPressed: _signingIn ? null : _signInAgain,
                      child: Text(_signingIn ? t.working : t.signInButton),
                    ),
                  if (engine.problem == SyncProblem.emailNotConfirmed)
                    OutlinedButton(
                      onPressed: _sent
                          ? null
                          : () async {
                              await _deviceAction((server, token) => server.resendVerification(token));
                              if (mounted) setState(() => _sent = true);
                            },
                      child: Text(_sent ? t.emailSent : t.resendEmail),
                    ),
                ],
              ),
            ],
          ),
        ),
        if (due != null && !ending) ...[
          const SizedBox(height: 16),
          NoticeBox(key: const ValueKey('twoFactorDue'), icon: Icons.schedule_rounded, color: c.brand, text: due),
          const SizedBox(height: 10),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: OutlinedButton(
              key: const ValueKey('setUpTwoFactor'),
              onPressed: _settingUpTwoFactor ? null : () => _setUpTwoFactor(required: false),
              child: Text(t.totpSetupTitle),
            ),
          ),
        ],
        if (!ending && (_loading || devices.isNotEmpty)) ...[
          const SizedBox(height: 28),
          Text(t.devicesTitle, style: text.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          if (devices.isEmpty)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: CircularProgressIndicator()),
            )
          else
            for (final device in devices) _deviceTile(context, device),
        ],
        if (!ending && devices.where((d) => !d.current).length > 1) ...[
          const SizedBox(height: 12),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: OutlinedButton.icon(
              key: const ValueKey('signOutOtherDevices'),
              icon: const Icon(Icons.phonelink_erase_rounded, size: 18),
              label: Text(t.signOutOtherDevices),
              onPressed: _signOutOthers,
            ),
          ),
        ],
        if (details != null && !ending && engine.problem != SyncProblem.signedOut)
          AccountActions(
            services: s,
            details: details,
            onlyDeletion: blocked,
            onCancelEmailChange: _cancelEmailChange,
            onReturn: () {
              if (mounted && s.vault.account != null) _loadDevices();
            },
          ),
        const SizedBox(height: 28),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton(
            key: const ValueKey('signOutOfSync'),
            style: TextButton.styleFrom(foregroundColor: c.danger),
            onPressed: _signOut,
            child: Text(t.signOutOfSync),
          ),
        ),
      ],
    );
  }

  Widget _deviceTile(BuildContext context, api.DeviceView device) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final pending = device.status == api.DeviceViewStatusEnum.pending;
    final subtitle = device.current
        ? t.thisDevice
        : pending
        ? t.devicePending
        : device.lastSeenAt == null
        ? null
        : t.deviceLastSeen(momentText(t, device.lastSeenAt!));

    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: c.panel,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: pending ? c.brand : c.cardLine),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(device.current ? Icons.computer_rounded : Icons.devices_other_rounded, color: c.muted),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(device.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                    if (subtitle != null)
                      Text(subtitle, style: TextStyle(color: pending ? c.brand : c.muted, fontSize: 13)),
                  ],
                ),
              ),
              if (!device.current && !pending) ...[
                const SizedBox(width: 8),
                TextButton(onPressed: () => _remove(device), child: Text(t.removeDevice)),
              ],
            ],
          ),
          if (pending) ...[
            const SizedBox(height: 8),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              children: [
                TextButton(onPressed: () => _remove(device), child: Text(t.removeDevice)),
                FilledButton(
                  key: ValueKey('approve-${device.id}'),
                  onPressed: () => _deviceAction((server, token) => server.approve(token, device.id)),
                  child: Text(t.approveDevice),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
