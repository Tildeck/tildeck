import 'package:flutter/material.dart';

import '../vault/vault.dart';
import '../vault/when_unlocked.dart';

class WhileUnlocked extends StatelessWidget {
  const WhileUnlocked({super.key, required this.vault, required this.child});

  final Vault vault;
  final Widget child;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: vault,
    builder: (_, child) => vault.isUnlocked ? child! : const SizedBox.expand(),
    child: child,
  );
}
