import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../cloud/aws.dart';
import '../cloud/azure.dart';
import '../cloud/cloud_machine.dart';
import '../cloud/cloud_merge.dart';
import '../cloud/cloud_refresher.dart';
import '../l10n/app_localizations.dart';
import '../theme.dart';
import '../vault/groups.dart';
import '../vault/host_folders.dart';
import '../vault/models.dart';
import '../vault/take_back.dart';
import '../vault/vault.dart';
import 'cloud_problems.dart';
import 'draft_editing.dart';
import 'form_section.dart';
import 'group_dialogs.dart';
import 'page_or_dialog.dart';
import 'suggestions.dart';
import 'undo.dart';
import 'vault_screen.dart' show NoticeBox;

Future<void> showCloudLink(
  BuildContext context,
  Vault vault, {
  required CloudProvider provider,
  CloudLinkEntry? link,
}) async {
  if (!CloudRefresher.of(vault).isOpen) return;
  Vault? chosen;
  await showPageOrDialog(
    context,
    ({required asDialog}) => CloudLinkPage(
      vault: vault,
      provider: provider,
      link: link,
      onVault: (other) => chosen = other,
      asDialog: asDialog,
    ),
  );
  if (chosen case final other? when context.mounted) return showCloudLink(context, other, provider: provider);
}

class _Credential {
  const _Credential(this.name, {this.secret = false, this.optional = false});

  final String name;
  final bool secret;
  final bool optional;

  static const _accessKeyId = 'access_key_id';
  static const _sessionToken = 'session_token';

  static List<_Credential> of(CloudProvider provider) => switch (provider) {
    CloudProvider.aws => const [
      _Credential(_accessKeyId),
      _Credential('secret_access_key', secret: true),
      _Credential(_sessionToken, secret: true, optional: true),
    ],
    CloudProvider.digitalOcean || CloudProvider.hetzner => const [_Credential('token', secret: true)],
    CloudProvider.azure => const [
      _Credential('tenant_id'),
      _Credential('client_id'),
      _Credential('client_secret', secret: true),
      _Credential('subscription_id', optional: true),
    ],
  };
}

const _awsPolicy = '''
{
 "Version": "2012-10-17",
 "Statement": [{
  "Effect": "Allow",
  "Action": [
   "ec2:DescribeInstances",
   "ec2:DescribeImages",
   "lightsail:GetInstances"
  ],
  "Resource": "*"
 }]
}''';

const _azureActions = '''
Microsoft.Compute/virtualMachines/read
Microsoft.Compute/virtualMachines/instanceView/read
Microsoft.Network/networkInterfaces/read
Microsoft.Network/publicIPAddresses/read
Microsoft.Resources/subscriptions/read''';

class CloudLinkPage extends StatefulWidget {
  const CloudLinkPage({
    super.key,
    required this.vault,
    required this.provider,
    this.link,
    this.onVault,
    this.asDialog = false,
  });

  final Vault vault;
  final CloudProvider provider;
  final CloudLinkEntry? link;
  final ValueChanged<Vault>? onVault;
  final bool asDialog;

  @override
  State<CloudLinkPage> createState() => _CloudLinkPageState();
}

class _CloudLinkPageState extends State<CloudLinkPage> with DraftEditing<CloudLinkPage, CloudLinkEntry> {
  final _form = GlobalKey<FormState>();
  late final _credentials = {for (final c in _Credential.of(widget.provider)) c: TextEditingController()};
  final _group = TextEditingController();
  final _region = TextEditingController();
  final _onlyTagged = TextEditingController();
  final _subgroupTag = TextEditingController();
  final _groupUsername = TextEditingController();
  var _usernameOfGroup = '';
  late final _refresher = CloudRefresher.of(vault);
  late final _newGroupId = vault.newId();
  late final _hostIdSeed = widget.link?.hostIdSeed ?? vault.newId();
  late final _formerSeeds = widget.link?.formerSeeds ?? seedsLeftBehind(vault, widget.provider);

