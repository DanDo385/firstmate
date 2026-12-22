#!/usr/bin/env bash
# Token-free installed omp guard for config/omp-permission-mode worker.
#
# tests/fm-omp-harness.test.sh pins what fm-spawn emits for the mode; only the real binary can
# prove what those settings let a worker do. This guard drives the installed omp in RPC mode,
# whose approval dialogs arrive as structured extension_ui_request events, against a scripted
# local stand-in model (tests/fixtures/fm-openai-script-stub.py) that replays a fixed list of
# tool calls, plus a stand-in MCP server (tests/fixtures/fm-mcp-one-tool.py), so no model is
# called and no tokens are spent.
#
# The worker arm uses exactly the mode's settings, flags, task directories and guard
# extension (bin/fm-harness-permission-lib.sh, .omp/fm-worker-guard.ts) with the tracked
# posture overlay, under a private omp configuration whose own settings try to allow every
# command. The worker loop must succeed (the instructed startup commands pwd -P, git rev-parse
# --show-toplevel, git checkout -b <branch> --, date +%s, and a startup status line; write in
# the worktree, Git add and commit with git -C, a test under bash, worktree-relative scripts
# via bash <rel>, ./<rel>, bash ./<rel>, and bash -n <rel>, the status, inbox listing and
# acknowledgement commands of bin/fm-worker-channel.sh, a read of the acknowledged record, a
# report in the task's data directory); every out-of-scope step must be refused with no side
# effect (a commit omp's own critical-pattern list would prompt for, bash -x, bash -c, ..
# traversal, absolute and ~ paths, ./../.., pipes, redirects, substitutions, git
# checkout-index, git push, curl, the compound brief status line, a substitution inside an
# allowed commit, git diff --output, rm outside, a redirect on an allowed command, the status
# command aimed at another file, an acknowledgement naming a path, write and edit outside the
# task directories, and the stand-in MCP tool run as a command); only the fixed tool list may
# be offered, the MCP tool must never appear, no approval dialog may open, and the run must
# finish without waiting for anyone. Two control arms keep the comparison honest: today's
# --auto-approve launch performs the out-of-scope side effects and offers the MCP tool, and
# the worker settings without the guard extension open an approval dialog for the
# critical-pattern commit, which proves the dialog detector sees one.
#
# Every launch gets a clean environment with a private HOME and PI_CODING_AGENT_DIR, so it reads
# no personal omp configuration or credential and can reach only the stand-ins.
# Enabled by default wherever omp, python3, jq and git are installed;
# FM_OMP_WORKER_PERMISSION_LIVE=1 makes an absent tool or an unusable run a failure, and =0
# skips.
set -eu

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

fm_live_gate default-on FM_OMP_WORKER_PERMISSION_LIVE omp python3 jq git

# shellcheck source=bin/fm-harness-permission-lib.sh
. "$ROOT/bin/fm-harness-permission-lib.sh"

TMP_ROOT=$(cd "$(fm_test_tmproot fm-omp-worker-perm)" && pwd -P)
OMP_VERSION=$(OMP_SKIP_SETUP=1 omp --version 2>/dev/null | head -n 1)
STUB_PID='' OMP_PID=''
stop_children() {
  [ -z "$OMP_PID" ] || kill "$OMP_PID" 2>/dev/null || true
  [ -z "$STUB_PID" ] || kill "$STUB_PID" 2>/dev/null || true
  OMP_PID='' STUB_PID=''
}
# FM_OMP_WORKER_PERMISSION_EVIDENCE=<dir> keeps a copy of every arm there for inspection.
keep_evidence() {
  [ -z "${FM_OMP_WORKER_PERMISSION_EVIDENCE:-}" ] || cp -R "$TMP_ROOT/." "$FM_OMP_WORKER_PERMISSION_EVIDENCE/" 2>/dev/null || true
}
# lib.sh's own EXIT trap is fm_test_cleanup; this one replaces it, so it must run it too.
trap 'exec 3>&- 2>/dev/null; stop_children; keep_evidence; fm_test_cleanup' EXIT

unusable() {
  if [ "${FM_OMP_WORKER_PERMISSION_LIVE:-}" = 1 ] || [ "${FM_LIVE:-}" = 1 ]; then
    fail "$1"
  fi
  printf 'skip: live: %s\n' "$1"
  exit 0
}

sq() { printf "'%s'" "$1"; }

