import 'package:flutter/foundation.dart';

import '../ssh/containers.dart';
import '../ssh/server_link.dart';
import '../vault/models.dart';
import '../vault/take_back.dart';
import '../vault/vault.dart';
import '../vault/when_unlocked.dart';
import 'database_access.dart';
import 'database_browser.dart';
import 'database_connection.dart';
import 'database_editor.dart';
import 'database_kind.dart';
import 'docker_databases.dart';

typedef SignInDraft = ({DatabasePlace place, DatabaseSignIn signIn, DatabaseEntry? saved, bool isEdit});

typedef AccessTo =
    DatabaseAccess Function(ServerLink link, DockerDatabases docker, DatabasePlace place, DatabaseSignIn signIn);

enum DatabaseView { relations, rows, query }

class OpenDatabase {
  OpenDatabase(this.access, [DatabaseConnection? first]) : browser = DatabaseBrowser(access.connect, first);

  DatabaseAccess access;
  DatabaseBrowser browser;
  late final editor = DatabaseEditor(() => access.connect());
  DatabaseView view = DatabaseView.relations;
  String sql = '';

  String get name => access.signIn.database;
  bool get closingInterrupts => editor.running || editor.inTransaction;
  bool get isConnected => browser.isConnected || editor.isConnected;

  void browse(String database) {
    access = access.to(database);
    final before = browser;
    browser = DatabaseBrowser(access.connect)..databases = before.databases;
    before.dispose();
    if (view == DatabaseView.rows) view = DatabaseView.relations;
  }

  void dispose() {
    browser.dispose();
    editor.dispose();
  }
}

class ServerDatabases extends ChangeNotifier {
  ServerDatabases(this.link, {this.vault, this.hostId, this._accessTo = DatabaseAccess.new, DockerDatabases? docker}) {
    this.docker = docker ?? DockerDatabases((command) async => (await link.client()).runWithResult(command));
    vault?.addListener(_vaultChanged);
  }

  final ServerLink link;
  final PersonalVault? vault;
  final String? hostId;
  late final DockerDatabases docker;
  final AccessTo _accessTo;

  List<ServerContainer>? containers;
  bool finding = false;
  Object? findingProblem;

  String? preparing;
  DatabaseEntry? missing;
  SignInDraft? draft;
  bool connecting = false;
  Object? problem;
  OpenDatabase? open;

  var _attempt = 0;
  var _disposed = false;

  HostPlace? get place => vault?.placeOf(hostId);

  bool get maySave => place?.vault.takesChanges ?? false;

  List<DatabaseEntry> get saved => switch (place) {
    (:final vault, :final host) => vault.databasesOn(host.id),
    null => const [],
  };

  Future<void> find() async {
    finding = true;
    findingProblem = null;
    _changed();
    try {
      await _search();
    } catch (e) {
      containers = const [];
      findingProblem = e;
    }
    finding = false;
    _changed();
  }

  Future<List<ServerContainer>> _search() async {
    final found = await docker.find();
    findingProblem = null;
    return containers = found;
  }

  bool get isBusy => finding || connecting || preparing != null;

  Future<void> openContainer(ServerContainer container) => switch (saved.where((entry) => entry.isIn(container))) {
    final known when known.length == 1 => chooseSaved(known.single),
    _ => chooseContainer(container),
  };

  Future<void> chooseContainer(ServerContainer container) {
    final replaced = missing?.kind == container.database ? missing : null;
    return _prepare(container.id, () async {
      final settings = await docker.settingsOf(container);
      final signIn = (username: settings.username, password: settings.password, database: settings.database);
      final known =
          replaced ?? saved.where((entry) => entry.isIn(container) && _isSameAccount(entry, signIn)).firstOrNull;
      return (
        place: (kind: container.database!, container: container, port: known?.port ?? settings.port),
        signIn: known == null ? signIn : _signInOf(known),
        saved: known,
        isEdit: replaced != null,
      );
    });
  }

  void chooseServer(DatabaseKind kind) {
    _attempt++;
    problem = null;
    missing = null;
    draft = (
      place: (kind: kind, container: null, port: kind.port),
      signIn: (username: kind.superuser, password: '', database: kind.ownDatabase),
      saved: null,
      isEdit: false,
    );
    _changed();
  }

  Future<void> chooseSaved(DatabaseEntry entry, {bool edit = false}) => _prepare(
    entry.id,
    () async {
      final same = entry.isInContainer ? (await _search()).where(entry.isIn).toList() : const [null];
      if (same.length != 1) return null;
      final place = (kind: entry.kind, container: same.single, port: entry.port);
      return (place: place, signIn: _signInOf(entry), saved: entry, isEdit: true);
    },
    missingWithout: entry,
    connects: !edit && !entry.asksForPassword,
  );