  var _regions = const <String>[];
  var _services = const {AwsService.ec2};
  var _address = CloudAddress.publicIp;
  var _tags = const {CloudTagSource.labels};
  var _subgroups = CloudSubgroups.none;
  var _userFromGroup = false;
  var _withStopped = true;
  var _refreshOnStart = false;
  var _problems = const <CloudProblem>[];
  bool _checked = false;
  bool _startedReading = false;

  @override
  Vault get vault => widget.vault;

  @override
  late final String entryId = widget.link?.id ?? vault.newId();

  @override
  String get draftName => _group.text.trim();

  @override
  VoidCallback? get onPanelDone => null;

  @override
  EditorGuard? get guard => null;

  CloudLinkEntry? get _saved => vault.entry<CloudLinkEntry>(entryId);

  GroupEntry? get _linkedGroup => vault.entry<GroupEntry>(_saved?.groupId);

  GroupEntry? get _chosenGroup => _linkedGroup ?? vault.groupNamed(canonicalGroup(_group.text));

  bool get _reading => _refresher.isRunning(entryId);

  Iterable<TextEditingController> get _texts => [
    ..._credentials.values,
    _group,
    _region,
    _onlyTagged,
    _subgroupTag,
    _groupUsername,
  ];

  @override
  void initState() {
    super.initState();
    fillFrom(widget.link);
    startEditing();
    for (final text in _texts) {
      text.addListener(draftChanged);
    }
    _group.addListener(_groupChanged);
    _refresher.addListener(_refresherChanged);
  }

  @override
  void dispose() {
    _refresher.removeListener(_refresherChanged);
    if (_startedReading) _refresher.cancel(entryId);
    super.dispose();
    for (final text in _texts) {
      text.dispose();
    }
  }

  void _refresherChanged() {
    if (mounted) setState(() {});
  }

  void _showUsernameOfGroup() => _groupUsername.text = _usernameOfGroup = _chosenGroup?.username ?? '';

  bool get _usernameWasTyped => _groupUsername.text.trim() != _usernameOfGroup;

  void _groupChanged() {
    if (!_usernameWasTyped) return _showUsernameOfGroup();
    _usernameOfGroup = _chosenGroup?.username ?? '';
  }

  @override
  void fillFrom(CloudLinkEntry? entry) {
    for (final MapEntry(key: credential, value: text) in _credentials.entries) {
      text.text = credential.secret ? '' : entry?.credentials[credential.name] ?? '';
    }
    _group.text = entry == null ? widget.provider.title : _linkedGroup?.name ?? widget.provider.title;
    _showUsernameOfGroup();
    if (entry == null) return;
    _onlyTagged.text = entry.onlyTagged;
    _subgroupTag.text = entry.subgroupTag;
    _regions = entry.regions;
    _services = entry.services;
    _address = entry.address;
    _tags = entry.tags;
    _subgroups = entry.subgroups;
    _userFromGroup = entry.userFromGroup;
    _withStopped = entry.withStopped;
    _refreshOnStart = entry.refreshOnStart;
  }

  String _credential(String name) => _credentials.entries.firstWhere((e) => e.key.name == name).value.text.trim();

  String? _keptSecret(_Credential credential) {
    final saved = widget.link?.credentials ?? const {};
    final isOfAnotherKey =
        credential.name == _Credential._sessionToken &&
        saved[_Credential._accessKeyId] != _credential(_Credential._accessKeyId);
    return credential.secret && !isOfAnotherKey ? saved[credential.name] : null;
  }

  List<String> get _regionsWithTyped {
    final typed = _region.text.trim().toLowerCase();
    return looksLikeAwsRegion(typed) && !_regions.contains(typed) ? [..._regions, typed] : _regions;
  }

