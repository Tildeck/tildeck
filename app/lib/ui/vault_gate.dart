import 'dart:io';
import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/gestures.dart' show PointerPanZoomUpdateEvent, PointerSignalEvent;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../activity.dart';
import '../l10n/app_localizations.dart';
import '../platform/biometric.dart';
import '../platform/title_bar.dart';
import '../settings/device_settings.dart';
import '../theme.dart';
import '../vault/biometric_unlock.dart';
import '../vault/password_rules.dart';
import '../vault/vault.dart';
import '../vault/when_unlocked.dart';
import 'account_page.dart';
import 'biometric_settings.dart';
import 'erase_vault_page.dart';
import 'first_run.dart';
import 'password_pages.dart';
import 'unreadable_vault_page.dart';
import 'vault_screen.dart';

/// Shows the vault's creation or unlock screen until it is open, then
/// [unlocked]. Once built, [unlocked] stays alive (offstage) while the vault
/// is locked again, so open sessions survive a lock; it is never shown or
/// focusable while locked.
class VaultGate extends StatefulWidget {
  const VaultGate({
    super.key,
    required this.vault,
    required this.commonPasswords,
    required this.unlocked,
    this.sync,
    this.autoLock,
    this.settings,
    this.biometrics,
  });

  final PersonalVault vault;
  final CommonPasswords commonPasswords;
  final WidgetBuilder unlocked;

  /// Offers signing in to an existing sync account instead of creating a
  /// vault. Null hides it.
  final SyncServices? sync;

  /// Biometric unlock on this device; null offers only the master password.
  final BiometricUnlock? biometrics;

  final Duration? autoLock;

  final DeviceSettingsStore? settings;

  @override
  State<VaultGate> createState() => _VaultGateState();
}

class _VaultGateState extends State<VaultGate> with WidgetsBindingObserver {
  Widget? _content;
  late VaultStatus _status = widget.vault.status;

  bool _biometricAvailable = false;
  bool _askedBiometric = false;

  bool _firstSteps = false;
  bool _offerHosts = false;
  Timer? _idle;
  Duration? _lockAfter;
  DateTime? _lastTouch;
  DateTime? _hiddenAt;

  @override
  void initState() {
    super.initState();
    widget.vault.addListener(_changed);
    HardwareKeyboard.instance.addHandler(_onKey);
    WidgetsBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
    userActivity.addListener(_touch);
    widget.settings?.addListener(_settingsChanged);
    WidgetsBinding.instance.addObserver(this);
    _askForBiometric();
  }

  Future<void> _askForBiometric() async {
    final biometrics = widget.biometrics;
    if (biometrics == null || _askedBiometric || _status != VaultStatus.missing) return;
    _askedBiometric = true;
    final available = await biometrics.available();
    if (mounted) setState(() => _biometricAvailable = available);
  }

  /// Timers do not run while the app is in the background, so the time
  /// away is measured when it comes back.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final after = widget.settings?.value.backgroundLock.after;
    final open = widget.vault.status == VaultStatus.unlocked;
    switch (state) {
      case AppLifecycleState.paused:
        _hiddenAt ??= DateTime.now();
        if (open && after == Duration.zero) widget.vault.lock();
      case AppLifecycleState.resumed:
        final hiddenAt = _hiddenAt;
        _hiddenAt = null;
        if (open && after != null && hiddenAt != null && DateTime.now().difference(hiddenAt) >= after ||
            _idledTooLong) {
          widget.vault.lock();
        }
      default:
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.vault.removeListener(_changed);
    HardwareKeyboard.instance.removeHandler(_onKey);
    WidgetsBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
    userActivity.removeListener(_touch);
    widget.settings?.removeListener(_settingsChanged);
    _idle?.cancel();
    super.dispose();
  }

