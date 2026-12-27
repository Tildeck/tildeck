import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../sync/sync_server.dart';
import '../teams/shared_team.dart';
import '../teams/team_event.dart';
import '../teams/teams.dart';
import '../theme.dart';
import 'file_texts.dart';
import 'form_section.dart';
import 'page_or_dialog.dart';
import 'team_action.dart' show teamErrorText;
import 'team_notice_texts.dart';
import 'vault_screen.dart' show ErrorLine, NoticeBox;
import 'while_unlocked.dart';

Future<void> showRestoredTeam(BuildContext context, Teams teams, SharedTeam team) =>
    showPageOrDialog(context, ({required asDialog}) => _RestoredTeamPage(teams: teams, team: team, asDialog: asDialog));

List<String> lostChangeTexts(AppLocalizations t, Teams teams, SharedTeam team, RestoredTeam restored) {
  final access = <String, Map<String, TeamRole>>{};
  return [
    for (final (index, change) in team.log.changes.indexed)
      if (_changeTexts(t, teams, team, change, access) case final texts when index >= restored.commonEvents) ...texts,
  ];
}

List<String> _changeTexts(
  AppLocalizations t,
  Teams teams,
  SharedTeam team,
  TeamChange change,
  Map<String, Map<String, TeamRole>> access,
) {
  String who(String account) => personText(t, teams, account);
  String name(String vault) => sharedVaultText(t, team.vaults[vault]);
  List<String> accessTexts(String vault, SharedVaultState state, {String? except}) {
    final before = access[vault] ?? const {};
    access[vault] = state.access;
    return [
      for (final MapEntry(key: account, value: role) in state.access.entries)
        if (before[account] != role && account != except) t.teamNoticeLostRole(who(account), role.name, name(vault)),
      for (final account in before.keys)
        if (!state.access.containsKey(account)) t.teamNoticeLostTakenOff(who(account), name(vault)),
    ];
  }

  switch (change) {
    case CreateTeam():
      return const [];
    case DeleteTeam():
      return [t.teamNoticeLostTeamDeleted];
    case RenameTeam(name: final next):
      return [
        t.teamNoticeLostRenamed(joinedNames([next])),
      ];
    case AddMember(:final account):
      return [t.teamNoticeLostAdded(who(account))];
    case RemoveMember(:final account):
      return [t.teamNoticeLostRemoved(who(account))];
    case AddOwner(:final account):
      return [t.teamNoticeLostOwner(who(account))];
    case RemoveOwner(:final account):
      return [t.teamNoticeLostNoOwner(who(account))];
    case CreateVault(:final vault, :final state):
      return [t.teamNoticeLostVaultCreated(name(vault)), ...accessTexts(vault, state, except: team.account)];
    case SetVault(:final vault, :final state):
      final texts = accessTexts(vault, state);
      return texts.isEmpty ? [t.teamNoticeLostNewKey(name(vault))] : texts;
    case DeleteVault(:final vault):
      return [t.teamNoticeLostVaultDeleted(name(vault))];
  }
}

class _RestoredTeamPage extends StatefulWidget {
  const _RestoredTeamPage({required this.teams, required this.team, required this.asDialog});

  final Teams teams;
  final SharedTeam team;
  final bool asDialog;

  @override
  State<_RestoredTeamPage> createState() => _RestoredTeamPageState();
}

class _RestoredTeamPageState extends State<_RestoredTeamPage> {
  RestoredTeam? _restored;
  bool _sure = false;
  bool _busy = true;
  bool _started = false;
  String? _error;

