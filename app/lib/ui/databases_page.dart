import 'package:flutter/material.dart';

import '../database/database_kind.dart';
import '../database/server_databases.dart';
import '../l10n/app_localizations.dart';
import '../ssh/containers.dart';
import '../theme.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'action_menu.dart';
import 'database_page.dart';
import 'database_parts.dart';
import 'database_texts.dart';
import 'file_texts.dart';
import 'form_section.dart';
import 'panel_parts.dart';
import 'undo.dart';
import 'vault_switcher.dart' show vaultNameOf;

class DatabasesPage extends StatefulWidget {
  const DatabasesPage({super.key, required this.databases, required this.onClose});

  final ServerDatabases databases;
  final Future<bool> Function(OpenDatabase database) onClose;

  @override
  State<DatabasesPage> createState() => DatabasesPageState();
}

class DatabasesPageState extends State<DatabasesPage> {
  ServerDatabases get _databases => widget.databases;

  Future<bool> stepBack() async {
    if (_databases.open case final open?) {
      if (stepBackIn(context, _databases, open)) return true;
      await _closeDatabase();
      return true;
    }
    if (_databases.draft == null && _databases.missing == null) return false;
    _databases.backToList();
    return true;
  }

  Future<void> _closeDatabase() async {
    final open = _databases.open!;
    if (await widget.onClose(open) && _databases.open == open) _databases.closeDatabase();
  }