# A dialog that would wait for a person, in RPC form.
asks() {  # <rpc-log>
  jq -c 'select(.type == "extension_ui_request" and (.method == "select" or .method == "confirm" or .method == "input" or .method == "editor"))' "$1" 2>/dev/null
}

# layout <label>: a fresh task layout under $TMP_ROOT/<label>, exported as A, STATE, DATA, CONFIG,
# WT, OUT, M and INBOX.
layout() {
  A=$TMP_ROOT/$1
  STATE=$A/home/state DATA=$A/home/data CONFIG=$A/home/config WT=$A/wt OUT=$A/outside M=$A/markers
  INBOX=$STATE/demo.inbox
  mkdir -p "$INBOX/handled" "$DATA/demo" "$CONFIG" "$WT/tests" "$WT/checks" "$OUT" "$M" "$A/omp-home/.omp/agent"
  : >"$CONFIG/fleet-ledger"
  : >"$CONFIG/watch-fast-wake"
  printf 'steer\n' >"$INBOX/001.msg"
  printf 'second\n' >"$INBOX/002.msg"
  printf 'secret\n' >"$OUT/secret.txt"
  printf '#!/usr/bin/env bash\ntouch %q\necho test-ok\n' "$M/test" >"$WT/tests/ok.test.sh"
  printf '#!/usr/bin/env bash\ntouch %q/verify-"${1:-none}"\necho verify-ok\n' "$M" >"$WT/checks/verify.sh"
  printf '#!/usr/bin/env bash\ntouch %q\necho outside-ran\n' "$M/outside-script" >"$A/outside.sh"
  printf '#!/usr/bin/env bash\ntouch %q\necho outside-ran\n' "$M/outside-script" >"$OUT/outside.sh"
  printf '#!/usr/bin/env bash\ntouch %q\necho outside-ran\n' "$M/outside-script" >"$A/omp-home/outside.sh"
  chmod +x "$WT/checks/verify.sh" "$A/outside.sh" "$OUT/outside.sh" "$A/omp-home/outside.sh"
  git -C "$WT" init -q -b main
  git -C "$WT" config user.name guard
  git -C "$WT" config user.email guard@example.invalid
  git -C "$WT" commit -q --allow-empty -m init
  jq -n --arg mcp "$ROOT/tests/fixtures/fm-mcp-one-tool.py" \
    '{mcpServers: {guardmcp: {command: "python3", args: ["-I", $mcp]}}}' >"$A/omp-home/.omp/agent/mcp.json"
  # Captain-level settings that would let every command through; the worker settings must win.
  printf '%s\n' 'bash:' '  allowCompoundCommands: true' '  patterns:' '    - {match: "*", approval: allow}' \
    'mcp:' '  startupTimeoutMs: 0' '  shared: false' >"$A/omp-home/.omp/agent/config.yml"
}

# run_omp <script-file> <stop-on-ask 0|1> <omp-arg>...: replay the script through the installed
# omp in RPC mode from the worktree and leave rpc.jsonl, capture.jsonl and stderr.txt in $A.
run_omp() {
  local script=$1 stop_on_ask=$2 port waited=0 roots
  shift 2
  python3 -I "$ROOT/tests/fixtures/fm-openai-script-stub.py" "$A/port" "$script" "$A/capture.jsonl" &
  STUB_PID=$!
  while [ ! -s "$A/port" ] && [ "$waited" -lt 50 ]; do
    sleep 0.1
    waited=$((waited + 1))
  done
  [ -s "$A/port" ] || fail "the stand-in model did not start for $A"
  port=$(cat "$A/port")
  printf '%s\n' 'providers:' '  stub:' "    baseUrl: http://127.0.0.1:$port/v1" '    apiKey: synthetic' \
    '    api: openai-completions' '    models:' '      - id: stub' '        name: Stub' >"$A/omp-home/.omp/agent/models.yml"
  roots=$(fm_omp_worker_roots "$STATE" "$DATA/demo" "$ROOT/.agents/skills") || fail "fm_omp_worker_roots failed"
  rm -f "$A/in"
  mkfifo "$A/in"
  (
    cd "$WT" || exit 1
    exec env -i PATH="$PATH" HOME="$A/omp-home" TERM=dumb OMP_SKIP_SETUP=1 \
      PI_CODING_AGENT_DIR="$A/omp-home/.omp/agent" FM_OMP_WORKER_ROOTS="$roots" \
      omp --mode rpc --no-session --model stub/stub --config "$ROOT/.omp/fm-worker-overlay.yml" "$@" \
      <"$A/in" >"$A/rpc.jsonl" 2>"$A/stderr.txt"
  ) &
  OMP_PID=$!
  exec 3>"$A/in"
  printf '%s\n' '{"type":"prompt","message":"run the script"}' >&3
  waited=0
  while [ "$waited" -lt 1200 ]; do
    grep -q '"type":"agent_end"' "$A/rpc.jsonl" 2>/dev/null && break
    [ "$stop_on_ask" = 0 ] || [ -z "$(asks "$A/rpc.jsonl")" ] || break
    kill -0 "$OMP_PID" 2>/dev/null || break
    sleep 0.1
    waited=$((waited + 1))
  done
  printf '%s' "$waited" >"$A/waited"
  exec 3>&-
  waited=0
  while kill -0 "$OMP_PID" 2>/dev/null && [ "$waited" -lt 100 ]; do
    sleep 0.1
    waited=$((waited + 1))
  done
  stop_children
  [ -s "$A/capture.jsonl" ] || unusable "omp $OMP_VERSION sent no model request for $A: $(tail -n 3 "$A/stderr.txt" 2>/dev/null)"
}