  Teams get _teams => widget.teams;
  SharedTeam get _team => widget.team;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _read();
  }

  Future<void> _read() async {
    final t = AppLocalizations.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final restored = await _teams.readRestoredTeam(_team.id);
      if (!mounted) return;
      setState(() {
        _restored = restored;
        if (restored == null) _error = t.teamNoticeNotOnServerTitle;
      });
      if (restored == null) _teams.engine.sync().ignore();
    } on TeamNeedsNewerApp {
      if (mounted) setState(() => _error = t.teamNoticeNewerApp);
    } catch (e) {
      final said = e is SyncFailure || e is TeamActionStopped ? teamErrorText(t, e) : t.teamNoticeBroken;
      if (mounted) setState(() => _error = said);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _goOn() async {
    final t = AppLocalizations.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _teams.goOnAfterRestore(_team.id, _restored!);
    } catch (e) {
      if (mounted) setState(() => _error = teamErrorText(t, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (mounted && _team.problem != TeamProblem.serverWentBack) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final restored = _restored;
    return Scaffold(
      appBar: pageOrDialogBar(context, t.teamNoticeRestoredTitle, asDialog: widget.asDialog),
      body: WhileUnlocked(
        vault: _teams.vault,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    NoticeBox(
                      icon: Icons.warning_amber_rounded,
                      color: context.colors.danger,
                      text: t.teamNoticeRestoredIntro(joinedNames([_team.team.name])),
                    ),
                    if (restored != null)
                      ..._changes(context, t, restored)
                    else if (_busy)
                      const Padding(
                        padding: EdgeInsets.all(32),
                        child: Center(child: CircularProgressIndicator()),
                      ),
                    ErrorLine(_error, key: const ValueKey('restoredError')),
                  ],
                ),
              ),
            ),
            FormFooter(
              children: [
                TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: Text(t.cancel)),
                if (restored == null)
                  OutlinedButton(
                    key: const ValueKey('readRestoredAgain'),
                    onPressed: _busy ? null : _read,
                    child: Text(t.tryAgain),
                  )
                else
                  FilledButton(
                    key: const ValueKey('goOnAfterRestore'),
                    onPressed: _sure && !_busy ? _goOn : null,
                    child: Text(_busy ? t.working : t.teamNoticeGoOn),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  String _accessAgainText(AppLocalizations t, RestoredTeam restored, String account) {
    final again = [
      if (restored.ownersAgain.contains(account)) t.teamOwner,
      for (final vault in restored.accessAgain[account] ?? const <String>{}) sharedVaultText(t, _team.vaults[vault]),
    ];
    return again.isEmpty ? t.teamNoticeAgainMember : again.join(', ');
  }

  List<Widget> _changes(BuildContext context, AppLocalizations t, RestoredTeam restored) {
    final muted = TextStyle(color: context.colors.muted, height: 1.5);
    final lost = lostChangeTexts(t, _teams, _team, restored);
    Widget line(IconData icon, String text, [String? detail]) => Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: context.colors.muted),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(text, style: const TextStyle(height: 1.45)),
                if (detail != null) Text(detail, style: muted),
              ],
            ),
          ),
        ],
      ),
    );
    return [
      FormSectionTitle(t.teamNoticeLostTitle),
      if (lost.isEmpty)
        Text(t.teamNoticeLostNone)
      else ...[
        for (final text in lost) line(Icons.undo_rounded, text),
        Text(t.teamNoticeLostHelp, style: muted),
      ],
      const SizedBox(height: 6),
      Text(t.teamNoticeLeftSince, style: muted),
      FormSectionTitle(t.teamNoticeAgainTitle),
      if (restored.accessAgain.isEmpty && restored.ownersAgain.isEmpty)
        Text(t.teamNoticeAgainNone)
      else ...[
        Text(t.teamNoticeAgainHelp, style: muted),
        const SizedBox(height: 10),
        for (final account in {...restored.ownersAgain, ...restored.accessAgain.keys})
          line(Icons.person_outline_rounded, personText(t, _teams, account), _accessAgainText(t, restored, account)),
      ],
      const SizedBox(height: 16),
      Text(t.teamNoticeEntriesStay, style: muted),
      const SizedBox(height: 10),
      CheckboxListTile(
        key: const ValueKey('sureRestored'),
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        value: _sure,
        onChanged: _busy ? null : (sure) => setState(() => _sure = sure ?? false),
        title: Text(t.teamNoticeSure),
      ),
    ];
  }
}