  @override
  CloudLinkEntry get draft => CloudLinkEntry(
    id: entryId,
    provider: widget.provider,
    groupId: _chosenGroup?.id ?? _newGroupId,
    hostIdSeed: _hostIdSeed,
    formerSeeds: _formerSeeds,
    credentials: {
      for (final MapEntry(key: credential, value: text) in _credentials.entries)
        credential.name: ?text.text.trim().isEmpty ? _keptSecret(credential) : text.text.trim(),
    },
    regions: _regionsWithTyped,
    services: _services,
    address: _address,
    tags: _tags,
    subgroups: _subgroups,
    subgroupTag: _subgroupTag.text.trim(),
    userFromGroup: _userFromGroup,
    onlyTagged: _onlyTagged.text.trim(),
    withStopped: _withStopped,
    refreshOnStart: _refreshOnStart,
  );

  bool get _isAws => widget.provider == CloudProvider.aws;

  @override
  bool get draftIsValid =>
      canonicalGroup(_group.text).isNotEmpty &&
      _credentials.entries.every((e) => _credentialProblem(e.key, e.value.text) == null) &&
      (_subgroups != CloudSubgroups.tag || _subgroupTag.text.trim().isNotEmpty) &&
      (!_isAws || (_services.isNotEmpty && _regionsWithTyped.isNotEmpty));

  _CredentialProblem? _credentialProblem(_Credential credential, String typed) {
    final text = typed.trim();
    if (text.isEmpty) {
      return credential.optional || _keptSecret(credential) != null ? null : _CredentialProblem.missing;
    }
    final isId = switch (credential.name) {
      'tenant_id' => looksLikeAzureTenant(text),
      'client_id' || 'subscription_id' => looksLikeAzureId(text),
      _ => true,
    };
    return isId ? null : _CredentialProblem.notAnId;
  }

  GroupEntry? get _changedGroup {
    final group = _chosenGroup ?? GroupEntry(id: _newGroupId, name: canonicalGroup(_group.text));
    final username = _groupUsername.text.trim();
    final isNew = _chosenGroup == null;
    if (!_userFromGroup || !_usernameWasTyped || (group.username ?? '') == username) return isNew ? group : null;
    return group.withUsername(username.isEmpty ? null : username);
  }

  @override
  bool get hasUnsavedChanges => super.hasUnsavedChanges || (widget.link != null && _changedGroup != null);

  @override
  Iterable<VaultEntry> get savedAlongside => [?_changedGroup];

  @override
  void showInvalidFields() {
    setState(() => _checked = true);
    _form.currentState?.validate();
  }

  Future<void> _saveAndRefresh() async {
    if (!draftIsValid) return showInvalidFields();
    setState(() {
      _problems = const [];
      _startedReading = true;
    });
    final read = draft;
    final CloudListing listing;
    try {
      listing = await _refresher.list(read);
    } on CloudCancelled {
      return;
    } finally {
      _startedReading = false;
    }
    if (!mounted) return;
    if (listing.read.isEmpty && listing.problems.isNotEmpty) {
      setState(() => _problems = listing.problems);
      return;
    }
    if (!await saveDraft()) return;
    await _refresher.apply(read, listing);
    await saveAndClose();
  }

