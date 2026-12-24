import 'dart:io';

import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/local_files.dart';
import '../theme.dart';
import '../vault/backup.dart';
import '../vault/biometric_unlock.dart';
import '../vault/password_rules.dart';
import '../vault/vault.dart';
import '../vault/vault_crypto.dart';
import 'account_page.dart';
import 'backup_page.dart';
import 'biometric_settings.dart';
import 'choice_card.dart';
import 'hosts_page.dart';
import 'import_hosts.dart';
import 'new_password_fields.dart';
import 'sign_in_page.dart';
import 'vault_screen.dart';

enum _Step { choose, create, restore }

class WelcomePage extends StatefulWidget {
  const WelcomePage({
    super.key,
    required this.vault,
    required this.commonPasswords,
    this.sync,
    this.files = const DeviceFiles(),
  });

  final Vault vault;
  final CommonPasswords commonPasswords;

  final SyncServices? sync;
  final LocalFiles files;

  @override
  State<WelcomePage> createState() => _WelcomePageState();
}

class _WelcomePageState extends State<WelcomePage> {
  _Step _step = _Step.choose;

  void _go(_Step step) => setState(() => _step = step);

  @override
  Widget build(BuildContext context) {
    void back() => _go(_Step.choose);
    return PopScope(
      canPop: _step == _Step.choose,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) back();
      },
      child: switch (_step) {
        _Step.choose => _choose(context),
        _Step.create => CreateVaultPage(vault: widget.vault, commonPasswords: widget.commonPasswords, onBack: back),
        _Step.restore => RestoreBackupPage(vault: widget.vault, files: widget.files, onBack: back),
      },
    );
  }

  Widget _choose(BuildContext context) {
    final t = AppLocalizations.of(context);
    final sync = widget.sync;
    return VaultScreen(
      title: t.welcomeTitle,
      intro: t.welcomeIntro,
      children: [
        ChoiceCard(
          key: const ValueKey('startHere'),
          icon: Icons.rocket_launch_outlined,
          title: t.welcomeStart,
          help: t.welcomeStartHelp,
          onTap: () => _go(_Step.create),
        ),
        if (sync != null)
          ChoiceCard(
            key: const ValueKey('haveAccount'),
            icon: Icons.cloud_sync_outlined,
            title: t.welcomeAccount,
            help: t.welcomeAccountHelp,
            onTap: () =>
                Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => SignInPage(services: sync))),
          ),
        ChoiceCard(
          key: const ValueKey('restoreBackup'),
          icon: Icons.restore_rounded,
          title: t.welcomeRestore,
          help: t.welcomeRestoreHelp,
          onTap: () => _go(_Step.restore),
        ),
      ],
    );
  }
}

class CreateVaultPage extends StatefulWidget {
  const CreateVaultPage({super.key, required this.vault, required this.commonPasswords, this.onBack});

  final Vault vault;
  final CommonPasswords commonPasswords;
  final VoidCallback? onBack;

  @override
  State<CreateVaultPage> createState() => _CreateVaultPageState();
}

class _CreateVaultPageState extends State<CreateVaultPage> {
  final _form = GlobalKey<FormState>();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    if (_busy || !_form.currentState!.validate()) return;
    final t = AppLocalizations.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.vault.create(_password.text);
      if (!mounted) return;
      _password.clear();
      _confirm.clear();
    } catch (_) {
      if (mounted) setState(() => _error = t.vaultNotCreated);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return VaultScreen(
      title: t.createVaultTitle,
      intro: t.createVaultIntro,
      onBack: _busy ? null : widget.onBack,
      children: [
        NoticeBox(icon: Icons.warning_amber_rounded, color: context.colors.danger, text: t.noResetWarning),
        const SizedBox(height: 20),
        Form(
          key: _form,
          child: NewPasswordFields(
            password: _password,
            confirm: _confirm,
            common: widget.commonPasswords,
            enabled: !_busy,
            label: t.masterPasswordLabel,
            autofocus: true,
            onSubmitted: _create,
            passwordKey: const ValueKey('masterPassword'),
            confirmKey: const ValueKey('confirmPassword'),
          ),
        ),
        ErrorLine(_error, key: const ValueKey('createError')),
        const SizedBox(height: 20),
        FilledButton(
          key: const ValueKey('createVault'),
          onPressed: _busy ? null : _create,
          child: Text(_busy ? t.working : t.createVaultButton),
        ),
      ],
    );
  }
}

class RestoreBackupPage extends StatefulWidget {
  const RestoreBackupPage({super.key, required this.vault, required this.files, this.onBack});

  final Vault vault;
  final LocalFiles files;
  final VoidCallback? onBack;

