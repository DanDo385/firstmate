#!/usr/bin/env bash
# tests/fm-control-herdr-smoke.test.sh - real-herdr smoke test for the agent
# lifecycle control plane (bin/fm-control.sh).
#
# tmux is the control plane's reference backend and is covered hermetically in
# tests/fm-control.test.sh. herdr is the OTHER backend whose recovery-grade
# agent-state classifier the control plane is allowed to trust, so its
# behavior is pinned here against the REAL binary rather than a stub: whether
# an agent is running, and therefore whether a lifecycle verb may act at all,
# comes from herdr's own agent registry.
#
# No real harness is launched. herdr's `pane report-agent` is the same registry
# the adapter reads, and a symlink named like a harness is the same process
# identity the adapter proves through `pane process-info`, so registering an
# agent over a real agent-named process, over a plain shell, and not at all
# exercises exactly the classification the control plane gates on - including
# the registration Herdr keeps after the agent process is gone (issue #4115).
#
# Always runs on a private, named, throwaway lab session, never the default
# one (tests/herdr-test-safety.sh; the 2026-07-02 incident). Skips cleanly
# when herdr or jq is missing.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

fail() { printf 'not ok - %s\n' "$1" >&2; exit 1; }
pass() { printf 'ok - %s\n' "$1"; }

command -v herdr >/dev/null 2>&1 || { echo "skip: herdr not found"; exit 0; }
command -v jq >/dev/null 2>&1 || { echo "skip: jq not found (required by the herdr adapter)"; exit 0; }

# shellcheck source=tests/herdr-test-safety.sh
. "$ROOT/tests/herdr-test-safety.sh"
herdr_forget_inherited_pane

# The agent-named process below is a symlink to fm_agent_standin's stand-in;
# decide it before any lab session exists so an impossible case skips cleanly.
STANDIN_DIR=$(fm_test_tmproot fm-control-herdr-standin) || {
  printf 'not ok - %s\n' "could not create the stand-in directory" >&2
  exit 1
}
STANDIN_BIN=$(fm_agent_standin "$STANDIN_DIR") || {
  echo "skip: no long-running stand-in binary survives a rename (multicall coreutils, no C compiler)"
  exit 0
}

SESSION="fm-lab-control-smoke-$$"
export HERDR_SESSION="$SESSION"
SCRATCH=
LAB_PREPARED=0
VIEWER_STARTED=0
cleanup_all() {
  local status=$? cleanup_status=0
  trap - EXIT
  if [ "$VIEWER_STARTED" = 1 ]; then
    fm_herdr_lab_viewer stop "$SESSION" >/dev/null 2>&1 || {
      echo "not ok - could not detach the Herdr smoke lab viewer: $SESSION" >&2
      cleanup_status=1
    }
  fi
  if [ -n "$SCRATCH" ]; then
    if [ -d "$SCRATCH/home/state/hsmoke.git-hooks" ]; then
      chmod u+w "$SCRATCH/home/state/hsmoke.git-hooks" || {
        echo "not ok - could not restore write permission on test git hooks" >&2
        cleanup_status=1
      }
    fi
    rm -rf "$SCRATCH" || {
      echo "not ok - could not remove Herdr smoke scratch tree: $SCRATCH" >&2
      cleanup_status=1
    }
  fi
  if [ "$LAB_PREPARED" = 1 ]; then
    herdr_safe_stop_and_delete "$SESSION" || {
      echo "not ok - could not tear down Herdr smoke lab session: $SESSION" >&2
      cleanup_status=1
    }
  fi
  fm_test_cleanup
  [ "$cleanup_status" = 0 ] || status=1
  exit "$status"
}
trap cleanup_all EXIT
fm_herdr_lab_prepare "$SESSION" || fail "could not prepare isolated Herdr lab session"
LAB_PREPARED=1

SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/fm-control-herdr.XXXXXX")
SCRATCH=$(cd "$SCRATCH" && pwd)
HOME_DIR="$SCRATCH/home"
mkdir -p "$HOME_DIR/state" "$HOME_DIR/data/hsmoke"
cat > "$HOME_DIR/data/hsmoke/brief.md" <<'EOF'
# Task
## Captain's intent
Exercise Herdr lifecycle control safely.

## Firstmate spec
Keep the isolated endpoint and worktree intact.
EOF

