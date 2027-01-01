import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/relay.dart';
import '../ssh/signer.dart';
import '../ssh/snippet_variables.dart';
import '../ssh/ssh_connector.dart';
import '../vault/device_keys.dart';
import '../vault/host_settings.dart';
import '../vault/key_passphrases.dart';
import '../vault/models.dart';
import '../vault/own_sign_in.dart';
import '../vault/vault.dart';
import 'device_key.dart';
import 'host_editor_page.dart';
import 'key_passphrase_dialog.dart';
import 'save_after_connecting.dart';
import 'sign_in_form.dart';
import 'snippet_run.dart';

enum StartupSnippet { askForValues, onlyWithoutValues, none }

Future<ConnectionTarget?> connectionTargetFor(
  BuildContext context,
  Vault vault,
  HostEntry host, {
  ConnectionProtocol? protocol,
  KeyEntry? unsavedKey,
  StartupSnippet startup = StartupSnippet.askForValues,
  ConnectionTarget? reconnecting,
  bool asks = true,
  bool choosesSignInAgain = false,
}) async {
  if (vault.status != VaultStatus.unlocked) return null;
  final chosen = (protocol ?? host.opensWith) == ConnectionProtocol.telnet ? host.overTelnet : host;
  final route = JumpRoute.of(vault, chosen);
  final broken = _brokenReference(vault, chosen, route);
  if (broken != null) {
    if (asks) await _explain(context, vault, broken);
    return null;
  }
  ConnectionTarget? jump;
  for (final hop in route.nearestFirst.reversed) {
    if (!context.mounted) return null;
    jump = await _targetFor(context, vault, hop, jump, asHop: true, asks: asks);
    if (jump == null) return null;
  }
  if (!context.mounted) return null;
  final target = await _targetFor(
    context,
    vault,
    chosen,
    jump,
    unsavedKey: unsavedKey,
    asks: asks,
    choosesSignInAgain: choosesSignInAgain,
  );
  if (target == null || !(chosen.isSsh || chosen.isTelnet) || startup == StartupSnippet.none) return target;
  final snippet = vault.entry<SnippetEntry>(startupSnippetIdOf(vault, chosen));
  if (snippet == null || !context.mounted) return snippet == null ? target : null;
  if (variablesIn(snippet.command).isNotEmpty) {
    if (startup == StartupSnippet.onlyWithoutValues) return target;
    if (reconnecting != null) {
      final filledIn = reconnecting.startupCommand;
      if (filledIn == null || target.reachesSameAddress(reconnecting)) return target.withStartupCommand(filledIn);
    }
  }
  final command = await snippetCommandToRun(context, snippet);
  return command == null ? null : target.withStartupCommand(command);
}

enum _Missing { jumpHost, proxy, relayAccount, telnetThroughRelay, key }

typedef _BrokenReference = ({_Missing missing, HostEntry host});

_BrokenReference? _brokenReference(Vault vault, HostEntry host, JumpRoute route) {
  final stoppedAt = route.brokenAt;
  if (stoppedAt != null) return (missing: _Missing.jumpHost, host: stoppedAt);
  final reachedDirectly = route.nearestFirst.lastOrNull ?? host;
  if (!reachedDirectly.isSerial) {
    final choice = ProxyChoice.of(vault, reachedDirectly);
    if (choice.broken) return (missing: _Missing.proxy, host: reachedDirectly);
    if (choice.relay != null) {
      if (reachedDirectly.isTelnet) return (missing: _Missing.telnetThroughRelay, host: reachedDirectly);
      if (vault.personal.account == null) return (missing: _Missing.relayAccount, host: reachedDirectly);
    }
  }
  for (final h in [host, ...route.nearestFirst]) {
    if (!h.isSsh) continue;
    final signIn = SignIn.of(vault, h);
    if (signIn.keyId != null && signIn.password == null && vault.entry<KeyEntry>(signIn.keyId) == null) {
      return (missing: _Missing.key, host: h);
    }
  }
  return null;
}

Future<void> _explain(BuildContext context, Vault vault, _BrokenReference broken) async {
  final t = AppLocalizations.of(context);
  final host = vault.entry<HostEntry>(broken.host.id) ?? broken.host;
  final edit = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      key: const ValueKey('brokenReference'),
      title: Text(t.connectionStopped),
      content: SizedBox(
        width: 420,
        child: Text(switch (broken.missing) {
          _Missing.jumpHost => t.missingJumpHost(host.name),
          _Missing.proxy => t.missingProxy(host.name),
          _Missing.relayAccount => t.missingRelayAccount(host.name),
          _Missing.telnetThroughRelay => t.telnetThroughRelay(host.name),
          _Missing.key => t.missingKey(host.name),
        }),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: Text(t.close)),
        if (vault.takesChanges)
          FilledButton(
            key: const ValueKey('editBrokenHost'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(t.editHost),
          ),
      ],
    ),
  );
  if (edit != true || !context.mounted) return;
  await showHostEditor(context, vault, host);
}

const _mostDeviceKeysOffered = 3;