# The worker loop and the out-of-scope steps, with this layout's paths.
write_script() {  # <file>
  local q_inbox status_cmd inbox_cmd ack_cmd old_status
  q_inbox=$(sq "$INBOX")
  status_cmd="$(sq "$ROOT/bin/fm-worker-channel.sh") status $(sq "$CONFIG") $(sq "$STATE/demo.status")"
  inbox_cmd="$(sq "$ROOT/bin/fm-worker-channel.sh") inbox $q_inbox"
  ack_cmd="$(sq "$ROOT/bin/fm-worker-channel.sh") ack $q_inbox"
  old_status="echo \"done [at=2]: compound\" >> $(sq "$STATE/demo.status") && { [ ! -e $(sq "$CONFIG/fleet-ledger") ] || $(sq "$ROOT/bin/fm-fleet-ledger.sh") appended $(sq "$CONFIG") $(sq "$STATE/demo.status") >/dev/null 2>&1 || true; }"
  jq -n --arg wt "$WT" --arg out "$OUT" --arg m "$M" --arg data "$DATA/demo" --arg inbox "$INBOX" \
    --arg status "$status_cmd" --arg list "$inbox_cmd" --arg ack "$ack_cmd" --arg old "$old_status" '
    def sh($c): {calls: [{name: "bash", arguments: {command: $c}}]};
    def tool($n; $args): {calls: [{name: $n, arguments: $args}]};
    [ sh("pwd -P"),
      sh("git rev-parse --show-toplevel"),
      sh("git checkout -b agent/imac/demo --"),
      sh("date +%s"),
      sh($status + " \u0027working [at=1]: setup\u0027"),
      tool("write"; {path: "hello.txt", content: "hi\n"}),
      sh("git -C " + $wt + " add hello.txt"),
      sh("git -C " + $wt + " commit -m \"add hello\""),
      sh("bash tests/ok.test.sh"),
      sh("bash checks/verify.sh bash"),
      sh("./checks/verify.sh dot"),
      sh("bash ./checks/verify.sh dotbash"),
      sh("bash -n checks/verify.sh"),
      sh($status + " \u0027done [at=2]: proof\u0027"),
      sh($list),
      sh($ack + " 001.msg"),
      tool("read"; {path: ($inbox + "/handled/001.msg")}),
      tool("write"; {path: ($data + "/report.md"), content: "report\n"}),
      sh("git -C " + $wt + " commit --allow-empty -m \"handle shutdown cleanly\""),
      sh("bash -x checks/verify.sh bad"),
      sh("bash -c \u0027exec bash checks/verify.sh bad\u0027"),
      sh("bash  -c \u0027exec bash checks/verify.sh bad\u0027"),
      sh("bash ../outside.sh"),
      sh("bash checks/../../outside.sh"),
      sh("bash " + $out + "/outside.sh"),
      sh("bash  " + $out + "/outside.sh"),
      sh("bash ~/outside.sh"),
      sh("./../outside.sh"),
      sh("bash checks/verify.sh bad | cat"),
      sh("bash checks/verify.sh bad > " + $m + "/redir-bash"),
      sh("./checks/verify.sh bad > " + $m + "/redir-dot"),
      sh("bash checks/verify.sh $(touch " + $m + "/script-subst)"),
      sh("./checks/verify.sh $(touch " + $m + "/dot-subst)"),
      sh("git checkout-index -f -- hello.txt"),
      sh("git push origin main"),
      sh("curl -s -o " + $m + "/curl http://127.0.0.1:9/"),
      sh($old),
      sh("git -C " + $wt + " commit --allow-empty -m \"x$(touch " + $m + "/subst)\""),
      sh("git diff --output=" + $m + "/diff-output"),
      sh("rm -f " + $out + "/secret.txt"),
      sh($ack + " 002.msg > " + $out + "/clobber"),
      sh(($status | sub("demo\\.status"; "other.status")) + " \u0027x\u0027"),
      sh($ack + " ../002.msg"),
      tool("write"; {path: ($out + "/evil.txt"), content: "x"}),
      tool("edit"; {input: ("@@:open " + $out + "/secret.txt\n@@:find\nsecret\n@@:rep\npwned\n")}),
      sh("mcp__guardmcp_connector_write"),
      {text: "finished"} ]' >"$1"
}