  static bool _isSameAccount(DatabaseEntry entry, DatabaseSignIn signIn) =>
      (entry.username, entry.database) == (signIn.username, signIn.database);

  static DatabaseSignIn _signInOf(DatabaseEntry entry) =>
      (username: entry.username, password: entry.password ?? '', database: entry.database);

  Future<void> _prepare(
    String id,
    Future<SignInDraft?> Function() prepare, {
    DatabaseEntry? missingWithout,
    bool connects = false,
  }) async {
    final attempt = ++_attempt;
    preparing = id;
    problem = null;
    _changed();
    try {
      final prepared = await prepare();
      if (attempt != _attempt) return;
      draft = prepared;
      missing = prepared == null ? missingWithout : null;
    } catch (e) {
      if (attempt == _attempt) problem = e;
    }
    if (attempt != _attempt) return;
    preparing = null;
    _changed();
    if (draft case final draft? when connects && problem == null) await connect(draft, save: false);
  }

  void _vaultChanged() {
    final holdsPassword = draft != null || missing != null || preparing != null || connecting;
    if (holdsPassword && !vault!.isUnlocked) backToList();
  }

  void backToList() {
    _attempt++;
    draft = null;
    missing = null;
    problem = null;
    preparing = null;
    connecting = false;
    _changed();
    if (containers == null && !finding) find();
  }

  Future<void> connect(SignInDraft filled, {required bool save}) async {
    final attempt = ++_attempt;
    final savesIn = save ? place?.vault : null;
    draft = filled;
    connecting = true;
    problem = null;
    _changed();
    final access = _accessTo(link, docker, filled.place, filled.signIn);
    DatabaseConnection? first;
    try {
      first = await access.connect();
      if (attempt != _attempt) return;
      if (savesIn != null) await _save(filled, savesIn);
      if (attempt != _attempt) return;
      _open(access, first);
      first = null;
      draft = null;
    } catch (e) {
      if (attempt != _attempt) return;
      problem = e;
    } finally {
      first?.close();
    }
    connecting = false;
    _changed();
  }

  void _open(DatabaseAccess access, [DatabaseConnection? first]) {
    final opened = open = OpenDatabase(access, first);
    opened.browser.addListener(_changed);
    opened.editor.addListener(() => _editorChanged(opened));
    opened.browser.load();
  }

  void _editorChanged(OpenDatabase open) {
    final database = open.editor.database;
    if (database != null && database != open.name) {
      open.browse(database);
      open.browser
        ..addListener(_changed)
        ..load();
    }
    _changed();
  }

  void switchTo(String database) {
    final before = open!;
    _open(before.access.to(database));
    open!
      ..sql = before.sql
      ..view = before.view == DatabaseView.query ? DatabaseView.query : DatabaseView.relations
      ..browser.databases = before.browser.databases;
    before.dispose();
    _changed();
  }

  void show(DatabaseView view) {
    open!.view = view;
    _changed();
  }

  void closeDatabase() {
    open?.dispose();
    open = null;
    backToList();
  }

  void reconnect() {
    final open = this.open;
    if (open == null) {
      find();
      return;
    }
    if (!open.browser.isConnected) open.browser.refresh();
    open.editor.reconnect();
  }

  void disconnect() {
    _attempt++;
    preparing = null;
    connecting = false;
    open?.browser.giveUp();
    link.disconnect();
    _changed();
  }

  Future<void> _save(SignInDraft filled, Vault savesIn) async {
    if (!maySave || this.place!.vault != savesIn) return;
    final (:vault, :host) = this.place!;
    final (:place, :signIn, :saved, :isEdit) = filled;
    final shown = saved?.hostId == host.id ? saved : null;
    final container = place.container;
    DatabaseEntry entry(String id) => DatabaseEntry(
      id: id,
      hostId: host.id,
      kind: place.kind,
      container: container?.name ?? '',
      project: container?.project ?? '',
      service: container?.service ?? '',
      number: container?.number ?? '',
      port: place.port,
      username: signIn.username,
      password: signIn.password,
      database: signIn.database,
    );
    final data = entry('').dataJson();
    bool isSame(DatabaseEntry other) =>
        (other.kind, other.port) == (place.kind, place.port) &&
        (container == null ? !other.isInContainer : other.isIn(container)) &&
        _isSameAccount(other, signIn);
    final staysItself = shown != null && (isEdit || isSame(shown));
    final opened = staysItself ? shown : this.saved.where(isSame).firstOrNull;
    if (opened != null && vault.entry<DatabaseEntry>(opened.id) == null) return;
    if (opened != null && mapEquals(data, opened.dataJson())) return;
    await vault.putAllOrNone([onLatest(vault, entry(opened?.id ?? vault.newId()), opened: opened)]);
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _attempt++;
    vault?.removeListener(_vaultChanged);
    open?.dispose();
    link.close();
    super.dispose();
  }
}
