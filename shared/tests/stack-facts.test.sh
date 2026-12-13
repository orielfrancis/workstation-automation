#!/bin/bash
# Tests for shared/scripts/stack-facts.sh (runs on Linux and on macOS system bash 3.2).
#
# Each test makes a local "GitHub" (a bare repo) with made-up names in a mktemp -d folder and
# points the script at it through its SF_* overrides. Nothing leaves the machine, and notices go
# to a file. Needs git, yq and jq.
#
# Run: bash shared/tests/stack-facts.test.sh
# Prints PASS/FAIL per test; exits non-zero if any test failed.

set -u
export PATH="/opt/homebrew/bin:/home/linuxbrew/.linuxbrew/bin:/usr/local/bin:/usr/bin:/bin"
HERE=$(cd "$(dirname "$0")" && pwd)
SCRIPT="$HERE/../scripts/stack-facts.sh"
FAILED=0
T=""

tgit() { git -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@" >/dev/null 2>&1; }
clone_for() {  # clone_for HOST: a facts clone for that machine
  tgit clone -b facts "$T/hub.git" "$T/$1"
  git -C "$T/$1" config user.name "$1"; git -C "$T/$1" config user.email "$1@example.com"
  git -C "$T/$1" config commit.gpgsign false; git -C "$T/$1" config core.hooksPath /dev/null
}
setup() {
  T=$(mktemp -d)
  tgit init --bare -b main "$T/hub.git"
  tgit clone "$T/hub.git" "$T/work"; tgit -C "$T/work" checkout -b main
  mkdir -p "$T/work/collect" "$T/work/schema"
  cat > "$T/work/schema/facts.yaml" <<'EOF'
version: 1
fields:
  schema: {type: integer, required: true}
  host: {type: string, required: true, pattern: "[A-Za-z0-9-]{1,63}"}
  reported_at: {type: string, required: true, pattern: "[0-9T:+-]{20,30}"}
  os.name: {type: string, required: true, pattern: "[A-Za-z0-9 ._-]{1,40}"}
  os.version: {type: string, required: true, pattern: "[A-Za-z0-9 ._-]{1,40}"}
  apps.<name>.installed: {type: boolean}
  apps.<name>.version: {type: string, pattern: "[A-Za-z0-9][A-Za-z0-9 ._+()@/-]{0,60}"}
  services.<name>.running: {type: boolean}
EOF
  mkdir -p "$T/v"; : > "$T/v/1.2.3"; ln -s "$T/v/1.2.3" "$T/tool"
  cat > "$T/work/collect/host-a.yaml" <<EOF
version: 1
apps:
  tool: {kind: link, name: $T/tool}
  gone: {kind: file, name: $T/not-there}
services:
  closed-port: {kind: port, name: 1}
EOF
  cp "$T/work/collect/host-a.yaml" "$T/work/collect/host-b.yaml"
  tgit -C "$T/work" add -A; tgit -C "$T/work" commit -m main; tgit -C "$T/work" push origin main
  tgit -C "$T/work" checkout --orphan facts; tgit -C "$T/work" rm -rf .
  echo facts > "$T/work/README.md"; tgit -C "$T/work" add README.md; tgit -C "$T/work" commit -m facts
  tgit -C "$T/work" push origin facts; tgit -C "$T/work" checkout main
  clone_for host-a
  printf '#!/bin/bash\nprintf "%%s|%%s\\n" "$1" "$2" >> "%s/notices"\n' "$T" > "$T/notify.sh"; chmod +x "$T/notify.sh"
  export SF_HOST=host-a SF_REPO="$T/host-a" SF_LOG="$T/log" SF_STATE="$T/state" SF_NOTIFY="$T/notify.sh" SF_RETRY_WAIT=0
}
change_main() {  # change_main FILE SED-EXPRESSION
  sed "$2" "$T/work/$1" > "$T/edit"; cp "$T/edit" "$T/work/$1"
  tgit -C "$T/work" commit -am change; tgit -C "$T/work" push origin main
}
run() { /bin/bash "$SCRIPT" "$@" >"$T/out" 2>&1; }
last() { tail -n 1 "$T/log" 2>/dev/null; }
hub() { git -C "$T/hub.git" show "facts:$1" 2>/dev/null; }
tip() { git -C "$T/hub.git" rev-parse facts; }
notices() { if [ -f "$T/notices" ]; then wc -l < "$T/notices" | tr -d ' '; else echo 0; fi; }
check() { local what=$1; shift; if ! "$@"; then echo "    assertion failed: $what | $(last)" >&2; return 1; fi; }
has() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }
hasnt() { ! has "$1" "$2"; }
eq() { [ "$1" = "$2" ]; }
refused() { check "exit 1" eq "$1" 1 && check "FAIL" has "$(last)" " FAIL " && check "nothing pushed" eq "$(tip)" "$2" && check "notice" eq "$(notices)" 1; }