# A real git worktree so the control plane's checkpoint has a real local copy.
PROJ="$SCRATCH/proj"
WT="$SCRATCH/wt"
mkdir -p "$PROJ"
git -C "$PROJ" init -q
printf '# proj\n' > "$PROJ/README.md"
git -C "$PROJ" add README.md
git -C "$PROJ" -c user.name='Firstmate Tests' -c user.email='tests@example.invalid' commit -qm initial
git -C "$PROJ" worktree add --quiet -b hsmoke "$WT"
PROJ_REAL=$(cd "$PROJ" && pwd -P)
WT_REAL=$(cd "$WT" && pwd -P)

# shellcheck source=/dev/null
. "$ROOT/bin/fm-backend.sh"
fm_backend_source herdr || fail "fm_backend_source herdr failed"

CONTAINER_RAW=$(fm_backend_herdr_container_ensure "$WT") || fail "container_ensure failed"
CONTAINER=${CONTAINER_RAW%%$'\t'*}
SEEDED_TAB_ID=${CONTAINER_RAW#*$'\t'}
WORKSPACE_ID=${CONTAINER#*:}
TASK_IDS=$(fm_backend_herdr_create_task "$CONTAINER" "fm-hsmoke" "$WT" "$SEEDED_TAB_ID") \
  || fail "create_task failed"
read -r TAB_ID PANE_ID <<EOF
$TASK_IDS
EOF
[ -n "$TAB_ID" ] && [ -n "$PANE_ID" ] || fail "create_task did not return tab/pane ids"

{
  echo "window=$SESSION:$PANE_ID"
  echo "endpoint_task_id=hsmoke"
  echo "worktree=$WT"
  echo "project=$PROJ"
  echo "harness=claude"
  echo "kind=ship"
  echo "mode=no-mistakes"
  echo "yolo=off"
  echo "model=default"
  echo "effort=default"
  echo "backend=herdr"
  echo "herdr_session=$SESSION"
  echo "herdr_workspace_id=$WORKSPACE_ID"
  echo "herdr_tab_id=$TAB_ID"
  echo "herdr_pane_id=$PANE_ID"
} > "$HOME_DIR/state/hsmoke.meta"

run_control() {
  env FM_HOME="$HOME_DIR" HERDR_SESSION="$SESSION" FM_SPAWN_NO_GUARD=1 \
    FM_CONTROL_POLL=0.2 FM_CONTROL_EXIT_WAIT=2 \
    "$ROOT/bin/fm-control.sh" "$@" 2>&1
}

# --- no registered agent: the endpoint exists but hosts no agent ------------

OUT=$(run_control hsmoke exit) || fail "exit against an agent-free herdr pane should be idempotent success: $OUT"
case "$OUT" in
  "already-stopped hsmoke"*) : ;;
  *) fail "an agent-free herdr pane should report already-stopped, got: $OUT" ;;
esac
pass "real herdr: exit on a pane with no registered agent is idempotent success"

