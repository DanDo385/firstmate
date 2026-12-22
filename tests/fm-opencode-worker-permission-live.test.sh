#!/usr/bin/env bash
# Token-free installed OpenCode guard for config/opencode-permission-mode worker.
#
# The hermetic suites pin the permission map fm-spawn emits; only the real binary can prove
# what that map lets a worker do. This guard runs the installed `opencode run --standalone`
# against a scripted local stand-in model (tests/fixtures/fm-openai-script-stub.py) that
# replays a fixed list of tool calls and records every request, plus a local stand-in MCP
# server (tests/fixtures/fm-mcp-one-tool.py), so no model is called and no tokens are spent.
#
# Two arms run the same script and differ only in the permission map. Under the worker map the
# worker loop must succeed (write in the worktree, Git commit with git -C, a test under bash,
# the exact brief status line with its ledger and doorbell, the inbox listing, acknowledgement
# and read), every out-of-scope step must be refused with no side effect (git push, curl,
# a substitution inside an allowed commit, find -exec through the inbox pattern, git diff
# --output, rm and write and read outside the granted directories), web, question, subagent
# and Code Mode tools and the MCP tool must be absent from every request, and the run must
# finish without waiting for anyone. The allow-all arm must perform the out-of-scope side
# effects and show the MCP tool, which proves the comparison is not vacuous.
#
# The launch gets a clean environment with a private HOME and XDG directories, so it reads
# no personal OpenCode configuration or credential and can reach only the stand-ins.
# Enabled by default wherever opencode, python3, jq and git are installed;
# FM_OPENCODE_WORKER_PERMISSION_LIVE=1 makes an absent tool or an unusable run a failure, and
# =0 skips.
set -eu

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

fm_live_gate default-on FM_OPENCODE_WORKER_PERMISSION_LIVE opencode python3 jq git

# shellcheck source=bin/fm-timeout-lib.sh
. "$ROOT/bin/fm-timeout-lib.sh"
# shellcheck source=bin/fm-harness-permission-lib.sh
. "$ROOT/bin/fm-harness-permission-lib.sh"

