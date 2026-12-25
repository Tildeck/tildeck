import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/connection_log.dart';
import '../theme.dart';
import 'terminal_panel.dart' show connectProblemText;

String logStepText(AppLocalizations t, LogEntry entry) => switch (entry.step) {
  LogStep.connecting => t.logConnecting,
  LogStep.throughProxy => t.logThroughProxy,
  LogStep.throughRelay => t.logThroughRelay,
  LogStep.throughJump => t.logThroughJump,
  LogStep.connected => t.logConnected,
  LogStep.oldAlgorithmsAllowed => t.logOldAlgorithmsAllowed,
  LogStep.serverVersion => t.logServerVersion,
  LogStep.keyExchange => t.logKeyExchange,
  LogStep.hostKeyAlgorithm => t.logHostKeyAlgorithm,
  LogStep.cipher => t.logCipher,
  LogStep.integrity => t.logIntegrity,
  LogStep.hostKey => t.logHostKey,
  LogStep.hostKeyKnown => t.logHostKeyKnown,
  LogStep.hostKeyAsked => t.logHostKeyAsked,
  LogStep.hostKeyTrusted => t.logHostKeyTrusted,
  LogStep.hostKeyRefused => t.logHostKeyRefused,
  LogStep.trySavedPassword => t.logTryPassword,
  LogStep.tryKey => t.logTryKey,
  LogStep.tryQuestions => t.logTryQuestions,
  LogStep.confirmKey => t.logConfirmKey,
  LogStep.refused => t.logRefused,
  LogStep.partlyAccepted => t.logPartlyAccepted,
  LogStep.signedIn => t.logSignedIn,
  LogStep.moshStarting => t.logMoshStarting,
  LogStep.moshWaiting => t.logMoshWaiting,
  LogStep.shellOpen => t.logShellOpen,
  LogStep.failed => connectProblemText(t, entry.problem!),
};

String _seconds(Duration at) => (at.inMilliseconds / 1000).toStringAsFixed(2);

String connectionLogText(AppLocalizations t, ConnectionLog log) {
  final lines = <String>[];
  String? server;
  for (final entry in log.entries) {
    if (entry.server != server) lines.add(server = entry.server);
    lines.add('${_seconds(entry.at)}  ${logStepText(t, entry)}${entry.detail.isEmpty ? '' : ': ${entry.detail}'}');
  }
  return lines.join('\n');
}

class ConnectionLogView extends StatelessWidget {
  const ConnectionLogView({super.key, required this.log});

  final ConnectionLog log;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    const mono = TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12, fontFeatures: everyCharacterApart);
    return ListenableBuilder(
      listenable: log,
      builder: (context, _) {
        final entries = log.entries;
        final manyServers = entries.map((e) => e.server).toSet().length > 1;
        return SelectionArea(
          child: ListView.builder(
            key: const ValueKey('connectionLog'),
            reverse: true,
            shrinkWrap: true,
            padding: const EdgeInsets.symmetric(vertical: 4),
            itemCount: entries.length,
            itemBuilder: (context, fromEnd) {
              final i = entries.length - 1 - fromEnd;
              final entry = entries[i];
              final bad = switch (entry.step) {
                LogStep.failed || LogStep.refused || LogStep.hostKeyRefused => true,
                _ => false,
              };
              final startsServer = manyServers && (i == 0 || entries[i - 1].server != entry.server);
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (startsServer)
                    Padding(
                      padding: EdgeInsets.only(top: i == 0 ? 0 : 10, bottom: 4),
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: Text(
                          entry.server,
                          textDirection: TextDirection.ltr,
                          style: mono.copyWith(fontWeight: FontWeight.w700, color: c.brand),
                        ),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: 46,
                          child: Align(
                            alignment: AlignmentDirectional.topStart,
                            child: Text(
                              _seconds(entry.at),
                              textDirection: TextDirection.ltr,
                              style: mono.copyWith(color: c.muted, height: 1.55),
                            ),
                          ),
                        ),
                        Expanded(
                          child: Wrap(
                            spacing: 8,
                            children: [
                              Text(
                                logStepText(t, entry),
                                style: TextStyle(fontSize: 13, color: bad ? c.danger : c.ink, height: 1.45),
                              ),
                              if (entry.detail.isNotEmpty)
                                Text(
                                  entry.detail,
                                  textDirection: TextDirection.ltr,
                                  style: mono.copyWith(color: c.muted, height: 1.55),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        );
      },
    );
  }
}
