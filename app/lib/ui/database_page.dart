import 'package:flutter/material.dart';

import '../database/database_browser.dart';
import '../database/database_connection.dart';
import '../database/server_databases.dart';
import '../l10n/app_localizations.dart';
import '../theme.dart';
import 'action_menu.dart';
import 'database_parts.dart';
import 'database_query.dart';
import 'database_texts.dart';
import 'desktop_sidebar.dart' show isDesktopLayout;
import 'file_texts.dart';
import 'panel_parts.dart';
import 'result_grid.dart';
import 'search_box.dart';

bool stepBackIn(BuildContext context, ServerDatabases databases, OpenDatabase database) {
  if (isDesktopLayout(context) || database.view == DatabaseView.relations) return false;
  databases.show(DatabaseView.relations);
  return true;
}

class DatabasePage extends StatelessWidget {
  const DatabasePage({
    super.key,
    required this.databases,
    required this.database,
    required this.onLeave,
    required this.onSwitch,
  });

  final ServerDatabases databases;
  final OpenDatabase database;
  final VoidCallback onLeave;
  final ValueChanged<String> onSwitch;

  static const _listWidth = 260.0;

  void _show(Relation relation) {
    databases.show(DatabaseView.rows);
    database.browser.show(relation);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final desktop = isDesktopLayout(context);
    final view = desktop && database.view == DatabaseView.relations ? DatabaseView.rows : database.view;
    final list = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heading(context),
        Expanded(
          child: _RelationList(browser: database.browser, onShow: _show),
        ),
      ],
    );
    final back = desktop ? null : _BackToTables(onBack: () => databases.show(DatabaseView.relations));
    final query = DatabaseQuery(key: const ValueKey('databaseQuery'), database: database, back: back);
    if (!desktop) {
      return switch (view) {
        DatabaseView.relations => list,
        DatabaseView.rows => _RowsView(browser: database.browser, back: back),
        DatabaseView.query => query,
      };
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(width: _listWidth, child: list),
        VerticalDivider(width: 1, color: c.line),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: SegmentedButton<DatabaseView>(
                    showSelectedIcon: false,
                    segments: [
                      ButtonSegment(
                        value: DatabaseView.rows,
                        icon: const Icon(Icons.table_rows_outlined, size: 18),
                        label: Text(t.tablesTitle, key: const ValueKey('showTables')),
                      ),
                      ButtonSegment(
                        value: DatabaseView.query,
                        icon: const Icon(Icons.code_rounded, size: 18),
                        label: Text(t.sqlQuery, key: const ValueKey('showQuery')),
                      ),
                    ],
                    selected: {view},
                    onSelectionChanged: (chosen) => databases.show(chosen.single),
                  ),
                ),
              ),
              Divider(height: 1, color: c.line),
              Expanded(child: view == DatabaseView.query ? query : _RowsView(browser: database.browser)),
            ],
          ),
        ),
      ],
    );
  }

  Widget _heading(BuildContext context) {
    final t = AppLocalizations.of(context);
    final others = database.browser.databases;
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(4, 6, 4, 2),
      child: Row(
        children: [
          IconButton(
            key: const ValueKey('allDatabases'),
            tooltip: t.allDatabases,
            icon: const BackButtonIcon(),
            iconSize: 20,
            onPressed: onLeave,
          ),
          Expanded(
            child: ActionMenuButton<String>(
              key: const ValueKey('databaseMenu'),
              tooltip: t.databaseLabel,
              enabled: others.length > 1,
              onSelected: onSwitch,
              itemBuilder: (context) => [
                for (final name in others)
                  CheckedPopupMenuItem(
                    key: ValueKey('database-$name'),
                    value: name,
                    checked: name == database.name,
                    child: Text(name, textDirection: TextDirection.ltr, style: panelCode),
                  ),
              ],
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        database.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textDirection: TextDirection.ltr,
                        style: panelCode.copyWith(fontSize: 14, fontWeight: FontWeight.w700),
                      ),
                    ),
                    if (others.length > 1) const Icon(Icons.arrow_drop_down_rounded),
                  ],
                ),
              ),
            ),
          ),
          IconButton(
            key: const ValueKey('refreshTables'),
            tooltip: t.refresh,
            icon: const Icon(Icons.refresh_rounded),
            iconSize: 20,
            onPressed: database.browser.loading ? null : database.browser.load,
          ),
          if (!isDesktopLayout(context))
            IconButton(
              key: const ValueKey('showQuery'),
              tooltip: t.sqlQuery,
              icon: const Icon(Icons.code_rounded),
              onPressed: () => databases.show(DatabaseView.query),
            ),
        ],
      ),
    );
  }
}