  @override
  State<RestoreBackupPage> createState() => _RestoreBackupPageState();
}

class _RestoreBackupPageState extends State<RestoreBackupPage> {
  final _password = TextEditingController();
  PickedFile? _file;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _choose() async {
    final picked = await widget.files.pickToUpload();
    if (picked.isEmpty || !mounted) return;
    setState(() {
      _file = picked.first;
      _error = null;
    });
  }

  Future<void> _restore() async {
    final file = _file;
    if (_busy || file == null || _password.text.isEmpty) return;
    final t = AppLocalizations.of(context);
    final password = _password.text;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final entries = await readBackup(await readPickedText(file), password, await VaultCrypto.load());
      await widget.vault.create(password, entries: entries);
      if (mounted) _password.clear();
    } on BackupException catch (e) {
      if (mounted) setState(() => _error = backupProblemText(t, e.problem));
    } catch (_) {
      if (mounted) setState(() => _error = t.vaultNotCreated);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final file = _file;
    return VaultScreen(
      title: t.welcomeRestore,
      intro: t.restoreIntro,
      onBack: _busy ? null : widget.onBack,
      children: [
        OutlinedButton.icon(
          key: const ValueKey('chooseBackup'),
          icon: Icon(file == null ? Icons.folder_open_rounded : Icons.description_outlined),
          label: Text(
            file?.name ?? t.restoreChooseFile,
            textDirection: file == null ? null : TextDirection.ltr,
            overflow: TextOverflow.ellipsis,
          ),
          onPressed: _busy ? null : _choose,
        ),
        const SizedBox(height: 16),
        TextField(
          key: const ValueKey('restorePassword'),
          controller: _password,
          obscureText: true,
          enabled: !_busy && file != null,
          textDirection: TextDirection.ltr,
          onSubmitted: (_) => _restore(),
          decoration: InputDecoration(
            labelText: t.masterPasswordLabel,
            helperText: t.backupImportPasswordBody,
            helperMaxLines: 3,
          ),
        ),
        ErrorLine(_error, key: const ValueKey('restoreError')),
        const SizedBox(height: 20),
        FilledButton(
          key: const ValueKey('restoreVault'),
          onPressed: _busy || file == null ? null : _restore,
          child: Text(_busy ? t.working : t.restoreButton),
        ),
      ],
    );
  }
}

class FirstStepsPage extends StatefulWidget {
  const FirstStepsPage({
    super.key,
    required this.vault,
    this.biometrics,
    required this.offerHosts,
    required this.onDone,
  });

  final Vault vault;

  final BiometricUnlock? biometrics;

  final bool offerHosts;
  final VoidCallback onDone;

  @override
  State<FirstStepsPage> createState() => _FirstStepsPageState();
}

class _FirstStepsPageState extends State<FirstStepsPage> {
  bool _imported = false;
  bool _added = false;

  Future<void> _import() async {
    final t = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final result = await showImportHosts(context, widget.vault);
    if (result == null) return;
    final skipped = result.unreadableKeys.length;
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          skipped == 0 ? t.importedHosts(result.hosts, result.keys) : t.importedHostsKeysSkipped(result.hosts, skipped),
        ),
      ),
    );
    if (mounted) setState(() => _imported = result.hosts > 0);
  }

  Future<void> _addHost() async {
    final before = widget.vault.hosts.length;
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => HostEditorPage(vault: widget.vault)));
    if (mounted) setState(() => _added = widget.vault.hosts.length > before);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final biometrics = widget.biometrics;
    return VaultScreen(
      title: t.firstStepsTitle,
      intro: t.firstStepsIntro,
      children: [
        if (biometrics != null)
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            decoration: BoxDecoration(
              color: c.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: c.line),
            ),
            child: Material(
              color: Colors.transparent,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                child: BiometricSettings(biometrics: biometrics),
              ),
            ),
          ),
        if (widget.offerHosts) ...[
          ChoiceCard(
            key: const ValueKey('firstImport'),
            icon: Icons.file_download_outlined,
            title: t.firstStepsImport,
            help: Platform.isWindows ? t.firstStepsImportHelp : t.firstStepsImportHelpFile,
            done: _imported,
            onTap: _import,
          ),
          ChoiceCard(
            key: const ValueKey('firstHost'),
            icon: Icons.dns_outlined,
            title: t.firstStepsAddHost,
            help: t.firstStepsAddHostHelp,
            done: _added,
            onTap: _addHost,
          ),
        ],
        const SizedBox(height: 8),
        FilledButton(key: const ValueKey('firstStepsDone'), onPressed: widget.onDone, child: Text(t.firstStepsDone)),
      ],
    );
  }
}