  void _changed() {
    final status = widget.vault.status, before = _status;
    _status = status;
    if (status == VaultStatus.unlocked) {
      if (before == VaultStatus.missing) {
        _offerHosts = widget.vault.account == null && widget.vault.hosts.isEmpty;
        _firstSteps = _biometricAvailable || _offerHosts;
      }
      if (before != VaultStatus.unlocked || _lockAfter != _chosenLockAfter) _touch();
    } else if (status != VaultStatus.loading) {
      _idle?.cancel();
      _lastTouch = null;
      _firstSteps = false;
      if (status == VaultStatus.missing) _content = null;
      _askForBiometric();
      // Screens and dialogs opened from the vault (an editor with a typed
      // password, the keys list, a password prompt) sit on the app's
      // navigator above this gate; they must not survive the lock.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.of(context).popUntil((route) => route.isFirst);
      });
    }
    setState(() {});
  }

  void _offerFirstHosts() {
    if (mounted && widget.vault.isUnlocked) setState(() => _firstSteps = _offerHosts = true);
  }

  void _settingsChanged() {
    if (_lockAfter != _chosenLockAfter) _touch();
  }

  bool _onKey(KeyEvent _) {
    _touch();
    return false;
  }

  void _onPointer(PointerEvent event) {
    if (event is PointerDownEvent || event is PointerSignalEvent || event is PointerPanZoomUpdateEvent) _touch();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    setTitleBarDark(Theme.of(context).brightness == Brightness.dark).ignore();
  }

  void _touch() {
    _idle?.cancel();
    if (widget.vault.status != VaultStatus.unlocked) return;
    final after = _lockAfter = _chosenLockAfter;
    if (_idledTooLong) return widget.vault.lock();
    _lastTouch = clock.now();
    if (after == null) return;
    const oneMinute = Duration(minutes: 1);
    final step = after < oneMinute ? after : oneMinute;
    _idle = Timer.periodic(step, (timer) {
      if (step * timer.tick >= after || _idledTooLong) widget.vault.lock();
    });
  }

  bool get _idledTooLong => switch ((_lastTouch, _chosenLockAfter)) {
    (final last?, final after?) => clock.now().difference(last) >= after,
    _ => false,
  };

  bool get _neverIdleLocks => widget.settings?.value.neverAutoLock ?? false;

  Duration? get _chosenLockAfter => widget.autoLock ?? (_neverIdleLocks ? null : widget.vault.preferences.autoLock);

  @override
  Widget build(BuildContext context) {
    final status = widget.vault.status;
    final locked = status != VaultStatus.unlocked;
    if (!locked && !_firstSteps) _content ??= Builder(builder: widget.unlocked);

    return Stack(
      children: [
        if (_content != null)
          Visibility(
            visible: !locked,
            maintainState: true,
            child: HeroMode(enabled: !locked, child: _content!),
          ),
        if (locked)
          switch (status) {
            VaultStatus.loading => const Scaffold(body: Center(child: CircularProgressIndicator())),
            VaultStatus.missing => WelcomePage(
              vault: widget.vault,
              commonPasswords: widget.commonPasswords,
              sync: widget.sync,
              onNewAccount: _offerFirstHosts,
            ),
            VaultStatus.unreadable => UnreadableVaultPage(vault: widget.vault),
            _ => UnlockPage(vault: widget.vault, sync: widget.sync, biometrics: widget.biometrics),
          }
        else if (_firstSteps)
          FirstStepsPage(
            vault: widget.vault,
            biometrics: _biometricAvailable ? widget.biometrics : null,
            sync: widget.vault.account == null ? null : widget.sync,
            offerHosts: _offerHosts,
            onDone: () => setState(() => _firstSteps = false),
          ),
      ],
    );
  }
}

class UnlockPage extends StatefulWidget {
  const UnlockPage({super.key, required this.vault, this.sync, this.biometrics});

  final PersonalVault vault;

  final BiometricUnlock? biometrics;

  final SyncServices? sync;

  @override
  State<UnlockPage> createState() => _UnlockPageState();
}

class _UnlockPageState extends State<UnlockPage> with WidgetsBindingObserver {
  final _password = TextEditingController();
  final _passwordFocus = FocusNode();
  bool _shown = false;
  bool _busy = false;
  String? _problem;
  bool _biometric = false;
  String? _biometricProblem;
  late final bool _screenLock = widget.vault.biometricTakesScreenLock;

