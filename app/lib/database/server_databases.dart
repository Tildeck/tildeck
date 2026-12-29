import 'package:flutter/foundation.dart';

import '../ssh/containers.dart';
import '../ssh/server_link.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import '../vault/when_unlocked.dart';
import 'database_access.dart';
import 'database_browser.dart';
import 'database_connection.dart';
import 'database_editor.dart';
import 'database_kind.dart';
import 'docker_databases.dart';

typedef SignInDraft = ({DatabasePlace place, DatabaseSignIn signIn, DatabaseEntry? saved});

typedef AccessTo =
    DatabaseAccess Function(ServerLink link, DockerDatabases docker, DatabasePlace place, DatabaseSignIn signIn);

enum DatabaseView { relations, rows, query }

class OpenDatabase {
  OpenDatabase(this.access) : browser = DatabaseBrowser(access.connect), editor = DatabaseEditor(access.connect);

  final DatabaseAccess access;
  final DatabaseBrowser browser;
  final DatabaseEditor editor;
  DatabaseView view = DatabaseView.relations;
  String sql = '';

  String get name => access.signIn.database;
  bool get closingInterrupts => editor.running || editor.inTransaction;
  bool get isConnected => browser.isConnected || editor.isConnected;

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

  bool get maySave => _savedOn != null;

  String? get _savedOn => switch (vault) {
    final vault? when vault.entry<HostEntry>(hostId) != null => hostId,
    _ => null,
  };

  List<DatabaseEntry> get saved => switch (_savedOn) {
    final host? => vault!.databasesOn(host),
    null => const [],
  };

  Future<void> find() async {
    finding = true;
    findingProblem = null;
    _changed();
    try {
      containers = await docker.find();
    } catch (e) {
      containers = const [];
      findingProblem = e;
    }
    finding = false;
    _changed();
  }

  bool get isBusy => finding || connecting || preparing != null;

  Future<void> removeThoseOfDeletedHosts() async {
    if (_savedOn == null) return;
    final left = vault!.databasesOfDeletedHosts;
    if (left.isNotEmpty) await vault!.putAll(const [], deleting: [for (final entry in left) entry.id]);
  }

  Future<void> openContainer(ServerContainer container) => switch (saved.where((entry) => entry.isIn(container))) {
    final known when known.length == 1 => chooseSaved(known.single),
    _ => chooseContainer(container),
  };

  Future<void> chooseContainer(ServerContainer container) => _prepare(container.id, () async {
    final settings = await docker.settingsOf(container);
    final replaced = missing;
    return (
      place: (kind: container.database!, container: container, port: replaced?.port ?? settings.port),
      signIn: replaced == null
          ? (username: settings.username, password: settings.password, database: settings.database)
          : _signInOf(replaced),
      saved: replaced,
    );
  });

  void chooseServer(DatabaseKind kind) {
    _attempt++;
    problem = null;
    missing = null;
    draft = (
      place: (kind: kind, container: null, port: kind.port),
      signIn: (username: kind.superuser, password: '', database: kind.superuser),
      saved: null,
    );
    _changed();
  }

  Future<void> chooseSaved(DatabaseEntry entry, {bool edit = false}) => _prepare(entry.id, () async {
    ServerContainer? container;
    if (entry.isInContainer) {
      final same = (await docker.find()).where(entry.isIn).toList();
      if (same.length != 1) {
        missing = entry;
        return null;
      }
      container = same.single;
    }
    return (place: (kind: entry.kind, container: container, port: entry.port), signIn: _signInOf(entry), saved: entry);
  }, connects: !edit);

  static DatabaseSignIn _signInOf(DatabaseEntry entry) =>
      (username: entry.username, password: entry.password, database: entry.database);

  Future<void> _prepare(String id, Future<SignInDraft?> Function() prepare, {bool connects = false}) async {
    final attempt = ++_attempt;
    preparing = id;
    problem = null;
    _changed();
    try {
      final prepared = await prepare();
      if (attempt != _attempt) return;
      draft = prepared;
      if (prepared != null) missing = null;
    } catch (e) {
      if (attempt == _attempt) problem = e;
    }
    if (attempt != _attempt) return;
    preparing = null;
    _changed();
    if (draft case final draft? when connects && problem == null) await connect(draft, save: true);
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
    draft = filled;
    connecting = true;
    problem = null;
    _changed();
    final access = _accessTo(link, docker, filled.place, filled.signIn);
    try {
      (await access.connect()).close();
      if (attempt != _attempt) return;
      if (save) await _save(filled);
      if (attempt != _attempt) return;
      _open(access);
      draft = null;
    } catch (e) {
      if (attempt != _attempt) return;
      problem = e;
    }
    connecting = false;
    _changed();
  }

  void _open(DatabaseAccess access) {
    final opened = open = OpenDatabase(access);
    opened.browser.addListener(_changed);
    opened.editor.addListener(_changed);
    opened.browser.load();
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

  void disconnect() => link.disconnect();

  Future<void> _save(SignInDraft filled) async {
    final host = _savedOn;
    if (host == null) return;
    final (:place, :signIn, saved: before) = filled;
    final container = place.container;
    DatabaseEntry entry(String id) => DatabaseEntry(
      id: id,
      hostId: host,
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
    final made = entry(vault!.newId());
    bool isSame(DatabaseEntry other) =>
        mapEquals({...made.dataJson(), 'password': null}, {...other.dataJson(), 'password': null});
    final known = vault!.entry<DatabaseEntry>(before?.id) ?? saved.where(isSame).firstOrNull;
    if (known == null) {
      await vault!.put(made);
    } else if (!mapEquals(made.dataJson(), known.dataJson())) {
      await vault!.put(known.changedBy(made.dataJson()));
    }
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
