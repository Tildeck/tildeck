import 'package:flutter/material.dart';

import '../vault/vault.dart';
import 'account_page.dart';
import 'connect_flow.dart';
import 'password_pages.dart';
import 'two_factor.dart';

class ConnectPage extends StatefulWidget {
  const ConnectPage({super.key, required this.services, required this.onNewAccount});

  final SyncServices services;
  final VoidCallback? onNewAccount;

  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> {
  bool get _open => widget.services.vault.status == VaultStatus.unlocked;

  Future<void> _connected({required bool newAccount}) async {
    if (newAccount) widget.onNewAccount?.call();
    if (!mounted || !_open) return;
    await offerRequiredTwoFactor(context, widget.services);
    if (mounted && _open) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) => PasswordFrame(
    child: ConnectFlow(services: widget.services, onConnected: _connected),
  );
}
