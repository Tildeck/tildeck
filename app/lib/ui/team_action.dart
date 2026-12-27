import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../sync/sync_server.dart';
import '../teams/shared_team.dart';
import '../teams/team_event.dart';
import '../teams/team_member.dart';
import '../teams/team_store.dart';
import '../teams/teams.dart';
import '../theme.dart';
import 'account_page.dart' show accountErrorText;
import 'team_notice_texts.dart' show sharedVaultText;
import 'vault_screen.dart' show ErrorLine;

String teamProblemText(AppLocalizations t, TeamProblem problem) => switch (problem) {
  TeamProblem.needsNewerApp => t.teamNeedsNewerApp,
  TeamProblem.otherKeysOfMember => t.teamOtherKeysInList,
  TeamProblem.addedBySomeoneElse => t.teamAddedByOther,
  TeamProblem.brokenList || TeamProblem.serverWentBack || TeamProblem.notOnServer => t.teamBrokenList,
};

String teamErrorText(AppLocalizations t, Object error) => switch (error) {
  TeamActionStopped(:final why) => switch (why) {
    TeamStop.notSignedIn => t.teamErrorNotSignedIn,
    TeamStop.notStored => t.teamErrorNotStored,
    TeamStop.otherKeysOfMember => t.teamErrorOtherKeys,
    TeamStop.teamStopped => t.teamStoppedMark,
    TeamStop.vaultNotOpen => t.teamErrorVaultNotOpen,
    TeamStop.changedMeanwhile => t.teamErrorMeanwhile,
  },
  StateError() => t.teamErrorNotSignedIn,
  BrokenTeamList() => t.teamErrorRefused,
  TeamNeedsNewerApp() => t.teamNeedsNewerApp,
  OtherMemberKeysOnServer() => t.teamOtherKeysOnServer,
  OtherAccountOnServer() => t.teamOtherAccount,
  TeamCopiesUnreadable() => t.teamUnreadable,
  FileSystemException() => t.vaultNotCreated,
  SyncFailure(unreachable: true) => t.teamErrorUnanswered,
  SyncFailure(status: 401) => t.relaySignedOut,
  SyncFailure(:final code) => switch (code) {
    'teams_disabled' => t.teamOff,
    'email_not_verified' => t.relayEmailNotConfirmed,
    'team_not_found' => t.teamErrorGone,
    'team_changed' || 'shared_vault_changed' => t.teamErrorMeanwhile,
    'team_event_refused' => t.teamErrorRefused,
    'team_limit_reached' => t.teamErrorLimit,
    'team_role_required' => t.teamErrorRole,
    'team_member_exists' => t.teamErrorMemberExists,
    'team_member_not_found' => t.teamErrorPersonGone,
    'team_invitation_not_found' => t.teamErrorInvitation,
    'team_last_owner' => t.teamErrorLastOwner,
    'team_owner_cannot_leave' => t.teamOnlyOwnerStays,
    'member_keys_missing' => t.teamErrorKeysMissing,
    'shared_vault_not_found' => t.teamErrorVaultGone,
    'shared_vault_full' => t.teamVaultFull,
    'rate_limited' => t.teamErrorInvitationsToday,
    _ => accountErrorText(t, error),
  },
  _ => t.errorSyncFailed,
};

typedef TeamAction = Future<void> Function({required AcceptedLosses losses});

String leftOutText(AppLocalizations t, EntriesWouldBeLeftOut asked) =>
    t.teamLeaveOut(asked.count, sharedVaultText(t, asked.vault));

