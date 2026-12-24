import '../ssh/host_os.dart';

typedef ImageGuess = ({String username, HostOs? os});

final _ec2Images = <(RegExp, String, HostOs?)>[
  (RegExp('windows'), 'Administrator', HostOs.windows),
  (RegExp('bitnami'), 'bitnami', null),
  (RegExp('ubuntu'), 'ubuntu', HostOs.ubuntu),
  (RegExp('debian'), 'admin', HostOs.debian),
  (RegExp('kali'), 'kali', HostOs.kali),
  (RegExp('rocky'), 'rocky', HostOs.rocky),
  (RegExp('alma'), 'ec2-user', HostOs.alma),
  (RegExp('centos.?stream'), 'ec2-user', HostOs.centos),
  (RegExp('centos'), 'centos', HostOs.centos),
  (RegExp('fedora'), 'fedora', HostOs.fedora),
  (RegExp('suse|sles'), 'ec2-user', HostOs.opensuse),
  (RegExp(r'freebsd'), 'ec2-user', HostOs.freebsd),
  (RegExp(r'rhel|red ?hat'), 'ec2-user', HostOs.redhat),
  (RegExp(r'^amzn|^al20\d\d|amazon.?linux|oracle|^ol\d'), 'ec2-user', HostOs.linux),
];

ImageGuess guessEc2Image(String image) {
  final text = image.toLowerCase();
  for (final (pattern, username, os) in _ec2Images) {
    if (pattern.hasMatch(text)) return (username: username, os: os);
  }
  return (username: '', os: null);
}

HostOs? guessOs(String text) => guessEc2Image(text).os;
