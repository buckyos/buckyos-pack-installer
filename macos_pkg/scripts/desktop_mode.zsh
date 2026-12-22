#!/bin/zsh
# Shared mode selection; sourced by pkg hooks and embedded in macos.sh.
desktop_profile_edition() {
  /usr/bin/perl -MJSON::PP -e '
    local $/; open my $f, "<", $ARGV[0] or die "Cannot read installed product profile\n";
    -s $ARGV[0] <= 1048576 or die "Oversized product profile\n";
    my $p = decode_json(<$f>); my $c = $p->{capabilities};
    die "Invalid product profile\n" unless JSON::PP::encode_json($p->{schema_version}) eq "1" &&
      $p->{edition} =~ /\A(full|lite)\z/ && ref($c) eq "HASH" &&
      JSON::PP::is_bool($c->{container}) && JSON::PP::is_bool($c->{user_service_apps}) && JSON::PP::is_bool($c->{static_web_apps});
    die "Invalid Lite capabilities\n" if $p->{edition} eq "lite" &&
      ($c->{container} || $c->{user_service_apps} || ($c->{max_running_agents} // 0) != 1);
    die "Invalid Full capabilities\n" if $p->{edition} eq "full" &&
      (!$c->{container} || !$c->{user_service_apps} || !$c->{static_web_apps} || defined $c->{max_running_agents});
    print $p->{edition};
  ' "$1"
}

desktop_user() {
  local user
  user="$(/usr/bin/stat -f%Su /dev/console 2>/dev/null || true)"
  case "$user" in ''|root|loginwindow|_mbsetupuser) return 1 ;; esac
  print -r -- "$user"
}

desktop_as_user() {
  local user uid user_home
  user="$(desktop_user)" || return 1
  uid="$(/usr/bin/id -u "$user")" || return 1
  user_home="$(/usr/bin/dscl . -read "/Users/$user" NFSHomeDirectory | /usr/bin/sed 's/^NFSHomeDirectory: //')" || return 1
  /bin/launchctl asuser "$uid" /usr/bin/sudo -H -u "$user" /usr/bin/env \
    PATH="$user_home/.docker/bin:$user_home/.orbstack/bin:/opt/homebrew/bin:/usr/local/bin:/Applications/Docker.app/Contents/Resources/bin:/usr/bin:/bin:/usr/sbin:/sbin" "$@"
}

desktop_docker_ready() {
  local info
  info="$(/usr/bin/perl -e '$t=shift; alarm $t; exec @ARGV' 20 \
    /bin/zsh -c "$(functions desktop_user desktop_as_user); desktop_as_user docker info --format '{{.OSType}}'" 2>/dev/null)" || return 1
  [[ "$info" == linux ]]
}

desktop_select_mode() {
  local root="$1" edition="$2" old=''
  if [[ -e "$root.offline-pending" ]]; then
    old="$(/usr/bin/plutil -extract profile raw -o - "$root.offline-pending")" || return 1
    [[ "$old" == "$edition" ]] || return 1
  elif [[ -L "$root/etc/product.json" ]]; then
    return 1
  elif [[ -f "$root/etc/product.json" ]]; then
    old="$(desktop_profile_edition "$root/etc/product.json")" || return 1
  elif [[ -e "$root/bin/node-daemon" || ( -f "$root/etc/node_identity.json" && ! -f "$root/.online-uninstalled.json" ) || -f "$root/.online-installed-version" ]]; then
    old=full
  fi
  [[ -z "$old" || "$old" == "$edition" ]]
}