Future<bool> showTeamAction(
  BuildContext context, {
  required String title,
  required TeamAction run,
  String? confirm,
  bool danger = false,
  ValueListenable<bool>? ready,
  Widget Function(VoidCallback submit)? body,
  ({String title, Widget body})? Function()? after,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (_) => _TeamActionDialog(
        title: title,
        run: run,
        confirm: confirm,
        danger: danger,
        ready: ready ?? ValueNotifier(true),
        body: body,
        after: after,
      ),
    ) ??
    false;

class _TeamActionDialog extends StatefulWidget {
  const _TeamActionDialog({
    required this.title,
    required this.run,
    required this.confirm,
    required this.danger,
    required this.ready,
    required this.body,
    required this.after,
  });

  final String title;
  final TeamAction run;
  final String? confirm;
  final bool danger;
  final ValueListenable<bool> ready;
  final Widget Function(VoidCallback submit)? body;
  final ({String title, Widget body})? Function()? after;

  @override
  State<_TeamActionDialog> createState() => _TeamActionDialogState();
}

class _TeamActionDialogState extends State<_TeamActionDialog> {
  var _working = false;
  Object? _failure;
  final _losses = <String, int>{};
  EntriesWouldBeLeftOut? _asked;
  ({String title, Widget body})? _after;

  @override
  void initState() {
    super.initState();
    if (widget.confirm == null) _run();
  }

  Future<void> _run() async {
    if (_working || !widget.ready.value) return;
    setState(() {
      _working = true;
      _failure = null;
    });
    try {
      await widget.run(losses: _losses);
      if (!mounted) return;
      final after = widget.after?.call();
      if (after == null) return Navigator.pop(context, true);
      setState(() => _after = after);
    } on EntriesWouldBeLeftOut catch (e) {
      _losses[e.vaultId] = e.count;
      _asked = e;
    } catch (e) {
      _failure = e;
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final after = _after, asked = _asked, failure = _failure;
    final confirm = asked == null ? widget.confirm : t.teamGoOnWithout;
    return PopScope(
      canPop: !_working,
      child: AlertDialog(
        title: Text(after?.title ?? widget.title),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (after != null)
                  after.body
                else if (asked != null)
                  Text(leftOutText(t, asked), key: const ValueKey('teamLeftOut'))
                else if (widget.body case final body?)
                  IgnorePointer(ignoring: _working, child: body(_run)),
                if (_working) ...[
                  const SizedBox(height: 18),
                  Row(
                    key: const ValueKey('teamWorking'),
                    children: [
                      const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                      const SizedBox(width: 12),
                      Expanded(child: Text(t.working)),
                    ],
                  ),
                ],
                ErrorLine(failure == null ? null : teamErrorText(t, failure), key: const ValueKey('teamError')),
              ],
            ),
          ),
        ),
        actions: [
          if (after != null || confirm == null)
            FilledButton(
              key: const ValueKey('teamClose'),
              onPressed: _working ? null : () => Navigator.pop(context, after != null),
              child: Text(t.close),
            )
          else ...[
            TextButton(
              key: const ValueKey('teamCancel'),
              onPressed: _working ? null : () => Navigator.pop(context, false),
              child: Text(t.cancel),
            ),
            ValueListenableBuilder(
              valueListenable: widget.ready,
              builder: (context, ready, _) => FilledButton(
                key: const ValueKey('teamConfirm'),
                style: widget.danger ? FilledButton.styleFrom(backgroundColor: context.colors.danger) : null,
                onPressed: ready && !_working ? _run : null,
                child: Text(confirm),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

Future<bool> showTeamField(
  BuildContext context, {
  required String title,
  required String label,
  required String confirm,
  required Future<void> Function(String text) run,
  String initial = '',
  String? help,
  String? Function(String text)? problemWith,
  bool isAddress = false,
}) async {
  final text = TextEditingController(text: initial)
    ..selection = TextSelection(baseOffset: 0, extentOffset: initial.length);
  String? problem() => text.text.trim().isEmpty ? null : problemWith?.call(text.text.trim());
  bool isReady() => text.text.trim().isNotEmpty && problem() == null;
  final ready = ValueNotifier(isReady());
  text.addListener(() => ready.value = isReady());
  return showTeamAction(
    context,
    title: title,
    confirm: confirm,
    ready: ready,
    run: ({required losses}) => run(text.text.trim()),
    body: (submit) => ListenableBuilder(
      listenable: text,
      builder: (context, _) => TextField(
        key: const ValueKey('teamField'),
        controller: text,
        autofocus: true,
        autocorrect: !isAddress,
        keyboardType: isAddress ? TextInputType.emailAddress : null,
        textDirection: isAddress ? TextDirection.ltr : null,
        onSubmitted: (_) => submit(),
        decoration: InputDecoration(
          labelText: label,
          helperText: help,
          helperMaxLines: 5,
          errorText: problem(),
          errorMaxLines: 3,
        ),
      ),
    ),
  );
}

class TeamFrame extends StatelessWidget {
  const TeamFrame({super.key, required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(title, overflow: TextOverflow.ellipsis)),
    body: Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: ListView(
          padding: EdgeInsets.fromLTRB(24, 8, 24, 32 + MediaQuery.paddingOf(context).bottom),
          children: children,
        ),
      ),
    ),
  );
}

class TeamMark extends StatelessWidget {
  const TeamMark(this.text, {super.key, this.color});

  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final color = this.color ?? context.colors.brand;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(20)),
      child: Text(text, style: TextStyle(fontSize: 11.5, color: color)),
    );
  }
}