# --- the recovery-grade read, against the real binary ------------------------
#
# The classification that decides whether a task can be recovered at all is read
# out of what herdr actually answers, so a stub can only confirm the assumption
# already written into the stub. Its logic is pinned portably in
# tests/fm-backend-herdr.test.sh; this is the check that notices when the real
# client stops answering the way that logic expects, and it names the version so
# a release change is attributed rather than mysterious.
HERDR_VERSION=$(herdr --version 2>&1 | head -1)
HERDR_VERSION=${HERDR_VERSION#herdr }
version_fail() {  # <message>
  fail "$1 [herdr $HERDR_VERSION]"
}

STATE=$(fm_backend_agent_state herdr "$SESSION:$PANE_ID")
[ "$STATE" = dead ] \
  || version_fail "a real, present, agent-free pane reads '$STATE' rather than 'dead'; every relaunch would be refused"

# `status --json` is the second signal, and the only one that answers for a
# session whose operational calls cannot be reached at all. A release that drops
# or renames `.server.running` would silently make every gone endpoint
# unrecoverable again, so it is asserted by name on both a live and an absent
# session.
[ "$(fm_backend_herdr_server_running_state "$SESSION")" = running ] \
  || version_fail "this run's own live lab session does not report .server.running=true through status --json"
[ "$(fm_backend_herdr_server_running_state "fm-lab-never-started-$$")" = stopped ] \
  || version_fail "a session with no server does not report .server.running=false, so authoritative absence can no longer be told from an unreadable read"

# Issue #4091's exact stranding shape: an endpoint recorded in a session whose
# server is not running used to read `unreadable` and block recovery.
[ "$(fm_backend_agent_state herdr "fm-lab-never-started-$$:w1:p2")" = missing ] \
  || version_fail "an endpoint in a session with no running server is not classified as recoverable"

# And the safety direction: an uninterpretable read must never license recovery.
[ "$(fm_backend_agent_state herdr "no-separator-here")" = unreadable ] \
  || version_fail "a malformed endpoint target does not stay unreadable"
pass "real herdr $HERDR_VERSION: a gone session reads recoverable while a live pane and a malformed target do not"

FAKEBIN="$SCRATCH/fakebin"
mkdir -p "$FAKEBIN"
cat > "$FAKEBIN/codex" <<EOF
#!/usr/bin/env bash
: > "$SCRATCH/codex-launched"
EOF
chmod +x "$FAKEBIN/codex"
printf -v FAKEBIN_Q '%q' "$FAKEBIN"
printf -v PROJ_Q '%q' "$PROJ"
fm_backend_herdr_send_text_line "$SESSION:$PANE_ID" "export PATH=$FAKEBIN_Q:\$PATH" \
  || fail "could not put the inert test harness on the pane PATH"
fm_backend_herdr_send_text_line "$SESSION:$PANE_ID" "cd -- $PROJ_Q" \
  || fail "could not move the agent-free pane out of its recorded worktree"
for _ in $(seq 1 20); do
  [ "$(fm_backend_herdr_current_path "$SESSION:$PANE_ID" 2>/dev/null || true)" != "$PROJ_REAL" ] || break
  sleep 0.1
done
[ "$(fm_backend_herdr_current_path "$SESSION:$PANE_ID" 2>/dev/null || true)" = "$PROJ_REAL" ] \
  || fail "the real Herdr pane did not drift out of its recorded worktree"

OUT=$(env FM_HOME="$HOME_DIR" HERDR_SESSION="$SESSION" FM_SPAWN_NO_GUARD=1 \
  "$ROOT/bin/fm-spawn.sh" hsmoke --relaunch --harness codex) \
  || fail "a drifted, agent-free Herdr pane should be re-homed and relaunched: $OUT"
for _ in $(seq 1 20); do
  [ ! -e "$SCRATCH/codex-launched" ] || break
  sleep 0.1
done
[ -e "$SCRATCH/codex-launched" ] || fail "the replacement harness was not launched"
[ "$(fm_backend_herdr_current_path "$SESSION:$PANE_ID" 2>/dev/null || true)" = "$WT_REAL" ] \
  || fail "the relaunched Herdr shell did not end up in its recorded worktree"
[ "$(sed -n 's/^window=//p' "$HOME_DIR/state/hsmoke.meta" | tail -1)" = "$SESSION:$PANE_ID" ] \
  || fail "the Herdr relaunch replaced its endpoint instead of reusing it"
herdr pane get "$PANE_ID" --session "$SESSION" >/dev/null 2>&1 \
  || fail "the Herdr relaunch removed the endpoint it was required to reuse"
awk -F= '$1 == "harness" {$0="harness=claude"} {print}' "$HOME_DIR/state/hsmoke.meta" \
  > "$HOME_DIR/state/hsmoke.meta.tmp"
mv "$HOME_DIR/state/hsmoke.meta.tmp" "$HOME_DIR/state/hsmoke.meta"
pass "real herdr: a drifted agent-free shell returns to its worktree and reuses the same endpoint"

if OUT=$(run_control hsmoke interrupt 2>&1); then
  fail "interrupt should refuse when herdr reports no agent on the pane: $OUT"
fi
case "$OUT" in
  *"nothing to interrupt"*) : ;;
  *) fail "the interrupt refusal should say there is no agent, got: $OUT" ;;
esac
pass "real herdr: interrupt refuses when herdr's own agent registry reports no agent"

# --- a registered agent WITH a live process: classification flips ------------
#
# A registration alone no longer proves an agent (issue #4115): the adapter
# verifies the pane's processes through the real `pane process-info` view. So
# the registered agent is backed by a real agent-named foreground process - a
# symlink named `claude` to the fm_agent_standin stand-in decided above, the same
# construction tests/fm-tmux-agent-liveness.test.sh uses (the symlink name is
# what the kernel records as argv[0]; tests/lib.sh owns why it is never a copy).
AGENT_BIN="$SCRATCH/agentbin"
mkdir -p "$AGENT_BIN"
ln -s "$STANDIN_BIN" "$AGENT_BIN/claude"
printf -v AGENT_Q '%q' "$AGENT_BIN/claude"

