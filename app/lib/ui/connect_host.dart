import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/ssh_connector.dart';
import '../vault/host_settings.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'host_editor_page.dart';
import 'save_after_connecting.dart';
import 'sign_in_dialog.dart';

Future<ConnectionTarget?> connectionTargetFor(
  BuildContext context,
  Vault vault,
  HostEntry host, {
  ConnectionProtocol? protocol,
  KeyEntry? unsavedKey,
}) async {
  if (vault.status != VaultStatus.unlocked) return null;
  final chosen = (protocol ?? host.opensWith) == ConnectionProtocol.telnet ? host.overTelnet : host;
  final route = JumpRoute.of(vault, chosen);
  final broken = _brokenReference(vault, chosen, route);
  if (broken != null) {
    await _explain(context, vault, broken);
    return null;
  }
  ConnectionTarget? jump;
  for (final hop in route.nearestFirst.reversed) {
    if (!context.mounted) return null;
    jump = await _targetFor(context, vault, hop, jump, asHop: true);
    if (jump == null) return null;
  }
  if (!context.mounted) return null;
  return _targetFor(context, vault, chosen, jump, unsavedKey: unsavedKey);
}

enum _Missing { jumpHost, proxy, key }

typedef _BrokenReference = ({_Missing missing, HostEntry host});

_BrokenReference? _brokenReference(Vault vault, HostEntry host, JumpRoute route) {
  final stoppedAt = route.brokenAt;
  if (stoppedAt != null) return (missing: _Missing.jumpHost, host: stoppedAt);
  final reachedDirectly = route.nearestFirst.lastOrNull ?? host;
  if (!reachedDirectly.isSerial && ProxyChoice.of(vault, reachedDirectly).broken) {
    return (missing: _Missing.proxy, host: reachedDirectly);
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
      content: Text(switch (broken.missing) {
        _Missing.jumpHost => t.missingJumpHost(host.name),
        _Missing.proxy => t.missingProxy(host.name),
        _Missing.key => t.missingKey(host.name),
      }),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: Text(t.close)),
        FilledButton(
          key: const ValueKey('editBrokenHost'),
          onPressed: () => Navigator.pop(context, true),
          child: Text(t.editHost),
        ),
      ],
    ),
  );
  if (edit != true || !context.mounted) return;
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => HostEditorPage(vault: vault, host: host),
    ),
  );
}

Future<ConnectionTarget?> _targetFor(
  BuildContext context,
  Vault vault,
  HostEntry host,
  ConnectionTarget? jump, {
  bool asHop = false,
  KeyEntry? unsavedKey,
}) async {
  final saved = vault.entry<HostEntry>(host.id) != null;
  final proxy = jump == null && !host.isSerial ? ProxyChoice.of(vault, host).proxy?.config : null;
  if (!host.isSsh) {
    final target = ConnectionTarget(
      host: host.host,
      port: host.port,
      username: host.username,
      password: host.isTelnet ? host.password : null,
      hostId: saved ? host.id : null,
      jump: jump,
      proxy: proxy,
      protocol: host.protocol,
      terminalType: host.terminalType ?? defaultTerminalType,
      charset: host.charset,
    );
    if (!saved) rememberUnsaved(target, UnsavedHost(host));
    return target;
  }
  final address = withInheritedAddress(vault, host);
  final signIn = SignIn.of(vault, host);
  var key = unsavedKey ?? vault.entry<KeyEntry>(signIn.keyId);
  var username = signIn.username;
  var password = signIn.password;
  if (username.isEmpty || (password == null && key == null)) {
    final typed = await showSignInDialog(
      context,
      label: address.label,
      askUsername: username.isEmpty,
      askPassword: password == null && key == null,
      keys: saved ? const [] : vault.keys,
    );
    if (typed == null) return null;
    key ??= typed.key;
    if (username.isEmpty) username = typed.username;
    password ??= typed.password;
  }
  final forwarded = asHop || !host.agentForwarding
      ? null
      : [for (final k in vault.keys) (privateKey: k.privateKey, passphrase: k.passphrase)];
  final target = ConnectionTarget(
    host: address.host,
    port: address.port,
    username: username,
    password: password,
    privateKey: key?.privateKey,
    passphrase: key?.passphrase,
    certificate: key?.certificate,
    startupCommand: asHop ? null : vault.entry<SnippetEntry>(startupSnippetIdOf(vault, host))?.command,
    environment: asHop ? const {} : {...GroupSettings.of(vault, host.group).env, ...host.env},
    hostId: asHop || !saved ? null : host.id,
    jump: jump,
    agentKeys: forwarded,
    proxy: proxy,
    terminalType: asHop ? defaultTerminalType : host.terminalType ?? defaultTerminalType,
    charset: host.charset,
  );
  if (!saved && !asHop) {
    rememberUnsaved(
      target,
      UnsavedHost(
        host.identityId != null
            ? host
            : host.copyWith(
                username: username,
                auth: key == null ? HostAuth.password : HostAuth.key,
                password: () => (password ?? '').isEmpty ? null : password,
                keyId: () => key?.id,
              ),
        key: unsavedKey,
      ),
    );
  }
  return target;
}
