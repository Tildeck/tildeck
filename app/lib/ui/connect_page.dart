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
  bool get _finishing =>
      widget.services.vault.status == VaultStatus.unlocked && (ModalRoute.of(context)?.isCurrent ?? false);

  Future<void> _connected({required bool newAccount}) async {
    if (newAccount) widget.onNewAccount?.call();
    if (!mounted || !_finishing) return;
    await offerRequiredTwoFactor(context, widget.services);
    if (mounted && _finishing) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) => PasswordFrame(
    child: ConnectFlow(services: widget.services, onConnected: _connected),
  );
}