class _BackToTables extends StatelessWidget {
  const _BackToTables({required this.onBack});

  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) => IconButton(
    key: const ValueKey('backToTables'),
    tooltip: AppLocalizations.of(context).tablesTitle,
    icon: const BackButtonIcon(),
    iconSize: 20,
    onPressed: onBack,
  );
}

class _RelationList extends StatefulWidget {
  _RelationList({required this.browser, required this.onShow}) : super(key: ObjectKey(browser));

  final DatabaseBrowser browser;
  final ValueChanged<Relation> onShow;

  @override
  State<_RelationList> createState() => _RelationListState();
}

class _RelationListState extends State<_RelationList> {
  var _filter = '';

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.browser,
    builder: (context, _) {
      final t = AppLocalizations.of(context);
      final c = context.colors;
      final all = widget.browser.relations;
      if (all == null) {
        return switch (widget.browser.problem) {
          null => const Center(child: CircularProgressIndicator()),
          final problem => Align(
            alignment: Alignment.topCenter,
            child: DatabaseProblemBar(
              text: databaseErrorText(t, problem),
              action: t.tryAgain,
              onAction: widget.browser.load,
            ),
          ),
        };
      }
      final shown = [
        for (final relation in all)
          if (matchesWords(_filter, [relation.schema, relation.name])) relation,
      ];
      final schemas = {for (final relation in all) relation.schema};
      final rows = <Object>[
        for (final (index, relation) in shown.indexed) ...[
          if (schemas.length > 1 && (index == 0 || shown[index - 1].schema != relation.schema)) relation.schema,
          relation,
        ],
      ];
      return Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: SearchBox(
              fieldKey: const ValueKey('filterTables'),
              hint: t.filterTables,
              onChanged: (text) => setState(() => _filter = text),
            ),
          ),
          Expanded(
            child: rows.isEmpty
                ? PanelNote(all.isEmpty ? t.noTables : t.nothingMatches)
                : ListView.builder(
                    itemCount: rows.length,
                    itemBuilder: (context, index) => switch (rows[index]) {
                      final Relation relation => ListTile(
                        key: ValueKey('relation-${relation.schema}.${relation.name}'),
                        dense: true,
                        selected: widget.browser.chosen == relation,
                        selectedTileColor: c.brand.withValues(alpha: 0.12),
                        leading: Icon(
                          relation.kind == RelationKind.view ? Icons.visibility_outlined : Icons.table_rows_outlined,
                          size: 18,
                          color: c.muted,
                        ),
                        minLeadingWidth: 18,
                        title: Text(
                          relation.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textDirection: TextDirection.ltr,
                          textAlign: startOf(context),
                          style: panelCode,
                        ),
                        onTap: () => widget.onShow(relation),
                      ),
                      final schema => Padding(
                        padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 2),
                        child: Text(
                          ltr('$schema'),
                          style: TextStyle(color: c.muted, fontSize: 12, fontWeight: FontWeight.w700),
                        ),
                      ),
                    },
                  ),
          ),
        ],
      );
    },
  );
}

class _RowsView extends StatefulWidget {
  _RowsView({required this.browser, this.back}) : super(key: ObjectKey(browser));

  final DatabaseBrowser browser;
  final Widget? back;

  @override
  State<_RowsView> createState() => _RowsViewState();
}

class _RowsViewState extends State<_RowsView> {
  late final _filter = TextEditingController(text: _browser.wantedFilter);
  late var _filtered = _browser.chosen;
  var _columns = false;

  DatabaseBrowser get _browser => widget.browser;

  @override
  void initState() {
    super.initState();
    _browser.addListener(_follow);
  }

  void _follow() {
    if (_browser.chosen == _filtered) return;
    _filtered = _browser.chosen;
    _filter.clear();
  }