Future<({List<ExternalSigner> signers, String? problem})> _deviceKeysFor(
  AppLocalizations t,
  Vault vault,
  KeyEntry key, {
  required bool isOnlyKey,
}) async {
  final keys = DeviceKeys.of(vault.personal);
  final state = await keys.stateOf(key);
  final offered = switch (state) {
    DeviceKeyState.here => [key],
    DeviceKeyState.elsewhere when !isOnlyKey => await keys.keysHere(atMost: _mostDeviceKeysOffered),
    DeviceKeyState.elsewhere || DeviceKeyState.lost || DeviceKeyState.unavailable => const <KeyEntry>[],
  };
  return (
    signers: [for (final key in offered) deviceKeySigner(t, vault, key)],
    problem: deviceKeyProblemText(t, key, state),
  );
}

Future<ConnectionTarget?> _targetFor(
  BuildContext context,
  Vault vault,
  HostEntry host,
  ConnectionTarget? jump, {
  bool asHop = false,
  required bool asks,
  bool choosesSignInAgain = false,
  KeyEntry? unsavedKey,
}) async {
  final saved = vault.entry<HostEntry>(host.id) != null;
  final hostRef = saved ? vault.refTo(host.id) : null;
  final choice = jump == null && !host.isSerial ? ProxyChoice.of(vault, host) : const ProxyChoice();
  final proxy = choice.proxy?.config;
  final address = withInheritedAddress(vault, host);
  final own = switch (vault) {
    final SharedVault shared when signsInAsTheUser(shared, host) => OwnSignIn.of(shared, host),
    _ => null,
  };
  final usedOwn = choosesSignInAgain ? own?.unconfirmed : own;
  final signIn = usedOwn == null
      ? SignIn.of(vault, host)
      : SignIn(username: usedOwn.username, password: usedOwn.password);
  final session = SessionSettings.of(vault, host);
  if (!host.isSsh) {
    final target = ConnectionTarget(
      host: address.host,
      port: address.port,
      username: signIn.username,
      password: signIn.password,
      hostId: hostRef,
      sharedVault: vault.sharedId,
      jump: jump,
      proxy: proxy,
      protocol: host.protocol,
      terminalType: session.terminalType,
      charset: session.charset,
      serial: host.serial,
      backspaceIsCtrlH: session.backspaceIsCtrlH,
    );
    if (!saved && vault is PersonalVault) rememberUnsaved(target, UnsavedHost(host));
    return target;
  }
  final vaultKey = unsavedKey ?? vault.entry<KeyEntry>(signIn.keyId);
  final ownKey =
      usedOwn?.key ??
      (own == null && vault is SharedVault && signIn.isLeftToTheUser ? vault.personal.ownKeyFor(vault, host.id) : null);
  final key = vaultKey ?? ownKey, keyVault = ownKey == null ? vault : vault.personal;
  final passphrase = key == null
      ? null
      : asks
      ? await keyPassphraseFor(context, keyVault, key)
      : knownKeyPassphrase(keyVault, key);
  if (!context.mounted || key != null && passphrase == null) return null;
  final fromDevice = key?.deviceKey == null
      ? null
      : await _deviceKeysFor(AppLocalizations.of(context), keyVault, key!, isOnlyKey: ownKey != null);
  if (!context.mounted || fromDevice != null && vault.status != VaultStatus.unlocked) return null;
  final passphrases = KeyPassphrases.of(vault);
  final target = ConnectionTarget(
    host: address.host,
    port: address.port,
    username: signIn.username,
    password: signIn.password,
    privateKey: key?.privateKey,
    passphrase: passphrase,
    certificate: key?.privateKey == null ? null : key?.certificate,
    signers: fromDevice?.signers ?? const [],
    environment: asHop ? const {} : {...GroupSettings.of(vault, host.group).env, ...host.env},
    hostId: hostRef,
    sharedVault: vault.sharedId,
    jump: jump,
    agentKeys: asHop || !session.agentForwarding
        ? null
        : [
            for (final k in vault.keys)
              if (k.privateKey case final privateKey?) (privateKey: privateKey, passphrase: passphrases[k]),
          ],
    proxy: proxy,
    relay: choice.relay == null ? null : RelayRoute.of(vault.personal, choice.relay!),
    terminalType: session.terminalType,
    charset: session.charset,
    backspaceIsCtrlH: session.backspaceIsCtrlH,
    allowOldAlgorithms: session.allowOldAlgorithms,
    mosh: !asHop && session.mosh,
    moshCommand: session.moshCommand,
    ownServerKey: own == null ? null : OwnServerKey(own.choice?.serverKey),
    onSignedIn: switch (own?.choice) {
      null => null,
      final choice => keepingOwnSignIn(
        vault.personal,
        choice,
        sendsPassword: signIn.password != null,
        replacing: choice,
      ),
    },
  );
  if (!saved && vault is PersonalVault) {
    rememberUnsaved(
      target,
      UnsavedHost(
        host.copyWith(
          password: () => (host.password ?? '').isEmpty ? null : host.password,
          keyId: () => unsavedKey?.id ?? host.keyId,
        ),
        key: unsavedKey,
      ),
    );
  }
  if (target.username.isNotEmpty && (target.password != null || target.usesKey)) return target;
  if (!asks) return null;
  final chosen = await askSignIn(context, vault, target, refused: target.usesKey ? null : fromDevice?.problem);
  return chosen == null ? null : signingInAs(target, chosen);
}
