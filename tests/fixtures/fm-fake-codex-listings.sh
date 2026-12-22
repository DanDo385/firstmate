#!/usr/bin/env bash
# Fake `codex` for config/crew-exclude-tools tests (bin/fm-exclude-tools-lib.sh).
#
# It answers only the listing commands the exclusion proof runs, shaped like
# codex-cli 0.179.0, and honors --disable <feature> and
# -c mcp_servers.<name>.enabled=false the way that release does. Anything
# else (a session, exec, a login, a model request) is recorded as FORBIDDEN and
# fails, so a test can prove the proof never starts Codex. The one exception is
# `login status`, the worker account check (bin/fm-worker-account-lib.sh),
# which succeeds when $CODEX_HOME/auth.json exists and never signs in.
#
#   FM_FAKE_CODEX_LOG      file that receives one line per invocation
#   FM_FAKE_CODEX_VERSION  printed by --version (default codex-cli 0.179.0)
#   FM_FAKE_CODEX_SERVERS  space-separated configured server names
#                          (default "node_repl play-wright")
#   FM_FAKE_CODEX_CASE     ok (default), server-stays, plugin, garbage,
#                          mcp-fails, plugin-fails, feature-on, extra-server
set -u
log=${FM_FAKE_CODEX_LOG:-/dev/null}
printf '%s\n' "CODEX_HOME=${CODEX_HOME:-} PWD=$PWD ARGS=$*" >>"$log"
case_name=${FM_FAKE_CODEX_CASE:-ok}
servers=${FM_FAKE_CODEX_SERVERS-node_repl play-wright}
args=" $* "

disabled() { case "$args" in *" --disable $1 "*) return 0 ;; esac; return 1; }
server_off() { case "$args" in *" -c mcp_servers.$1.enabled=false "*) return 0 ;; esac; return 1; }

case "${1-}" in
login)
  [ "${2-}" = status ] || { echo FORBIDDEN >>"$log"; exit 99; }
  [ -f "${CODEX_HOME:-$HOME/.codex}/auth.json" ]
  exit
  ;;
--version)
  printf '%s\n' "${FM_FAKE_CODEX_VERSION:-codex-cli 0.179.0}"
  exit 0
  ;;
mcp)
  [ "${2-}" = list ] || { echo FORBIDDEN >>"$log"; exit 99; }
  [ "$case_name" != mcp-fails ] || { printf '[]\n'; exit 1; }
  [ "$case_name" != garbage ] || { printf 'Name  Command  Status\n'; exit 0; }
  list=$servers
  [ "$case_name" != extra-server ] || ! server_off node_repl || list="$list late_arrival"
  sep=''
  printf '['
  for name in $list; do
    enabled=true
    server_off "$name" && enabled=false
    [ "$case_name" != server-stays ] || [ "$name" != node_repl ] || enabled=true
    printf '%s{"name":"%s","enabled":%s,"disabled_reason":null,"transport":{"type":"stdio","command":"secret-cmd"}}' "$sep" "$name" "$enabled"
    sep=,
  done
  printf ']\n'
  exit 0
  ;;
plugin)
  [ "${2-}" = list ] || { echo FORBIDDEN >>"$log"; exit 99; }
  [ "$case_name" != plugin-fails ] || { printf '{"installed":[],"available":[]}\n'; exit 1; }
  if disabled plugins && [ "$case_name" != plugin ]; then
    printf '{"installed":[],"available":[]}\n'
  else
    printf '{"installed":[{"name":"github","enabled":true}],"available":[]}\n'
  fi
  exit 0
  ;;
features)
  [ "${2-}" = list ] || { echo FORBIDDEN >>"$log"; exit 99; }
  for feature in apps hooks plugins skill_mcp_dependency_install; do
    state=true
    [ "$feature" = apps ] && state=false
    disabled "$feature" && state=false
    [ "$case_name" != feature-on ] || [ "$feature" != apps ] || state=true
    printf '%-40s %-18s %s\n' "$feature" stable "$state"
  done
  exit 0
  ;;
esac
echo FORBIDDEN >>"$log"
exit 99