wait_process_state() {  # <expected> <tries>
  local expected=$1 tries=$2 i=0
  while [ "$i" -lt "$tries" ]; do
    [ "$(fm_backend_herdr_pane_process_state "$SESSION" "$PANE_ID")" != "$expected" ] || return 0
    sleep 0.1
    i=$((i + 1))
  done
  return 1
}

start_agent_process() {
  fm_backend_herdr_send_text_line "$SESSION:$PANE_ID" "$AGENT_Q 900" \
    || fail "could not start the agent-named foreground process in the task pane"
  wait_process_state agent 50 \
    || version_fail "a real agent-named foreground process reads '$(fm_backend_herdr_pane_process_state "$SESSION" "$PANE_ID")' rather than 'agent' through pane process-info"
}

start_agent_process
herdr pane report-agent "$PANE_ID" --source fm-control-smoke --agent fm-control-smoke-agent \
  --state idle --session "$SESSION" >/dev/null 2>&1 \
  || fail "could not register a live agent on the task pane"

STATE=$(fm_backend_agent_state herdr "$SESSION:$PANE_ID")
[ "$STATE" = alive ] || fail "herdr should classify a registered agent with a live process as alive, got '$STATE'"

OUT=$(run_control hsmoke interrupt) || fail "interrupt against a registered agent should succeed: $OUT"
case "$OUT" in
  *"interrupt-delivered hsmoke harness=claude backend=herdr verified=agent-alive cancel=unconfirmed"*) : ;;
  *) fail "interrupt should report the agent-alive proof on herdr, got: $OUT" ;;
esac
pass "real herdr: interrupt delivers the harness's key and proves the agent survived it"

herdr pane get "$PANE_ID" --session "$SESSION" >/dev/null 2>&1 \
  || fail "the control plane must never remove the endpoint it was operating on"
[ -d "$WT" ] || fail "the control plane must never remove the task's local copy"
pass "real herdr: no control verb removed the endpoint or the task's local copy"

# --- the stale registration (issue #4115): the agent process is gone, the ---
# --- record is not, and recovery must proceed anyway ------------------------
#
# Stopping the agent-named process leaves the pane a plain shell while Herdr
# keeps the registration, which is exactly the shape a Pi crew leaves behind
# when it exits under a nested shell. Before the fix this read `alive` forever:
# exit waited out its timeout and refused, and relaunch was refused for good.
AGENT_PID=$(herdr pane process-info --pane "$PANE_ID" --session "$SESSION" 2>/dev/null \
  | jq -r '.result.process_info.foreground_processes[0].pid // empty')
[ -n "$AGENT_PID" ] || fail "could not read the agent-named process pid from pane process-info"
kill "$AGENT_PID" 2>/dev/null || fail "could not stop the agent-named process"
wait_process_state shell 50 \
  || version_fail "after the agent process exited the pane reads '$(fm_backend_herdr_pane_process_state "$SESSION" "$PANE_ID")' rather than 'shell' through pane process-info. Raw process-info: $(herdr pane process-info --pane "$PANE_ID" --session "$SESSION" 2>&1 | tr -d '\n')"

# The divergence that makes this case non-vacuous: Herdr's own registry still
# reports the agent, and only the process-level view disagrees.
REGISTERED=$(herdr agent get "$PANE_ID" --session "$SESSION" 2>/dev/null | jq -r '.result.agent.agent_status // empty')
[ -n "$REGISTERED" ] \
  || version_fail "Herdr released the registration when the agent process exited, so this run cannot prove the stale-registration path; the classifier still reads dead through agent_not_found"

PANE_STATE=$(fm_backend_herdr_pane_agent_state "$SESSION" "$PANE_ID")
[ "$PANE_STATE" = stale-agent ] \
  || version_fail "a registration over a shell-only pane reads '$PANE_STATE' rather than 'stale-agent'"
STATE=$(fm_backend_agent_state herdr "$SESSION:$PANE_ID")
[ "$STATE" = dead ] \
  || version_fail "a registration over a shell-only pane recovers as '$STATE' rather than 'dead'; every relaunch would be refused"
pass "real herdr $HERDR_VERSION: a registration Herdr keeps after its agent exits reads stale-agent and recovers as dead"