  /// The biometric is asked when the app is next in front: this screen was
  /// built in the background (the vault locks as the app leaves), or the
  /// system closed the prompt.
  bool _askWhenInFront = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _offerBiometric();
  }

  /// Shows the biometric button, and asks at once (the reason the user
  /// turned it on) when the app is in front; a prompt opened in the
  /// background is closed by the system before anyone sees it.
  Future<void> _offerBiometric() async {
    final biometrics = widget.biometrics;
    if (biometrics == null || !await biometrics.offered() || !mounted) return;
    setState(() => _biometric = true);
    if (_inFront) {
      await _unlockWithBiometrics();
    } else {
      _askWhenInFront = true;
    }
  }

  bool get _inFront {
    final state = WidgetsBinding.instance.lifecycleState;
    return state == null || state == AppLifecycleState.resumed;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _askWhenInFront && _biometric && !_busy) {
      _askWhenInFront = false;
      _unlockWithBiometrics();
    }
  }

  Future<void> _unlockWithBiometrics() async {
    final biometrics = widget.biometrics;
    if (biometrics == null || _busy) return;
    final t = AppLocalizations.of(context);
    setState(() {
      _busy = true;
      _biometricProblem = null;
    });
    final failed = _screenLock ? t.screenLockFailed : t.biometricFailed;
    final invalidated = _screenLock ? t.screenLockInvalidated : t.biometricInvalidated;
    try {
      final text = BiometricPromptText(
        title: t.biometricPromptTitle,
        subtitle: t.biometricPromptSubtitle,
        cancel: t.biometricPromptCancel,
      );
      final ok = await biometrics.unlock(text);
      if (!ok && mounted && widget.vault.status == VaultStatus.locked && !widget.vault.biometricEnabled) {
        setState(() => _biometricProblem = failed);
      }
    } catch (e) {
      final failure = e is BiometricException ? e.failure : BiometricFailure.failed;
      if (failure == BiometricFailure.interrupted) {
        _askWhenInFront = true;
      } else if (mounted) {
        setState(() {
          _biometric = widget.vault.biometricEnabled;
          _biometricProblem = failure == BiometricFailure.invalidated ? invalidated : failed;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _password.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  void _forgot() {
    final sync = widget.sync;
    Widget erase(BuildContext _) => EraseVaultPage(vault: widget.vault, sync: sync, biometrics: widget.biometrics);
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => widget.vault.hasAccount && sync != null
            ? RecoveryPage(services: sync, erasePage: erase)
            : ForgotPasswordPage(vault: widget.vault, sync: sync, biometrics: widget.biometrics),
      ),
    );
  }

  Future<void> _unlock() async {
    if (_password.text.isEmpty || _busy) return;
    setState(() {
      _busy = true;
      _problem = null;
    });
    final t = AppLocalizations.of(context);
    try {
      final ok = await widget.vault.unlock(_password.text);
      if (!mounted) return;
      _password.clear();
      if (!ok) {
        setState(() => _problem = t.wrongPassword);
        _passwordFocus.requestFocus();
      }
    } catch (_) {
      if (mounted) setState(() => _problem = t.unlockFailed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return VaultScreen(
      title: t.unlockTitle,
      children: [
        TextField(
          key: const ValueKey('unlockPassword'),
          controller: _password,
          focusNode: _passwordFocus,
          obscureText: !_shown,
          autofocus: true,
          autocorrect: false,
          enableSuggestions: false,
          textDirection: TextDirection.ltr,
          onSubmitted: (_) => _unlock(),
          decoration: InputDecoration(
            labelText: t.masterPasswordLabel,
            errorText: _problem,
            errorMaxLines: 3,
            suffixIcon: IconButton(
              key: const ValueKey('showPassword'),
              tooltip: _shown ? t.hidePassword : t.showPassword,
              icon: Icon(_shown ? Icons.visibility_off_outlined : Icons.visibility_outlined),
              onPressed: () => setState(() => _shown = !_shown),
            ),
          ),
        ),
        const SizedBox(height: 20),
        FilledButton(
          key: const ValueKey('unlock'),
          onPressed: _busy ? null : _unlock,
          child: Text(_busy ? t.working : t.unlockButton),
        ),
        if (_biometric) ...[
          const SizedBox(height: 10),
          OutlinedButton.icon(
            key: const ValueKey('unlockBiometric'),
            icon: Icon(Platform.isWindows ? Icons.face_rounded : Icons.fingerprint_rounded),
            label: Text(waysToUnlock(t, screenLock: _screenLock), textAlign: TextAlign.center),
            style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10)),
            onPressed: _busy ? null : _unlockWithBiometrics,
          ),
        ],
        if (_biometricProblem != null) ...[
          const SizedBox(height: 8),
          Text(
            _biometricProblem!,
            key: const ValueKey('biometricProblem'),
            style: TextStyle(color: context.colors.danger),
          ),
        ],
        const SizedBox(height: 10),
        TextButton(
          key: const ValueKey('forgotPassword'),
          onPressed: _busy ? null : _forgot,
          child: Text(t.forgotPassword),
        ),
      ],
    );
  }
}