  Future<void> _unlink() async {
    final t = AppLocalizations.of(context);
    final link = _saved!;
    final show = undoOf(context);
    show(t.cloudUnlinked(link.provider.title), await changeForNow(vault, deleting: linkWithItsRefresh(vault, link)));
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return asksBeforeLeaving(
      Scaffold(
        appBar: pageOrDialogBar(context, widget.provider.title, asDialog: widget.asDialog),
        body: AbsorbPointer(
          absorbing: _reading,
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 620),
              child: Form(
                key: _form,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const SizedBox(height: 8),
                      vaultField(widget.onVault),
                      if (vault is SharedVault && widget.link == null) ...[
                        NoticeBox(
                          key: const ValueKey('cloudSharedKey'),
                          icon: Icons.warning_amber_rounded,
                          color: c.danger,
                          text: t.cloudSharedKey,
                        ),
                        _between,
                      ],
                      _permission(t),
                      ..._account(t),
                      ..._machines(t),
                      ..._hosts(t),
                      const SizedBox(height: 18),
                      Text(
                        '${t.cloudRefreshRules} ${t.cloudGroupSettingsNote}',
                        style: TextStyle(color: c.muted, height: 1.5),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        bottomNavigationBar: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [if (_problems.isNotEmpty) _failure(t), if (saveFailed) saveFailure(), _footer(t)],
        ),
      ),
    );
  }

  Widget _failure(AppLocalizations t) {
    final c = context.colors;
    const shown = 3;
    return Container(
      key: const ValueKey('cloudFailure'),
      color: Color.alphaBlend(c.danger.withValues(alpha: 0.1), c.surface),
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final problem in _problems.take(shown))
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.error_outline_rounded, size: 18, color: c.danger),
                  const SizedBox(width: 10),
                  Expanded(child: Text(cloudProblemText(t, problem), style: const TextStyle(height: 1.4))),
                ],
              ),
            ),
          if (_problems.length > shown) Text(t.cloudProblemsMore(_problems.length - shown)),
          TextButton(key: const ValueKey('cloudSaveOnly'), onPressed: saveAndClose, child: Text(t.cloudSaveOnly)),
        ],
      ),
    );
  }

  Widget _footer(AppLocalizations t) => FormFooter(
    children: _reading
        ? [
            const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2)),
            Expanded(child: Text(t.cloudReading, key: const ValueKey('cloudReading'))),
            TextButton(
              key: const ValueKey('cloudCancel'),
              onPressed: () => _refresher.cancel(entryId),
              child: Text(t.cancel),
            ),
          ]
        : [
            if (_saved != null)
              Expanded(
                flex: 2,
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton(
                    key: const ValueKey('cloudUnlink'),
                    style: TextButton.styleFrom(foregroundColor: context.colors.danger),
                    onPressed: _unlink,
                    child: Text(t.cloudUnlink, overflow: TextOverflow.ellipsis),
                  ),
                ),
              ),
            Expanded(
              flex: 3,
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: FilledButton(
                  key: const ValueKey('cloudSave'),
                  onPressed: _saveAndRefresh,
                  child: Text(
                    widget.link == null ? t.cloudLinkAction : t.cloudSaveAction,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ),
          ],
  );

  Widget _permission(AppLocalizations t) {
    final (text, needed) = switch (widget.provider) {
      CloudProvider.aws => (t.cloudPermissionAws, _awsPolicy),
      CloudProvider.digitalOcean => (t.cloudPermissionDigitalOcean, 'droplet:read\ntag:read'),
      CloudProvider.azure => (t.cloudPermissionAzure, _azureActions),
      CloudProvider.hetzner => (t.cloudPermissionHetzner, 'Read'),
    };
    final c = context.colors;
    return FormFold(
      key: const ValueKey('cloudPermission'),
      icon: Icons.verified_user_outlined,
      title: t.cloudPermissionTitle,
      summary: t.cloudPermissionSummary,
      open: widget.link == null,
      children: [
        Text(text, style: TextStyle(color: c.muted, height: 1.5)),
        const SizedBox(height: 10),
        Container(
          decoration: BoxDecoration(
            color: c.field,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: c.line),
          ),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
                    child: SelectableText(
                      needed,
                      style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12, height: 1.45),
                    ),
                  ),
                ),
                IconButton(
                  key: const ValueKey('cloudCopyPermission'),
                  tooltip: t.copy,
                  icon: const Icon(Icons.copy_rounded, size: 18),
                  onPressed: () => Clipboard.setData(ClipboardData(text: needed)),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  static const _between = SizedBox(height: 14);

  List<Widget> _account(AppLocalizations t) => [
    FormSectionTitle(t.cloudSectionAccount),
    for (final (i, credential) in _credentials.keys.indexed) ...[
      if (i > 0) _between,
      _credentialField(t, credential, _credentials[credential]!),
    ],
    if (_isAws) ...[_between, ..._awsPlaces(t)],
  ];

  Widget _credentialField(AppLocalizations t, _Credential credential, TextEditingController text) => TextFormField(
    key: ValueKey('cloud-${credential.name}'),
    controller: text,
    obscureText: credential.secret,
    autocorrect: false,
    enableSuggestions: false,
    textDirection: TextDirection.ltr,
    validator: (typed) => switch (_credentialProblem(credential, typed ?? '')) {
      null => null,
      _CredentialProblem.missing => t.cloudFieldMissing,
      _CredentialProblem.notAnId => t.cloudIdInvalid,
    },
    decoration: InputDecoration(
      labelText: switch (credential.name) {
        'access_key_id' => t.cloudAccessKeyId,
        'secret_access_key' => t.cloudSecretAccessKey,
        'session_token' => t.cloudSessionToken,
        'tenant_id' => t.cloudTenantId,
        'client_id' => t.cloudClientId,
        'client_secret' => t.cloudClientSecret,
        'subscription_id' => t.cloudSubscriptionId,
        _ => t.cloudToken,
      },
      helperText: _keptSecret(credential) != null
          ? t.cloudSecretSaved
          : switch (credential.name) {
              'session_token' => t.cloudSessionTokenHelp,
              'client_secret' => t.cloudClientSecretHelp,
              'subscription_id' => t.cloudSubscriptionIdHelp,
              _ => null,
            },
      helperMaxLines: 3,
      errorMaxLines: 3,
    ),
  );

  List<Widget> _awsPlaces(AppLocalizations t) {
    final typed = _region.text.trim();
    return [
      _choices(
        t.cloudServices,
        {for (final service in AwsService.values) service: service.title},
        _services,
        (services) => _services = services,
        error: _checked && _services.isEmpty ? t.cloudServiceMissing : null,
      ),
      _between,
      SuggestionField(
        fieldKey: const ValueKey('cloudRegion'),
        controller: _region,
        suggestionsFor: (typed) => [
          for (final region in awsRegions)
            if (!_regions.contains(region) && region.contains(typed.trim().toLowerCase())) region,
        ],
        onChosen: _addRegion,
        onSubmitted: _addRegion,
        decoration: InputDecoration(
          labelText: t.cloudRegions,
          hintText: t.cloudRegionHint,
          errorText: !_checked || _regionsWithTyped.isNotEmpty
              ? null
              : typed.isEmpty
              ? t.cloudRegionMissing
              : t.cloudRegionInvalid,
        ),
      ),
      if (_regions.isNotEmpty) ...[
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final region in _regions)
              InputChip(
                key: ValueKey('cloudRegion-$region'),
                label: Text(region),
                deleteButtonTooltipMessage: t.cloudRemoveRegion(region),
                onDeleted: () => change(() => _regions = [..._regions.where((r) => r != region)]),
              ),
          ],
        ),
      ],
    ];
  }

  void _addRegion(String text) {
    if (!looksLikeAwsRegion(text.trim().toLowerCase())) return showInvalidFields();
    final regions = _regionsWithTyped;
    _region.clear();
    change(() => _regions = regions);
  }

  Widget _choices<T extends Enum>(
    String label,
    Map<T, String> names,
    Set<T> chosen,
    void Function(Set<T> chosen) choose, {
    String? error,
  }) => InputDecorator(
    decoration: InputDecoration(labelText: label, errorText: error),
    child: Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final MapEntry(key: value, value: name) in names.entries)
          FilterChip(
            key: ValueKey('cloud-${value.name}'),
            label: Text(name),
            selected: chosen.contains(value),
            onSelected: (on) =>
                change(() => choose(on ? {...chosen, value} : {...chosen.where((other) => other != value)})),
          ),
      ],
    ),
  );

  List<Widget> _machines(AppLocalizations t) => [
    FormSectionTitle(t.cloudSectionWhich),
    TextFormField(
      key: const ValueKey('cloudOnlyTagged'),
      controller: _onlyTagged,
      autocorrect: false,
      textDirection: TextDirection.ltr,
      decoration: InputDecoration(
        labelText: t.cloudOnlyTagged,
        hintText: 'env=production',
        helperText: t.cloudOnlyTaggedHelp,
        helperMaxLines: 3,
      ),
    ),
    _switch('cloudWithStopped', t.cloudWithStopped, _withStopped, (on) => _withStopped = on),
    _switch('cloudRefreshOnStart', t.cloudRefreshOnStart, _refreshOnStart, (on) => _refreshOnStart = on),
  ];

  Widget _switch(String key, String label, bool value, void Function(bool on) set) => SwitchListTile(
    key: ValueKey(key),
    contentPadding: EdgeInsets.zero,
    title: Text(label),
    value: value,
    onChanged: (on) => change(() => set(on)),
  );

  List<Widget> _hosts(AppLocalizations t) => [
    FormSectionTitle(t.cloudSectionHosts),
    if (_linkedGroup == null) ...[
      GroupField(fieldKey: const ValueKey('cloudGroup'), vault: vault, controller: _group),
      if (_checked && canonicalGroup(_group.text).isEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(t.cloudGroupMissing, style: TextStyle(color: context.colors.danger, fontSize: 12.5)),
        ),
      _between,
    ],
    _dropdown('cloudAddress', t.cloudAddress, _address, {
      CloudAddress.publicIp: t.cloudAddressPublic,
      CloudAddress.privateIp: t.cloudAddressPrivate,
      CloudAddress.ipv6: t.cloudAddressIpv6,
      if (widget.provider != CloudProvider.digitalOcean) CloudAddress.dnsName: t.cloudAddressDns,
    }, (value) => _address = value),
    _between,
    _dropdown(
      'cloudUsername',
      t.usernameLabel,
      _userFromGroup,
      {false: t.cloudUserByMachine, true: t.cloudUserFromGroup},
      (value) => _userFromGroup = value,
      help: _userFromGroup ? null : t.cloudUserByMachineHelp,
    ),
    if (_userFromGroup) ...[
      _between,
      TextFormField(
        key: const ValueKey('cloudGroupUsername'),
        controller: _groupUsername,
        autocorrect: false,
        textDirection: TextDirection.ltr,
        decoration: InputDecoration(labelText: t.cloudGroupUsername),
      ),
    ],
    _between,
    _choices(
      t.cloudTagsFrom,
      {
        CloudTagSource.labels: t.cloudTagsLabels,
        CloudTagSource.region: t.cloudTagsRegion,
        CloudTagSource.size: t.cloudTagsSize,
      },
      _tags,
      (tags) => _tags = tags,
    ),
    _between,
    _dropdown('cloudSubgroups', t.cloudSubgroups, _subgroups, {
      CloudSubgroups.none: t.cloudSubgroupsNone,
      CloudSubgroups.region: t.cloudSubgroupsRegion,
      CloudSubgroups.tag: t.cloudSubgroupsTag,
    }, (value) => _subgroups = value),
    if (_subgroups == CloudSubgroups.tag) ...[
      _between,
      TextFormField(
        key: const ValueKey('cloudSubgroupTag'),
        controller: _subgroupTag,
        autocorrect: false,
        textDirection: TextDirection.ltr,
        validator: (typed) => (typed ?? '').trim().isEmpty ? t.cloudSubgroupTagMissing : null,
        decoration: InputDecoration(
          labelText: t.cloudSubgroupTag,
          hintText: 'env',
          helperText: t.cloudSubgroupTagHelp,
          helperMaxLines: 3,
        ),
      ),
    ],
  ];

  Widget _dropdown<T extends Object>(
    String key,
    String label,
    T value,
    Map<T, String> names,
    void Function(T value) choose, {
    String? help,
  }) => DropdownButtonFormField<T>(
    key: ValueKey(key),
    initialValue: value,
    isExpanded: true,
    decoration: InputDecoration(
      labelText: label,
      helperText: help,
      helperMaxLines: 3,
      contentPadding: context.shape.choicePadding,
    ),
    items: [
      for (final MapEntry(key: value, value: name) in names.entries)
        DropdownMenuItem(
          value: value,
          child: Text(name, overflow: TextOverflow.ellipsis),
        ),
    ],
    onChanged: (value) => change(() => choose(value!)),
  );
}

enum _CredentialProblem { missing, notAnId }
