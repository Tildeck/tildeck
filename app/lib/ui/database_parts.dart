import 'package:flutter/material.dart';

import '../theme.dart';

class DatabaseProblemBar extends StatelessWidget {
  const DatabaseProblemBar({super.key, required this.text, this.action, this.onAction});

  final String text;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      color: c.danger.withValues(alpha: 0.1),
      padding: const EdgeInsetsDirectional.fromSTEB(16, 6, 8, 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text,
              key: const ValueKey('databaseProblem'),
              style: TextStyle(color: c.danger, height: 1.45),
            ),
          ),
          if (action case final action?)
            TextButton(key: const ValueKey('databaseAgain'), onPressed: onAction, child: Text(action)),
        ],
      ),
    );
  }
}