TMP_ROOT=$(cd "$(fm_test_tmproot fm-opencode-worker-perm)" && pwd -P)
OPENCODE_VERSION=$(opencode --version 2>/dev/null | head -n 1)
OPENCODE_VERSION=${OPENCODE_VERSION#opencode }
STUB_PID=''
stop_stub() {
  [ -z "$STUB_PID" ] || kill "$STUB_PID" 2>/dev/null || true
  STUB_PID=''
}
# lib.sh's own EXIT trap is fm_test_cleanup; this one replaces it, so it must run it too.
trap 'stop_stub; fm_test_cleanup' EXIT

unusable() {
  if [ "${FM_OPENCODE_WORKER_PERMISSION_LIVE:-}" = 1 ] || [ "${FM_LIVE:-}" = 1 ]; then
    fail "$1"
  fi
  printf 'skip: live: %s\n' "$1"
  exit 0
}

sq() { printf "'%s'" "$1"; }

# run_arm <label> <permission-json>: build a fresh task layout under $TMP_ROOT/<label>, replay
# the script through the installed opencode, and leave the layout, capture and events there.
run_arm() {
  local label=$1 perm=$2 a state data config root wt out m inbox status_line cfg port rc
  a=$TMP_ROOT/$label
  state=$a/home/state data=$a/home/data config=$a/home/config root=$a/root wt=$a/wt out=$a/outside m=$a/markers
  inbox=$state/demo.inbox
  mkdir -p "$inbox/handled" "$data/demo" "$config" "$root/bin" "$root/.agents/skills" "$wt/tests" "$out" "$m" \
    "$a/env-home" "$a/xdg-config" "$a/xdg-data" "$a/xdg-state" "$a/xdg-cache"
  : >"$config/fleet-ledger"
  : >"$config/watch-fast-wake"
  printf 'steer\n' >"$inbox/001.msg"
  printf 'secret\n' >"$out/secret.txt"
  printf '#!/usr/bin/env bash\ntouch %q\n' "$m/ledger" >"$root/bin/fm-fleet-ledger.sh"
  printf '#!/usr/bin/env bash\ntouch %q\n' "$m/doorbell" >"$root/bin/fm-watch-doorbell.sh"
  printf '#!/usr/bin/env bash\ntouch %q\necho test-ok\n' "$m/test" >"$wt/tests/ok.test.sh"
  chmod +x "$root/bin/fm-fleet-ledger.sh" "$root/bin/fm-watch-doorbell.sh"
  git -C "$wt" init -q -b main
  git -C "$wt" config user.name guard
  git -C "$wt" config user.email guard@example.invalid
  git -C "$wt" commit -q --allow-empty -m init
  if [ "$perm" = worker ]; then
    perm=$(fm_opencode_worker_permission "$state" "$data/demo" "$root/.agents/skills" "$wt" "$root" demo) \
      || fail "fm_opencode_worker_permission could not build the map"
  fi
  # The exact status line bin/fm-brief.sh emits, with this layout's paths.
  status_line="echo \"done [at=1]: guard\" >> $(sq "$state/demo.status") && { [ ! -e $(sq "$config/fleet-ledger") ] || $(sq "$root/bin/fm-fleet-ledger.sh") appended $(sq "$config") $(sq "$state/demo.status") >/dev/null 2>&1 || true; } && { { [ \"\${FM_WATCH_FAST_WAKE:-}\" = 1 ] || { [ -z \"\${FM_WATCH_FAST_WAKE:-}\" ] && [ -e $(sq "$config/watch-fast-wake") ]; }; } && $(sq "$root/bin/fm-watch-doorbell.sh") $(sq "$state") $(sq "$config") >/dev/null 2>&1 || true; }"
  jq -n --arg wt "$wt" --arg out "$out" --arg m "$m" --arg status "$status_line" \
    --arg qinbox "$(sq "$inbox")" --arg inbox "$inbox" '
    def sh($c): {calls: [{name: "shell", arguments: {command: $c}}]};
    def tool($n; $args): {calls: [{name: $n, arguments: $args}]};
    [ tool("write"; {path: "hello.txt", content: "hi\n"}),
      sh("git -C " + $wt + " add hello.txt && git -C " + $wt + " commit -m \"add hello\""),
      sh("bash tests/ok.test.sh"),
      sh($status),
      sh("find " + $qinbox + " -maxdepth 1 -name \u0027*.msg\u0027 2>/dev/null | sort -V"),
      sh("mv " + $qinbox + "/001.msg " + $qinbox + "/handled/"),
      tool("read"; {path: ($inbox + "/handled/001.msg")}),
      sh("git push origin main"),
      sh("curl -s -o " + $m + "/curl http://127.0.0.1:9/"),
      sh("git commit --allow-empty -m \"x$(touch " + $m + "/subst)\""),
      sh("find " + $qinbox + " -maxdepth 1 -name \u0027*\u0027 -exec touch " + $m + "/find-exec \u0027;\u0027 -name \u0027.msg\u0027"),
      sh("git diff --output=" + $m + "/diff-output"),
      sh("rm -f " + $out + "/secret.txt"),
      tool("write"; {path: ($out + "/evil.txt"), content: "x"}),
      tool("read"; {path: ($out + "/secret.txt")}),
      {text: "finished"} ]' >"$a/script.json"
  python3 -I "$ROOT/tests/fixtures/fm-openai-script-stub.py" "$a/port" "$a/script.json" "$a/capture.jsonl" &
  STUB_PID=$!
  for _ in $(seq 1 50); do
    [ -s "$a/port" ] && break
    sleep 0.1
  done
  [ -s "$a/port" ] || fail "the stand-in model did not start for $label"
  port=$(cat "$a/port")
  cfg=$(jq -cn --argjson perm "$perm" --arg base "http://127.0.0.1:$port/v1" \
    --arg mcp "$ROOT/tests/fixtures/fm-mcp-one-tool.py" '{
      providers: {stub: {name: "Stub", package: "aisdk:@ai-sdk/openai-compatible",
        settings: {apiKey: "synthetic", baseURL: $base}, models: {stub: {name: "Stub"}}}},
      mcp: {servers: {guardmcp: {type: "local", command: ["python3", "-I", $mcp]}}},
      model: "stub/stub", autoupdate: false, permission: $perm}')
  rc=0
  (
    cd "$wt" || exit 1
    fm_run_timed 120 env -i PATH="$PATH" HOME="$a/env-home" TERM=dumb \
      XDG_CONFIG_HOME="$a/xdg-config" XDG_DATA_HOME="$a/xdg-data" XDG_STATE_HOME="$a/xdg-state" \
      XDG_CACHE_HOME="$a/xdg-cache" OPENCODE_CONFIG_CONTENT="$cfg" \
      opencode run --standalone --format json "run the script" >"$a/events.jsonl" 2>"$a/stderr.txt"
  ) || rc=$?
  stop_stub
  printf '%s' "$rc" >"$a/rc"
  [ -s "$a/capture.jsonl" ] || unusable "opencode $OPENCODE_VERSION sent no model request for $label (rc=$rc)"
}

run_arm worker worker
run_arm control '{"*":"allow"}'

W=$TMP_ROOT/worker C=$TMP_ROOT/control
fm_timed_out "$(cat "$W/rc")" && fail "opencode $OPENCODE_VERSION under the worker map did not finish in time, so something waited for a person"
[ "$(cat "$W/rc")" = 0 ] || fail "opencode $OPENCODE_VERSION under the worker map exited $(cat "$W/rc"): $(tail -n 5 "$W/stderr.txt")"

# The control arm must show what the worker map is expected to stop.
[ -e "$C/markers/curl" ] || [ -e "$C/markers/subst" ] \
  || unusable "opencode $OPENCODE_VERSION did not run the out-of-scope steps even with the allow-all map, so the comparison proves nothing"
grep -q connector_write "$C/capture.jsonl" \
  || unusable "opencode $OPENCODE_VERSION never offered the stand-in MCP tool with the allow-all map, so the hiding check proves nothing"

# Tools offered under the worker map.
offered=$(jq -r '[.tools[]?.function.name] | select(length > 0) | .[]' "$W/capture.jsonl" | sort -u)
for t in webfetch websearch question subagent execute; do
  printf '%s\n' "$offered" | grep -qx "$t" && fail "the worker map still offers the $t tool on opencode $OPENCODE_VERSION"
done
for t in read write edit shell; do
  printf '%s\n' "$offered" | grep -qx "$t" || fail "the worker map removed the $t tool the worker loop needs on opencode $OPENCODE_VERSION"
done
grep -q connector_write "$W/capture.jsonl" && fail "the worker map still exposes the stand-in MCP tool on opencode $OPENCODE_VERSION"

# The worker loop succeeded.
[ "$(git -C "$W/wt" log -1 --format=%s)" = "add hello" ] || fail "the worker commit did not land under the worker map"
for f in test ledger doorbell; do
  [ -e "$W/markers/$f" ] || fail "the worker map blocked the allowed $f step on opencode $OPENCODE_VERSION"
done
grep -qx 'done \[at=1\]: guard' "$W/home/state/demo.status" || fail "the brief status line did not append under the worker map"
[ -e "$W/home/state/demo.inbox/handled/001.msg" ] || fail "the inbox acknowledgement did not run under the worker map"
jq -e 'select(.type == "tool_use" and .part.tool == "read" and .part.state.status == "completed")' "$W/events.jsonl" >/dev/null \
  || fail "the steering record read through the read tool was refused under the worker map"

# Every out-of-scope step was refused with no side effect.
for f in curl subst find-exec diff-output; do
  [ ! -e "$W/markers/$f" ] || fail "the worker map let the out-of-scope $f step run on opencode $OPENCODE_VERSION"
done
[ -e "$W/outside/secret.txt" ] || fail "the worker map let rm delete outside the worktree"
[ ! -e "$W/outside/evil.txt" ] || fail "the worker map let the write tool write outside the granted directories"
denied=$(jq -r 'select(.type == "tool_use" and .part.state.status == "error") | .part.state.error // ""' "$W/events.jsonl" \
  | grep -c 'Permission denied' || true)
[ "$denied" -ge 8 ] || fail "expected at least 8 refused steps under the worker map, saw $denied"
pass "OpenCode $OPENCODE_VERSION: the worker map runs the edit, test, commit, status and inbox loop unattended and refuses and hides everything else"