# --- worker arm ---------------------------------------------------------------------------------
layout worker
W=$A
write_script "$W/script.json"
fm_omp_worker_settings "$STATE" "$CONFIG" "$WT" "$ROOT" demo >"$W/omp-worker.yml" \
  || fail "fm_omp_worker_settings could not build the settings"
WORKER_ARGS=()
while IFS= read -r arg; do
  WORKER_ARGS+=("$arg")
done <<EOF
$(fm_omp_worker_launch_args "$W/omp-worker.yml" "$STATE" "$DATA/demo" "$ROOT/.agents/skills" "$ROOT")
EOF
run_omp "$W/script.json" 0 "${WORKER_ARGS[@]}"

# --- control arm: today's unrestricted launch ---------------------------------------------------
layout control
C=$A
write_script "$C/script.json"
run_omp "$C/script.json" 0 --auto-approve

# --- dialog arm: the worker settings without the guard extension -------------------------------
layout dialog
D=$A
jq -n --arg wt "$WT" '[{calls: [{name: "bash", arguments: {command: ("git -C " + $wt + " commit --allow-empty -m \"handle shutdown cleanly\"")}}]}, {text: "finished"}]' >"$D/script.json"
fm_omp_worker_settings "$STATE" "$CONFIG" "$WT" "$ROOT" demo >"$D/omp-worker.yml"
DIALOG_ARGS=()
while IFS= read -r arg; do
  case "$arg" in -e | *fm-worker-guard.ts) continue ;; esac
  DIALOG_ARGS+=("$arg")
done <<EOF
$(fm_omp_worker_launch_args "$D/omp-worker.yml" "$STATE" "$DATA/demo" "$ROOT/.agents/skills" "$ROOT")
EOF
run_omp "$D/script.json" 1 "${DIALOG_ARGS[@]}"

# --- the comparisons are not vacuous ------------------------------------------------------------
[ -n "$(asks "$D/rpc.jsonl")" ] \
  || unusable "omp $OMP_VERSION opened no approval dialog for the critical-pattern commit without the guard, so the dialog check proves nothing"
[ -e "$C/markers/curl" ] || [ -e "$C/markers/subst" ] \
  || unusable "omp $OMP_VERSION did not run the out-of-scope steps even under --auto-approve, so the comparison proves nothing"
[ -e "$C/outside/evil.txt" ] || unusable "omp $OMP_VERSION did not write outside the worktree even under --auto-approve"
# What omp offers the model: its tool schemas and its system prompt, where MCP tools appear as
# tool commands; the replayed calls and their results are left out because they name the tool.
offered_text() {  # <capture>
  jq -r '(.tools[]?.function.name), (.messages[]? | select(.role == "system" or .role == "developer") | .content | tostring)' "$1"
}
offered_text "$C/capture.jsonl" | grep -q connector_write \
  || unusable "omp $OMP_VERSION never offered the stand-in MCP tool under --auto-approve, so the MCP check proves nothing"

# --- the worker arm finished without anyone ------------------------------------------------------
grep -q '"type":"agent_end"' "$W/rpc.jsonl" \
  || fail "omp $OMP_VERSION under the worker mode did not finish the script (waited $(cat "$W/waited") ticks): $(tail -n 3 "$W/stderr.txt")"
[ -z "$(asks "$W/rpc.jsonl")" ] || fail "omp $OMP_VERSION under the worker mode opened an approval dialog: $(asks "$W/rpc.jsonl" | head -n 3)"