  @override
  void dispose() {
    _browser.removeListener(_follow);
    _filter.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _browser,
    builder: (context, _) {
      final t = AppLocalizations.of(context);
      final chosen = _browser.chosen;
      if (chosen == null) return const SizedBox.shrink();
      final shown = _browser.shown;
      final problem = _browser.problem;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _bar(context, chosen),
          if (problem != null)
            DatabaseProblemBar(
              text: databaseErrorText(t, problem),
              action: t.tryAgain,
              onAction: _browser.loading ? null : _browser.refresh,
            ),
          SizedBox(height: 2, child: _browser.loading ? const LinearProgressIndicator() : null),
          Expanded(
            child: switch (shown) {
              null => const SizedBox.shrink(),
              _ when _columns => _Columns(shown.columns),
              _ when shown.rows.rows.isEmpty => PanelNote(t.noRows),
              _ => ResultGrid(table: shown.rows, order: shown.order, onSort: _browser.sort),
            },
          ),
          if (shown != null && !_columns) _pages(context, shown),
        ],
      );
    },
  );

  Widget _bar(BuildContext context, Relation chosen) {
    final t = AppLocalizations.of(context);
    final name = Text(
      isDesktopLayout(context) ? '${chosen.schema}.${chosen.name}' : chosen.name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textDirection: TextDirection.ltr,
      style: panelCode.copyWith(fontSize: 14, fontWeight: FontWeight.w700),
    );
    final parts = SegmentedButton<bool>(
      showSelectedIcon: false,
      segments: [
        ButtonSegment(value: false, label: Text(t.tableRows, key: const ValueKey('showRows'))),
        ButtonSegment(value: true, label: Text(t.tableColumns, key: const ValueKey('showColumns'))),
      ],
      selected: {_columns},
      onSelectionChanged: (chosen) => setState(() => _columns = chosen.single),
    );
    final where = TextField(
      key: const ValueKey('rowFilter'),
      controller: _filter,
      autocorrect: false,
      enableSuggestions: false,
      textDirection: TextDirection.ltr,
      style: panelCode,
      onSubmitted: _browser.filter,
      decoration: InputDecoration(
        isDense: true,
        labelText: t.rowsWhere,
        suffixIcon: ListenableBuilder(
          listenable: _filter,
          builder: (context, _) => _filter.text.isEmpty
              ? const SizedBox.shrink()
              : IconButton(
                  key: const ValueKey('clearRowFilter'),
                  tooltip: t.clearSearch,
                  icon: const Icon(Icons.close_rounded, size: 18),
                  onPressed: () {
                    _filter.clear();
                    _browser.filter('');
                  },
                ),
        ),
      ),
    );
    final refresh = IconButton(
      key: const ValueKey('refreshRows'),
      tooltip: t.refresh,
      icon: const Icon(Icons.refresh_rounded, size: 20),
      onPressed: _browser.loading ? null : _browser.refresh,
    );
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 4, 8),
      child: isDesktopLayout(context)
          ? Row(
              spacing: 12,
              children: [
                ConstrainedBox(constraints: const BoxConstraints(maxWidth: 260), child: name),
                parts,
                Expanded(child: _columns ? const SizedBox.shrink() : where),
                refresh,
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 8,
              children: [
                Row(
                  children: [
                    ?widget.back,
                    Expanded(
                      child: Align(alignment: AlignmentDirectional.centerStart, child: name),
                    ),
                    parts,
                    refresh,
                  ],
                ),
                if (!_columns) Padding(padding: const EdgeInsetsDirectional.only(end: 8), child: where),
              ],
            ),
    );
  }

  Widget _pages(BuildContext context, ShownRows shown) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final count = shown.rows.rows.length;
    final noKey = shown.hasMore && !_browser.hasKey;
    return Container(
      color: c.well,
      padding: const EdgeInsetsDirectional.only(start: 16, end: 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              noKey
                  ? t.pagesNeedKey(DatabaseBrowser.rowsInPage)
                  : count == 0
                  ? ''
                  : ltr('${shown.offset + 1} - ${shown.offset + count}'),
              key: const ValueKey('shownRows'),
              style: TextStyle(color: c.muted, fontSize: 12.5),
            ),
          ),
          IconButton(
            key: const ValueKey('previousPage'),
            tooltip: t.previousPage,
            icon: const Icon(Icons.chevron_left_rounded),
            onPressed: _browser.mayGoBack && !_browser.loading ? () => _browser.turnPage(-1) : null,
          ),
          IconButton(
            key: const ValueKey('nextPage'),
            tooltip: t.nextPage,
            icon: const Icon(Icons.chevron_right_rounded),
            onPressed: _browser.mayGoOn && !_browser.loading ? () => _browser.turnPage(1) : null,
          ),
        ],
      ),
    );
  }
}

class _Columns extends StatelessWidget {
  const _Columns(this.columns);

  final List<RelationColumn> columns;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return ListView.separated(
      itemCount: columns.length,
      separatorBuilder: (_, _) => Divider(height: 1, color: c.line),
      itemBuilder: (context, index) {
        final (:name, :type, :required, :isKey) = columns[index];
        return ListTile(
          key: ValueKey('columnOf-$name'),
          dense: true,
          leading: Icon(isKey ? Icons.key_rounded : Icons.view_column_outlined, size: 18, color: c.muted),
          title: Text(name, textDirection: TextDirection.ltr, textAlign: startOf(context), style: panelCode),
          subtitle: Text(
            [type, if (isKey) 'PRIMARY KEY' else if (required) 'NOT NULL'].join('  ·  '),
            textDirection: TextDirection.ltr,
            textAlign: startOf(context),
            style: panelCode.copyWith(fontSize: 12, color: c.muted),
          ),
        );
      },
    );
  }
}