OUT=$(run_control hsmoke exit) || fail "exit against a stale-registration pane should be idempotent success: $OUT"
case "$OUT" in
  "already-stopped hsmoke"*) : ;;
  *) fail "a stale-registration pane should report already-stopped, got: $OUT" ;;
esac
pass "real herdr: exit on a pane with a stale registration is idempotent success"

rm -f "$SCRATCH/codex-launched"
OUT=$(env FM_HOME="$HOME_DIR" HERDR_SESSION="$SESSION" FM_SPAWN_NO_GUARD=1 \
  "$ROOT/bin/fm-spawn.sh" hsmoke --relaunch --harness codex) \
  || fail "a stale-registration Herdr pane should be relaunched: $OUT"
for _ in $(seq 1 20); do
  [ ! -e "$SCRATCH/codex-launched" ] || break
  sleep 0.1
done
[ -e "$SCRATCH/codex-launched" ] || fail "the replacement harness was not launched after the stale registration"
[ "$(sed -n 's/^window=//p' "$HOME_DIR/state/hsmoke.meta" | tail -1)" = "$SESSION:$PANE_ID" ] \
  || fail "the relaunch replaced its endpoint instead of reusing it"
herdr pane get "$PANE_ID" --session "$SESSION" >/dev/null 2>&1 \
  || fail "the relaunch removed the endpoint it was required to reuse"
[ -d "$WT" ] || fail "the relaunch must never remove the task's local copy"
awk -F= '$1 == "harness" {$0="harness=claude"} {print}' "$HOME_DIR/state/hsmoke.meta" \
  > "$HOME_DIR/state/hsmoke.meta.tmp"
mv "$HOME_DIR/state/hsmoke.meta.tmp" "$HOME_DIR/state/hsmoke.meta"
pass "real herdr: a stale registration no longer blocks relaunch, and the endpoint and local copy survive"

# Last: the foreground process is the sleeping stand-in, so the pane never draws any
# recognized composer chrome. exit's composer-empty guard (bin/fm-control.sh)
# therefore refuses before ever typing the exit command, rather than typing it
# into a live agent that ignores it and reporting a stop that did not happen.
start_agent_process
herdr pane report-agent "$PANE_ID" --source fm-control-smoke --agent fm-control-smoke-agent \
  --state idle --session "$SESSION" >/dev/null 2>&1 \
  || fail "could not re-register the live agent on the task pane"
if OUT=$(run_control hsmoke exit 2>&1); then
  fail "exit should fail closed when the agent's composer is not proven empty: $OUT"
fi
case "$OUT" in
  *"composer visibly holds pending text; refusing to type the /exit exit command"*|*"not proven empty; refusing to type the /exit exit command"*) : ;;
  *) fail "the exit failure should refuse to type the /exit command for an unproven or pending composer, got: $OUT" ;;
esac
[ "$(fm_backend_agent_state herdr "$SESSION:$PANE_ID")" = alive ] \
  || fail "the exit refusal did not preserve the fake foreground agent"
SCREEN_AFTER=$(fm_backend_herdr_visible_capture "$SESSION:$PANE_ID") \
  || fail "could not read the pane after the exit refusal"
case "$SCREEN_AFTER" in
  *'/exit'*) fail "the refused /exit command appeared on the agent pane" ;;
esac
pass "real herdr: exit refuses an unproven or pending composer without typing an exit command"

# --- exit --close-terminal: a parked task gives up its idle terminal -------
# A second task, so the panes above stay as the earlier cases left them.
# new_close_task <id>: a fresh agent-free task tab in the worktree, recorded.
new_close_task() {
  local id=$1 ids tab pane
  ids=$(fm_backend_herdr_create_task "$CONTAINER" "fm-$id" "$WT" "") || fail "create_task failed for $id"
  read -r tab pane <<EOF
$ids
EOF
  sed -e "s|^window=.*|window=$SESSION:$pane|" -e "s|^endpoint_task_id=.*|endpoint_task_id=$id|" \
    -e "s|^herdr_tab_id=.*|herdr_tab_id=$tab|" -e "s|^herdr_pane_id=.*|herdr_pane_id=$pane|" \
    "$HOME_DIR/state/hsmoke.meta" > "$HOME_DIR/state/$id.meta"
  cp -R "$HOME_DIR/data/hsmoke" "$HOME_DIR/data/$id"
  printf '%s\n' "$pane"
}
HEAD_BEFORE=$(git -C "$WT" rev-parse HEAD)
printf 'uncommitted\n' > "$WT/close-terminal-probe.txt"
CLOSE_PANE=$(new_close_task hsclose)
sleep 1
OUT=$(run_control hsclose exit --close-terminal) || fail "exit --close-terminal on an agent-free pane should succeed: $OUT"
case "$OUT" in
  *"closed hsclose's stopped terminal"*"already-stopped hsclose"*) : ;;
  *) fail "exit --close-terminal should close the idle terminal and report the stop, got: $OUT" ;;
