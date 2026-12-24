import 'package:flutter/material.dart';

import '../ssh/terminal_session.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'host_editor_page.dart';

HostEntry? failedHostOf(Vault vault, TerminalSession session) =>
    vault.entry<HostEntry>((session.target.hop(session.problemVia) ?? session.target).hostId);

Future<bool> editFailedHost(BuildContext context, Vault vault, TerminalSession session) async {
  final failed = failedHostOf(vault, session)!;
  await showHostEditor(context, vault, failed);
  return vault.entry<HostEntry>(session.target.hostId) != null && !identical(vault.entry<HostEntry>(failed.id), failed);
}
