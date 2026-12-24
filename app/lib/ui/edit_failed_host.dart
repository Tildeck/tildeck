import 'package:flutter/material.dart';

import '../ssh/ssh_connector.dart';
import '../ssh/terminal_session.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'desktop_sidebar.dart' show isDesktopLayout;
import 'hosts_page.dart';

/// The saved host a failed [session] stopped at: its own, or a jump host's.
HostEntry? failedHostOf(Vault vault, TerminalSession session) =>
    vault.entry<HostEntry>((session.target.hop(session.problemVia) ?? session.target).hostId);

/// Opens that host's settings. The target to connect to again once they are
/// saved; null when nothing changed.
Future<ConnectionTarget?> editFailedHost(BuildContext context, Vault vault, TerminalSession session) async {
  final failed = failedHostOf(vault, session)!;
  if (isDesktopLayout(context)) {
    await showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          width: 520,
          height: 720,
          child: HostEditorPage(vault: vault, host: failed, onDone: () => Navigator.pop(context)),
        ),
      ),
    );
  } else {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => HostEditorPage(vault: vault, host: failed),
      ),
    );
  }
  final host = vault.entry<HostEntry>(session.target.hostId);
  if (host == null || identical(vault.entry<HostEntry>(failed.id), failed) || !context.mounted) return null;
  return connectionTargetFor(context, vault, host);
}