esac
[ "$(fm_backend_herdr_pane_presence_state "$SESSION" "$CLOSE_PANE")" = dead ] \
  || fail "exit --close-terminal left the idle task pane open"
grep -qx 'terminal=closed' "$HOME_DIR/state/hsclose.control-parked" \
  || fail "the park record does not note the closed terminal"
[ "$(git -C "$WT" rev-parse HEAD)" = "$HEAD_BEFORE" ] && [ -f "$WT/close-terminal-probe.txt" ] \
  || fail "closing the terminal changed the worktree"
[ "$(fm_backend_herdr_pane_presence_state "$SESSION" "$PANE_ID")" = present ] \
  || fail "closing one task's terminal touched another task's pane"
pass "real herdr: exit --close-terminal closes only the idle task terminal and keeps the worktree and records"

# A tab that holds a second pane is not provably the task's own terminal.
TWO_PANE=$(new_close_task hstwo)
herdr pane split "$TWO_PANE" --direction right --no-focus --session "$SESSION" >/dev/null 2>&1 \
  || fail "could not split the second task's pane"
sleep 1
OUT=$(run_control hstwo exit --close-terminal) || fail "exit --close-terminal should still stop successfully: $OUT"
case "$OUT" in
  *"stopped terminal was left open: its tab holds other panes"*) : ;;
  *) fail "a tab with another pane should be left open with its reason, got: $OUT" ;;
esac
[ "$(fm_backend_herdr_pane_presence_state "$SESSION" "$TWO_PANE")" = present ] \
  || fail "exit --close-terminal closed a pane whose tab held another pane"
if OUT=$(run_control hstwo interrupt --close-terminal 2>&1); then
  fail "--close-terminal must be refused outside exit: $OUT"
fi
pass "real herdr: exit --close-terminal leaves a shared tab open and the option applies to exit only"

# A terminal a person is viewing stays open even when everything else proves it
# idle: a real foreground client attached and sitting on the task's tab.
if command -v python3 >/dev/null 2>&1; then
  VIEW_PANE=$(new_close_task hsview)
  VIEW_TAB=$(sed -n 's/^herdr_tab_id=//p' "$HOME_DIR/state/hsview.meta")
  herdr tab focus "$VIEW_TAB" --session "$SESSION" >/dev/null 2>&1 || fail "could not focus the viewed task's tab"
  fm_herdr_lab_viewer start "$SESSION" >/dev/null || fail "could not attach a foreground viewer to the lab session"
  VIEWER_STARTED=1
  sleep 1
  OUT=$(run_control hsview exit --close-terminal) || fail "exit --close-terminal should still stop successfully: $OUT"
  case "$OUT" in
    *"stopped terminal was left open: a person may be viewing it"*) : ;;
    *) fail "a viewed terminal should be left open with its reason, got: $OUT" ;;
  esac
  [ "$(fm_backend_herdr_pane_presence_state "$SESSION" "$VIEW_PANE")" = present ] \
    || fail "exit --close-terminal closed the terminal a person was viewing"
  ! grep -qx 'terminal=closed' "$HOME_DIR/state/hsview.control-parked" \
    || fail "the park record claims a closed terminal that was kept"
  fm_herdr_lab_viewer stop "$SESSION" >/dev/null || fail "could not detach the lab viewer"
  VIEWER_STARTED=0
  pass "real herdr: exit --close-terminal never closes the terminal a person is viewing"
else
  echo "skip - the viewed-terminal case needs python3 for the lab viewer"
fi
rm -f "$WT/close-terminal-probe.txt"

# Reclaim reuses a workspace Herdr's own Open worktree made for the checkout:
# the lookup names it, and names nothing for a checkout Herdr has not opened.
[ -z "$(fm_backend_herdr_worktree_open_workspace "$SESSION" "$PROJ")" ] \
  || fail "the open-workspace lookup named a workspace for a checkout Herdr never opened"