test_normal_run_pushes_own_file() {
  run; rc=$?
  check "exit 0" eq "$rc" 0 && check "OK" has "$(last)" " OK pushed " &&
  check "version from the link" eq "$(hub machines/host-a.yaml | yq '.apps.tool.version')" 1.2.3 &&
  check "installed" eq "$(hub machines/host-a.yaml | yq '.apps.tool.installed')" true &&
  check "missing app is false" eq "$(hub machines/host-a.yaml | yq '.apps.gone.installed')" false &&
  check "closed port is false" eq "$(hub machines/host-a.yaml | yq '.services.closed-port.running')" false &&
  check "host" eq "$(hub machines/host-a.yaml | yq '.host')" host-a &&
  check "README kept" eq "$(hub README.md)" facts && check "no notice" eq "$(notices)" 0
}
test_second_run_pushes_again() {
  run; a=$(tip); sleep 1; run
  check "OK" has "$(last)" " OK pushed " && check "new commit" hasnt "$(tip)" "$a"
}
test_dry_run_writes_nothing() {
  a=$(tip); run --dry-run
  check "prints the file" has "$(cat "$T/out")" "host: host-a" && check "nothing pushed" eq "$(tip)" "$a" &&
  check "no log" eq "$(last)" ""
}
test_field_not_on_allowlist_is_refused() {
  change_main schema/facts.yaml '/running/d'; a=$(tip); run
  refused $? "$a" && check "names the field" has "$(last)" "services.closed-port.running is not on the allowlist"
}
test_missing_required_field_is_refused() {
  echo '  os.build: {type: string, required: true, pattern: "[0-9]+"}' >> "$T/work/schema/facts.yaml"
  change_main schema/facts.yaml 's/zzz//'; a=$(tip); run
  refused $? "$a" && check "names it" has "$(last)" "os.build is missing"
}
version_is() {  # version_is TEXT: a fake Homebrew-style version the script would report
  mkdir -p "$T/bin"; printf '#!/bin/bash\necho "%s"\n' "$1" > "$T/bin/rpm"; chmod +x "$T/bin/rpm"
  sed "s#^export PATH=\"#export PATH=\"$T/bin:#" "$SCRIPT" > "$T/script.sh"; SCRIPT="$T/script.sh"
  change_main collect/host-a.yaml 's#kind: link, name: .*#kind: rpm, name: tool}#'
}
test_secret_is_refused_and_not_logged() {
  s="ghp_$(printf 'a%.0s' 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32)"
  version_is "$s"; a=$(tip); run
  refused $? "$a" && check "says why" has "$(last)" "looks like a secret" && check "value not shown" hasnt "$(cat "$T/log" "$T/notices")" "$s"
}
test_private_address_is_refused() {
  version_is "100.101.102.103"; a=$(tip); run
  refused $? "$a" && check "says why" has "$(last)" "address or a path"
}
test_path_is_refused() {
  version_is "a/b"; a=$(tip); run
  refused $? "$a" && check "says why" has "$(last)" "address or a path"
}
test_four_part_version_is_fine() {
  version_is "160.1.103.31"; run
  check "OK" has "$(last)" " OK pushed "
}
test_text_outside_pattern_is_refused() {
  # shellcheck disable=SC2016  # the text must stay as it is
  version_is 'x;y'; a=$(tip); run
  refused $? "$a" && check "says why" has "$(last)" "does not fit its pattern"
}
test_watch_list_cannot_hold_a_command() {
  # shellcheck disable=SC2016  # the command must stay as text
  change_main collect/host-a.yaml 's#kind: file, name: .*#kind: file, name: "$(touch /tmp/x)"}#'; a=$(tip); run
  refused $? "$a" && check "says why" has "$(last)" "bad id or name at gone"
}
test_unknown_kind_is_left_out_with_a_warning() {
  change_main collect/host-a.yaml 's#kind: file#kind: shell#'; run; rc=$?
  check "exit 0" eq "$rc" 0 && check "WARN" has "$(last)" " WARN pushed " && check "names it" has "$(last)" "not checked: gone" &&
  check "not guessed" eq "$(hub machines/host-a.yaml | yq '.apps.gone')" null && check "one notice" eq "$(notices)" 1 &&
  { run; check "no second notice" eq "$(notices)" 1; }
}
test_no_watch_list_fails() {
  export SF_HOST=host-c; a=$(tip); run
  refused $? "$a" && check "says why" has "$(last)" "no readable watch list collect/host-c.yaml"
}
test_no_network_fails_with_a_notice() {
  a=$(tip); mv "$T/hub.git" "$T/hub.gone"; run; rc=$?; mv "$T/hub.gone" "$T/hub.git"
  refused "$rc" "$a" && check "says why" has "$(last)" "git fetch:" && { run; check "OK again" has "$(last)" " OK pushed "; }
}
test_other_machines_file_is_not_touched() {
  clone_for host-b; SF_HOST=host-b SF_REPO="$T/host-b" run; b=$(hub machines/host-b.yaml)
  run; check "host-b unchanged" eq "$(hub machines/host-b.yaml)" "$b" && check "host-a there" has "$(hub machines/host-a.yaml)" "host: host-a" &&
  { echo "# edit" >> "$T/host-a/machines/host-b.yaml"; a=$(tip); run; refused $? "$a" && check "says why" has "$(last)" "changes outside machines/host-a.yaml"; }
}
test_push_after_the_other_machine_pushed() {
  # host-b pushes between host-a's fetch and host-a's push: a hook in host-a's clone does it.
  clone_for host-b
  printf '#!/bin/bash\n[ -e "%s/done" ] && exit 0\ntouch "%s/done"\nSF_HOST=host-b SF_REPO="%s/host-b" SF_LOG="%s/log-b" /bin/bash "%s" >/dev/null 2>&1\nexit 0\n' \
    "$T" "$T" "$T" "$T" "$SCRIPT" > "$T/pre-push"
  mkdir -p "$T/hooks"; mv "$T/pre-push" "$T/hooks/pre-push"; chmod +x "$T/hooks/pre-push"
  git -C "$T/host-a" config core.hooksPath "$T/hooks"
  run
  check "OK" has "$(last)" " OK pushed " && check "host-b arrived" has "$(hub machines/host-b.yaml)" "host: host-b" &&
  check "host-a arrived" has "$(hub machines/host-a.yaml)" "host: host-a"
}
test_wrong_branch_fails() {
  tgit -C "$T/host-a" checkout main; a=$(tip); run
  refused $? "$a" && check "says why" has "$(last)" "not on the branch facts"
}

TESTS=$(sed -n 's/^\(test_[a-z_]*\)() {$/\1/p' "$0")
for t in $TESTS; do
  setup
  if ( "$t" ); then echo "PASS $t"; else echo "FAIL $t"; FAILED=$((FAILED + 1)); fi
done
# The temp folders are left for the system to clear (no rm, per AGENTS.md).
[ "$FAILED" -eq 0 ] || { echo "$FAILED test(s) failed"; exit 1; }
echo "all tests passed"
