import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../platform/background_limits.dart';
import '../theme.dart';

class BackgroundLimitsRow extends StatefulWidget {
  const BackgroundLimitsRow({super.key});

  @override
  State<BackgroundLimitsRow> createState() => _BackgroundLimitsRowState();
}

class _BackgroundLimitsRowState extends State<BackgroundLimitsRow> {
  late final AppLifecycleListener _lifecycle;
  bool _limited = false;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _look);
    _look();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _look() async {
    final limited = await BackgroundLimits.apply();
    if (mounted) setState(() => _limited = limited);
  }

  @override
  Widget build(BuildContext context) {
    if (!_limited) return const SizedBox.shrink();
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return ListTile(
      key: const ValueKey('backgroundLimits'),
      contentPadding: EdgeInsets.zero,
      leading: Icon(Icons.battery_alert_rounded, color: c.danger),
      title: Text(t.backgroundLimited, style: const TextStyle(fontWeight: FontWeight.w700)),
      subtitle: Text(t.backgroundLimitedHelp, style: TextStyle(color: c.muted, fontSize: 13)),
      trailing: const Icon(Icons.open_in_new_rounded, size: 20),
      onTap: BackgroundLimits.openSettings,
    );
  }
}