  Future<void> _switchTo(String name) async {
    final open = _databases.open!;
    if (name == open.name) return;
    if (await widget.onClose(open) && _databases.open == open) _databases.switchTo(name);
  }

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: context.colors.page,
    child: Material(
      type: MaterialType.transparency,
      child: ListenableBuilder(
        listenable: Listenable.merge([_databases, _databases.vault]),
        builder: (context, _) => switch (_databases) {
          ServerDatabases(:final open?) => DatabasePage(
            key: ObjectKey(open),
            databases: _databases,
            database: open,
            onLeave: _closeDatabase,
            onSwitch: _switchTo,
          ),
          ServerDatabases(:final draft?) => _SignInForm(databases: _databases, draft: draft),
          _ => _choices(context),
        },
      ),
    ),
  );

  Widget _choices(BuildContext context) {
    final t = AppLocalizations.of(context);
    final saved = _databases.saved;
    final missing = _databases.missing;
    final containers = _databases.containers;
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 20),
      children: [
        for (final part in [
          if (_databases.problem case final problem?) DatabaseProblemBar(text: databaseErrorText(t, problem)),
          if (missing != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Text(t.databaseMoved(missing.container), key: const ValueKey('databaseMoved')),
            )
          else if (saved.isNotEmpty) ...[
            _title(t.savedDatabases, first: true),
            for (final entry in saved) _savedRow(context, entry),
          ],
          _title(
            t.databaseContainers,
            first: missing != null || saved.isEmpty,
            action: IconButton(
              key: const ValueKey('findDatabases'),
              tooltip: t.refresh,
              icon: const Icon(Icons.refresh_rounded, size: 20),
              onPressed: _databases.finding ? null : _databases.find,
            ),
          ),
          if (containers == null || _databases.finding)
            const Padding(
              padding: EdgeInsets.all(20),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_databases.findingProblem case final problem?)
            PanelNote(databaseErrorText(t, problem))
          else if (containers.isEmpty)
            PanelNote(t.noDatabaseContainers)
          else
            for (final container in containers) _containerRow(context, container),
          _title(t.databaseOnServer),
          for (final kind in DatabaseKind.values)
            ListTile(
              key: ValueKey('onServer-${kind.name}'),
              leading: const _DatabaseIcon(),
              title: Text(kind.title),
              onTap: () => _databases.chooseServer(kind),
            ),
        ])
          Center(
            child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 640), child: part),
          ),
      ],
    );
  }

  Widget _title(String text, {bool first = false, Widget? action}) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: FormSectionTitle(text, first: first, action: action),
  );

  Widget _busyOr(String id, Widget? usual) => _databases.preparing == id
      ? const Padding(
          padding: EdgeInsets.all(12),
          child: SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2)),
        )
      : usual ?? const SizedBox.shrink();

  Widget _containerRow(BuildContext context, ServerContainer container) => ListTile(
    key: ValueKey('container-${container.name}'),
    leading: const _DatabaseIcon(),
    title: _Name(container.name),
    subtitle: Text([container.database!.title, if (container.project.isNotEmpty) ltr(container.project)].join('  ·  ')),
    trailing: _busyOr(container.id, null),
    onTap: () => _databases.chooseContainer(container),
  );

  Widget _savedRow(BuildContext context, DatabaseEntry entry) {
    final t = AppLocalizations.of(context);
    return ListTile(
      key: ValueKey('saved-${entry.id}'),
      leading: const _DatabaseIcon(),
      title: _Name(entry.database),
      subtitle: Text(
        [
          entry.kind.title,
          entry.isInContainer ? ltr(entry.container) : t.databaseOnServer,
          ltr(entry.username),
        ].join('  ·  '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      contentPadding: const EdgeInsetsDirectional.only(start: 16, end: 4),
      trailing: _busyOr(
        entry.id,
        _databases.maySave
            ? ActionMenuButton<VoidCallback>(
                key: ValueKey('savedActions-${entry.id}'),
                tooltip: t.moreActions,
                iconColor: context.colors.muted,
                onSelected: (chosen) => chosen(),
                itemBuilder: (_) => [
                  PopupMenuItem(
                    key: const ValueKey('editDatabase'),
                    value: () => _databases.chooseSaved(entry, edit: true),
                    child: MenuLabel(Icons.edit_outlined, t.editAction),
                  ),
                  PopupMenuItem(
                    key: const ValueKey('deleteDatabase'),
                    value: () =>
                        deleteWithUndo(context, _databases.place!.vault, entry, t.entryDeleted(ltr(entry.database))),
                    child: MenuLabel.delete(t.deleteAction),
                  ),
                ],
              )
            : null,
      ),
      onTap: () => _databases.chooseSaved(entry),
    );
  }
}

class _DatabaseIcon extends StatelessWidget {
  const _DatabaseIcon();

  @override
  Widget build(BuildContext context) => Icon(Icons.storage_rounded, color: context.colors.brand);
}

class _Name extends StatelessWidget {
  const _Name(this.name);

  final String name;

  @override
  Widget build(BuildContext context) => Text(
    name,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    textDirection: TextDirection.ltr,
    textAlign: startOf(context),
    style: panelCode.copyWith(fontSize: 14, fontWeight: FontWeight.w600),
  );
}

class _SignInForm extends StatefulWidget {
  const _SignInForm({required this.databases, required this.draft});

  final ServerDatabases databases;
  final SignInDraft draft;

  @override
  State<_SignInForm> createState() => _SignInFormState();
}

class _SignInFormState extends State<_SignInForm> {
  final _form = GlobalKey<FormState>();
  late final _port = TextEditingController(text: '${widget.draft.place.port}');
  late final _username = TextEditingController(text: widget.draft.signIn.username);
  late final _password = TextEditingController(text: widget.draft.signIn.password);
  late final _database = TextEditingController(text: widget.draft.signIn.database);
  late var _savesIn = switch (widget.databases.place?.vault) {
    final SharedVault shared
        when !widget.draft.isEdit || shared.entry<DatabaseEntry>(widget.draft.saved?.id)?.password == null =>
      null,
    final vault => vault,
  };

  bool get _saves => _savesIn != null && _savesIn == widget.databases.place?.vault;

  @override
  void dispose() {
    for (final field in [_port, _username, _password, _database]) {
      field.dispose();
    }
    super.dispose();
  }

  void _connect() {
    if (widget.databases.connecting || !_form.currentState!.validate()) return;
    final (:place, signIn: _, :saved, :isEdit) = widget.draft;
    widget.databases.connect((
      place: (kind: place.kind, container: place.container, port: int.parse(_port.text)),
      signIn: (username: _username.text, password: _password.text, database: _database.text),
      saved: saved,
      isEdit: isEdit,
    ), save: _saves && widget.databases.maySave);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final databases = widget.databases;
    final place = widget.draft.place;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Form(
            key: _form,
            child: AutofillGroup(
              onDisposeAction: AutofillContextAction.cancel,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 14,
                children: [
                  Row(
                    children: [
                      const _DatabaseIcon(),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (place.container case final container?)
                              _Name(container.name)
                            else
                              Text(t.databaseOnServer, style: const TextStyle(fontWeight: FontWeight.w600)),
                            Text(place.kind.title, style: TextStyle(color: context.colors.muted, fontSize: 12.5)),
                          ],
                        ),
                      ),
                    ],
                  ),
                  if (databases.problem case final problem?) DatabaseProblemBar(text: databaseErrorText(t, problem)),
                  _field('databaseName', _database, t.databaseLabel, whenEmpty: t.databaseMissing),
                  _field('databaseUser', _username, t.usernameLabel, whenEmpty: t.databaseUserMissing),
                  _field('databasePassword', _password, t.passwordLabel, isSecret: true),
                  _field(
                    'databasePort',
                    _port,
                    t.portLabel,
                    keyboard: TextInputType.number,
                    check: (text) => switch (int.tryParse(text)) {
                      final port? when port > 0 && port < 65536 => null,
                      _ => t.portInvalid,
                    },
                  ),
                  if (databases.maySave)
                    CheckboxListTile(
                      key: const ValueKey('saveDatabase'),
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      title: Text(switch (databases.place?.vault) {
                        final SharedVault shared => t.saveDatabaseIn(joinedNames([vaultNameOf(t, shared)])),
                        _ => t.saveDatabase,
                      }),
                      value: _saves,
                      onChanged: databases.connecting
                          ? null
                          : (saves) => setState(() => _savesIn = saves! ? databases.place?.vault : null),
                    ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    spacing: 10,
                    children: [
                      TextButton(
                        key: const ValueKey('databaseBack'),
                        onPressed: databases.backToList,
                        child: Text(databases.connecting ? t.cancel : t.backAction),
                      ),
                      FilledButton(
                        key: const ValueKey('connectDatabase'),
                        onPressed: databases.connecting ? null : _connect,
                        child: databases.connecting
                            ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                            : Text(t.connectButton),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _field(
    String key,
    TextEditingController controller,
    String label, {
    String? whenEmpty,
    bool isSecret = false,
    TextInputType? keyboard,
    String? Function(String text)? check,
  }) => TextFormField(
    key: ValueKey(key),
    controller: controller,
    obscureText: isSecret,
    autocorrect: false,
    enableSuggestions: false,
    keyboardType: keyboard,
    textDirection: TextDirection.ltr,
    decoration: InputDecoration(labelText: label),
    validator: (text) => check != null
        ? check(text!)
        : whenEmpty != null && text!.isEmpty
        ? whenEmpty
        : null,
    onFieldSubmitted: (_) => _connect(),
  );
}