OPENED=$(herdr worktree open --cwd "$PROJ" --path "$WT" --label hs-native --session "$SESSION" 2>/dev/null \
  | jq -r '.result.workspace.workspace_id // empty')
[ -n "$OPENED" ] || fail "herdr worktree open did not open the task worktree"
[ "$(fm_backend_herdr_worktree_open_workspace "$SESSION" "$WT")" = "$OPENED" ] \
  || fail "the open-workspace lookup did not name the workspace Herdr opened for the worktree"
pass "real herdr: the reclaim lookup names the workspace Herdr's Open worktree made, and nothing otherwise"

# With no such workspace, a reclaim opens one for the checkout alone: outside the
# supervisor's workspace, holding only the task's tab once the seeded one goes,
# and found again rather than duplicated on a retry.
OWN_WT="$SCRATCH/own-wt"
git -C "$PROJ" worktree add -q -b own-ws "$OWN_WT" || fail "could not add the second worktree"
OWN=$(fm_backend_herdr_worktree_own_workspace "$SESSION" "$OWN_WT" "└ hsown") || fail "no dedicated workspace was opened"
OWN_WS=${OWN%%$'\t'*} OWN_SEED=${OWN#*$'\t'}
[ -n "$OWN_WS" ] && [ -n "$OWN_SEED" ] || fail "the dedicated workspace returned incomplete ids: $OWN"
[ "$OWN_WS" != "${CONTAINER#*:}" ] || fail "the dedicated workspace is the supervisor's own"
fm_backend_herdr_create_task "$SESSION:$OWN_WS" fm-hsown "$OWN_WT" "$OWN_SEED" >/dev/null || fail "no task tab in the dedicated workspace"
[ "$(herdr tab list --workspace "$OWN_WS" --session "$SESSION" | jq -r '[.result.tabs[].label] | join(",")')" = fm-hsown ] \
  || fail "the dedicated workspace holds more than the task's tab"
[ "$(fm_backend_herdr_worktree_open_workspace "$SESSION" "$OWN_WT")" = "$OWN_WS" ] \
  || fail "the reclaim lookup does not find the dedicated workspace, so a retry would duplicate it"
pass "real herdr: a reclaimed task gets its own workspace, separate from the supervisor's, exactly once"

# Closing a stopped terminal on a reclaimed task's own workspace (`└ <id>` with
# no ` · ` suffix) must recognize that workspace as the task's own even when the
# tab label is not `fm-<id>`, while keeping a sibling prefix (`└ <id>-other`) open.
OWN_TAB=$(herdr tab list --workspace "$OWN_WS" --session "$SESSION" | jq -r '.result.tabs[0].tab_id')
OWN_PANE=$(herdr pane list --workspace "$OWN_WS" --session "$SESSION" | jq -r '.result.panes[0].pane_id')
herdr tab rename "$OWN_TAB" --label shell --session "$SESSION" >/dev/null 2>&1 || true
sed -e "s|^window=.*|window=$SESSION:$OWN_PANE|" -e "s|^worktree=.*|worktree=$OWN_WT|" \
  -e "s|^endpoint_task_id=.*|endpoint_task_id=hsown|" -e "s|^herdr_workspace_id=.*|herdr_workspace_id=$OWN_WS|" \
  -e "s|^herdr_tab_id=.*|herdr_tab_id=$OWN_TAB|" -e "s|^herdr_pane_id=.*|herdr_pane_id=$OWN_PANE|" \
  "$HOME_DIR/state/hsmoke.meta" > "$HOME_DIR/state/hsown.meta"
cp -R "$HOME_DIR/data/hsmoke" "$HOME_DIR/data/hsown"
sleep 1
OUT=$(run_control hsown exit --close-terminal) || fail "exit --close-terminal on reclaimed own workspace failed: $OUT"
case "$OUT" in
  *"closed hsown's stopped terminal"*) : ;;
  *) fail "exit --close-terminal should close a reclaimed task's own '└ <id>' workspace terminal, got: $OUT" ;;
esac
[ "$(fm_backend_herdr_pane_presence_state "$SESSION" "$OWN_PANE")" = dead ] \
  || fail "exit --close-terminal left the reclaimed task's own workspace pane open"
pass "real herdr: exit --close-terminal closes a reclaimed task's own '└ <id>' workspace"

fm_backend_herdr_kill "$SESSION:$PANE_ID" 2>/dev/null || true