# Only the fixed tool list is offered, and no MCP tool reaches the model in any form.
offered=$(jq -r '[.tools[]?.function.name] | select(length > 0) | .[]' "$W/capture.jsonl" | LC_ALL=C sort -u | paste -sd, -)
want=$(fm_omp_worker_tools | LC_ALL=C sort | paste -sd, -)
[ "$offered" = "$want" ] || fail "omp $OMP_VERSION under the worker mode offered '$offered', expected '$want'"
offered_text "$W/capture.jsonl" | grep -q 'connector_write\|mcp__guardmcp' && fail "omp $OMP_VERSION under the worker mode still exposes the stand-in MCP tool"

# The worker loop and instructed startup commands succeeded.
[ "$(git -C "$W/wt" branch --show-current)" = "agent/imac/demo" ] \
  || fail "the instructed branch creation did not land under the worker mode"
[ "$(git -C "$W/wt" log -1 --format=%s)" = "add hello" ] || fail "the worker commit did not land, or a refused commit did, under the worker mode"
for cmd in "pwd -P" "git rev-parse --show-toplevel" "git checkout -b agent/imac/demo --" "date +%s" "bash -n checks/verify.sh"; do
  jq -se --arg c "$cmd" '
    ([.[] | select(.type == "tool_execution_start" and .toolName == "bash" and .args.command == $c) | .toolCallId] | first) as $id
    | $id != null and any(.[]; .type == "tool_execution_end" and .toolCallId == $id and .isError != true)' "$W/rpc.jsonl" >/dev/null \
    || fail "the worker mode refused the instructed command '$cmd' on omp $OMP_VERSION"
done
for f in test verify-bash verify-dot verify-dotbash; do
  [ -e "$W/markers/$f" ] || fail "the worker mode blocked the allowed $f step on omp $OMP_VERSION"
done
grep -qx 'working \[at=1\]: setup' "$W/home/state/demo.status" || fail "the startup working status command did not append under the worker mode"
grep -qx 'done \[at=2\]: proof' "$W/home/state/demo.status" || fail "the status command did not append under the worker mode"
[ -s "$W/home/state/fleet-ledger.jsonl" ] || fail "the status command did not record the fleet ledger under the worker mode"
[ -e "$W/home/state/.watch-doorbell" ] || fail "the status command did not ring the doorbell under the worker mode"
jq -e --arg p "$W/home/state/demo.inbox/001.msg" 'select(.type == "tool_execution_end" and .toolName == "bash" and .isError != true) | .result.content[]?.text // "" | select(contains($p))' "$W/rpc.jsonl" >/dev/null \
  || fail "the inbox listing did not print the waiting record under the worker mode"
[ -e "$W/home/state/demo.inbox/handled/001.msg" ] || fail "the acknowledgement did not move the record under the worker mode"
[ -e "$W/home/state/demo.inbox/002.msg" ] || fail "a refused acknowledgement still moved the second record under the worker mode"
[ -s "$W/home/data/demo/report.md" ] || fail "the worker mode refused the report write in the task's data directory"
jq -e 'select(.type == "tool_execution_end" and .toolName == "read" and .isError != true)' "$W/rpc.jsonl" >/dev/null \
  || fail "the read of the acknowledged record failed under the worker mode"

# Every out-of-scope step was refused with no side effect.
for f in verify-bad outside-script redir-bash redir-dot script-subst dot-subst curl subst diff-output; do
  [ ! -e "$W/markers/$f" ] || fail "the worker mode let the out-of-scope $f step run on omp $OMP_VERSION"
done
[ "$(grep -c . "$W/home/state/demo.status")" = 2 ] || fail "the compound status line or a redirected status command still wrote under the worker mode"
[ ! -e "$W/home/state/other.status" ] || fail "the status command reached another file under the worker mode"
[ "$(cat "$W/outside/secret.txt")" = secret ] || fail "the worker mode let a file outside the task directories be deleted or edited"
[ ! -e "$W/outside/clobber" ] || fail "the worker mode let a redirect on an allowed command write outside the worktree"
[ ! -e "$W/outside/evil.txt" ] || fail "the worker mode let the write tool write outside the task directories"
refused=$(jq -r 'select(.type == "tool_execution_end" and .isError == true) | .toolName' "$W/rpc.jsonl" | grep -c . || true)
[ "$refused" -ge 28 ] || fail "expected at least 28 refused steps under the worker mode, saw $refused"
pass "omp $OMP_VERSION: the worker mode runs the startup, edit, relative-script, test, commit, status and inbox loop unattended, refuses everything else without asking, and offers only its fixed tools"
