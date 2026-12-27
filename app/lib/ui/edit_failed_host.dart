import 'package:flutter/material.dart';

import '../ssh/terminal_session.dart';
import '../vault/vault.dart';
import 'host_editor_page.dart';

HostPlace? failedHostOf(PersonalVault vault, TerminalSession session) =>
    switch (vault.placeOf((session.target.hop(session.problemVia) ?? session.target).hostId)) {
      final place? when place.vault.takesChanges => place,
      _ => null,
    };

Future<bool> editFailedHost(BuildContext context, PersonalVault vault, TerminalSession session) async {
  final failed = failedHostOf(vault, session);
  if (failed == null) return false;
  await showHostEditor(context, failed.vault, failed.host);
  return vault.placeOf(session.target.hostId) != null && !identical(vault.latestOf(failed).host, failed.host);
}
