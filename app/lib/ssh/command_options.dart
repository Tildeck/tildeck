import 'shell_words.dart';

List<String> optionsFor(ShellWord word) {
  final [command, ...rest] = word.before.isEmpty ? const [''] : word.before;
  if (command.isEmpty || word.text.isEmpty || word.isRedirected || word.quote.isNotEmpty) return const [];
  final given = rest.where((part) => !part.startsWith('-')).toList();
  final sub = given.isEmpty ? null : _options['$command ${given.first}'];
  final own = _options[command];
  final known = word.text.startsWith('-')
      ? {...?sub, ...?own}
      : given.isEmpty
      ? {...?own}
      : given.length == 1
      ? {...?sub}
      : const <String>{};
  return [
    for (final option in known)
      if (option.startsWith(word.text) && option != word.text && !rest.contains(option)) option,
  ];
}

final Map<String, List<String>> _options = {
  for (final MapEntry(:key, :value) in _commandOptions.entries) key: value.split(' '),
};

const _commandOptions = {
  'apt':
      'update upgrade install remove purge autoremove full-upgrade search show list '
      'edit-sources --yes --dry-run --no-install-recommends --upgradable --installed',
  'apt-get':
      'update upgrade install remove purge autoremove dist-upgrade clean autoclean '
      '--yes --dry-run --no-install-recommends --fix-broken',
  'cargo': 'build run test check add update clean clippy fmt publish --release --verbose --workspace --features',
  'chmod': '--recursive --verbose --reference=',
  'chown': '--recursive --verbose --no-dereference --reference=',
  'cp': '--archive --recursive --interactive --no-clobber --preserve --update --verbose',
  'crontab': '-e -l -r -u',
  'curl':
      '--location --head --output --remote-name --request --header --data --form --user --silent --show-error '
      '--fail --insecure --verbose --compressed --max-time --resolve',
  'df': '--human-readable --print-type --inodes --type --exclude-type --total',
  'dnf': 'install remove update upgrade search info list check-update autoremove clean history --assumeyes',
  'docker':
      'ps run exec logs images pull push build start stop restart rm rmi inspect stats compose volume network system '
      'cp tag login logout top events --help',
  'docker build': '--tag --file --no-cache --pull --build-arg --target --platform --progress',
  'docker compose':
      'up down ps logs exec run build pull restart stop start config top --file --project-name --env-file --profile '
      '--detach --follow --tail --build --no-deps --force-recreate --remove-orphans --volumes',
  'docker exec': '--interactive --tty --user --workdir --env --detach',
  'docker images': '--all --quiet --filter --format --no-trunc',
  'docker logs': '--follow --tail --since --until --timestamps --details',
  'docker network': 'ls create inspect rm prune connect disconnect',
  'docker ps': '--all --quiet --filter --format --size --no-trunc --latest',
  'docker rm': '--force --volumes --link',
  'docker run':
      '--detach --interactive --tty --rm --name --env --env-file --publish --volume --network --restart --user '
      '--workdir --entrypoint --memory --cpus --pull',
  'docker system': 'df prune info events',
  'docker volume': 'ls create inspect rm prune',
  'du': '--human-readable --summarize --max-depth= --all --total --exclude= --one-file-system',
  'find':
      '-name -iname -type -size -mtime -mmin -maxdepth -mindepth -path -not -user -group -perm -empty -exec -delete '
      '-print0 -newer',
  'free': '--human --mebi --gibi --total --seconds',
  'git':
      'status add commit push pull fetch checkout switch branch merge rebase log diff show stash reset restore revert '
      'clone init remote tag cherry-pick blame bisect clean config submodule worktree grep reflog rm mv --version --help',
  'git add': '--all --patch --update --force --dry-run --intent-to-add',
  'git branch':
      '--all --list --delete --move --remotes --verbose --merged --no-merged --show-current --set-upstream-to=',
  'git checkout': '-b --track --force --detach --ours --theirs --patch',
  'git clean': '--force --dry-run -d -x --interactive',
  'git clone': '--depth --branch --recurse-submodules --single-branch --bare --mirror',
  'git commit': '--message --all --amend --no-edit --signoff --fixup --allow-empty --verbose',
  'git diff': '--staged --stat --name-only --name-status --word-diff --ignore-all-space --color-words',
  'git fetch': '--all --prune --tags --depth --unshallow',
  'git log': '--oneline --graph --all --decorate --stat --patch --follow --author= --since= --grep= --max-count=',
  'git merge': '--no-ff --ff-only --squash --abort --continue --no-commit',
  'git pull': '--rebase --ff-only --no-rebase --autostash --prune',
  'git push': '--set-upstream --force-with-lease --tags --delete --all --dry-run --no-verify',
  'git rebase': '--interactive --onto --continue --abort --skip --autosquash --autostash',
  'git remote': 'add remove rename show get-url set-url prune --verbose',
  'git reset': '--soft --mixed --hard --keep --patch',
  'git restore': '--staged --worktree --source= --patch',
  'git show': '--stat --name-only --oneline --pretty=',
  'git stash': 'push pop apply list show drop clear branch --include-untracked --message',
  'git status': '--short --branch --ignored --untracked-files=',
  'git submodule': 'update add init status sync foreach --init --recursive --remote',
  'git switch': '--create --detach --force-create --track',
  'git tag': '--annotate --message --delete --list --sort= --sign',
  'git worktree': 'add list remove prune move lock unlock',
  'grep':
      '--recursive --ignore-case --line-number --invert-match --count --files-with-matches --word-regexp '
      '--extended-regexp --fixed-strings --only-matching --include= --exclude= --exclude-dir= --color=auto '
      '--after-context= --before-context= --context=',
  'htop': '--user --sort-key --tree --delay --filter',
  'ip': 'address link route neigh rule netns addr --brief --color --json',
  'journalctl':
      '--unit --follow --since --until --lines --boot --reverse --priority --no-pager --dmesg --output= --disk-usage '
      '--vacuum-size= --vacuum-time= --user',
  'kill': '-HUP -INT -KILL -TERM -USR1 -STOP -CONT --list',
  'kubectl':
      'get describe logs exec apply delete create edit scale rollout port-forward config top cp explain drain cordon '
      '--namespace --all-namespaces --context --selector --output --filename --watch',
  'kubectl get': 'pods services deployments nodes namespaces ingress configmaps secrets events jobs',
  'kubectl logs': '--follow --tail --since --container --previous --timestamps',
  'kubectl rollout': 'status restart undo history pause resume',
  'less': '--LINE-NUMBERS --chop-long-lines --RAW-CONTROL-CHARS --quit-if-one-screen +F',
  'ln': '--symbolic --force --no-dereference --relative --verbose',
  'ls':
      '-la -lah -lahtr --all --almost-all --human-readable --recursive --reverse --sort= --time= --color=auto --inode',
  'mkdir': '--parents --mode= --verbose',
  'mv': '--interactive --no-clobber --force --verbose --update --backup',
  'npm':
      'install ci run start test build update outdated audit publish init uninstall exec list --global --save-dev '
      '--omit=dev --workspace',
  'openssl': 'x509 req rsa genrsa s_client rand dgst enc pkcs12 verify version',
  'pacman': '-Syu -S -R -Rns -Ss -Qs -Qi -Ql --noconfirm --needed',
  'ping': '-c -i -W -s -4 -6',
  'pip': 'install uninstall list show freeze check download --upgrade --requirement --editable --user',
  'ps': 'aux -ef --forest --sort= --format --user --pid --no-headers',
  'rm': '--recursive --force --interactive --verbose --dir --one-file-system',
  'rsync':
      '-avz --archive --compress --verbose --progress --partial --delete --dry-run --exclude= --include= --rsh= '
      '--human-readable --checksum --update --itemize-changes --stats --bwlimit=',
  'scp': '-r -P -i -C -p -J',
  'sed': '--in-place --quiet --regexp-extended --expression --null-data',
  'sort': '--numeric-sort --reverse --unique --human-numeric-sort --key= --field-separator= --version-sort',
  'ss': '-tulpn --listening --tcp --udp --processes --numeric --all --summary',
  'ssh': '-i -p -L -R -D -N -J -A -v -o -t',
  'systemctl':
      'status start stop restart reload enable disable daemon-reload list-units list-timers list-unit-files is-active '
      'is-enabled show cat edit mask unmask reset-failed reboot poweroff --failed --now --user --no-pager --type=',
  'tail': '--follow --lines= --retry --bytes= -f -F -n',
  'tar':
      '-xzf -czf -tzf -xf -cf --extract --create --list --gzip --xz --zstd --file --directory= --verbose --exclude= '
      '--strip-components=',
  'terraform':
      'init plan apply destroy validate fmt output state import workspace show -auto-approve -var-file= -target=',
  'tmux':
      'attach new-session list-sessions kill-session detach switch-client rename-session new-window split-window '
      'source-file kill-server',
  'ufw': 'status enable disable allow deny reject delete reload limit reset app --dry-run',
  'unzip': '-l -d -o -n -q -t',
  'useradd': '--create-home --shell --groups --system --uid --comment --no-create-home',
  'usermod': '--append --groups --shell --lock --unlock --login --home --move-home',
  'wget':
      '--output-document= --continue --recursive --no-parent --quiet --timestamping --tries= --limit-rate= '
      '--no-check-certificate --background',
  'yum': 'install remove update search info list check-update clean history --assumeyes',
  'zip': '--recurse-paths --encrypt --update --delete --exclude --test',
};
