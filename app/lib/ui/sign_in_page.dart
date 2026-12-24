import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../sync/account_service.dart';
import '../vault/vault.dart';
import 'account_page.dart';
import 'password_pages.dart';
import 'two_factor.dart';

class SignInPage extends StatefulWidget {
  const SignInPage({super.key, required this.services});

  final SyncServices services;

  @override
  State<SignInPage> createState() => _SignInPageState();
}

class _SignInPageState extends State<SignInPage> {
  PendingDevice? _pending;

  @override
  void dispose() {
    _pending?.abandon();
    super.dispose();
  }

  Future<void> _opened() async {
    if (!mounted || widget.services.vault.status != VaultStatus.unlocked) return;
    await offerRequiredTwoFactor(context, widget.services);
    if (mounted && widget.services.vault.status == VaultStatus.unlocked) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(24, 32, 24, 32),
              child: _pending == null
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        AccountForm(
                          services: widget.services,
                          onPending: (p) => setState(() => _pending = p),
                          onSignedIn: _opened,
                        ),
                        const SizedBox(height: 10),
                        Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: TextButton(
                            key: const ValueKey('signInForgot'),
                            onPressed: () => Navigator.of(
                              context,
                            ).push(MaterialPageRoute<void>(builder: (_) => RecoveryPage(services: widget.services))),
                            child: Text(AppLocalizations.of(context).forgotPassword),
                          ),
                        ),
                      ],
                    )
                  : PendingDeviceView(
                      pending: _pending!,
                      deviceName: _pending!.deviceName,
                      onDone: () {
                        setState(() => _pending = null);
                        _opened();
                      },
                    ),
            ),
          ),
        ),
      ),
    );
  }
}
