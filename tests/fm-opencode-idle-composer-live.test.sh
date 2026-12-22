#!/usr/bin/env bash
# Token-free installed OpenCode guard: an idle OpenCode 2 worker after a finished turn reads a
# proven `empty` composer through the Herdr adapter's own composer read, so fm-control.sh can
# type its exit, and typed text still reads `pending`.
#
# OpenCode 2 draws a status rail below its composer's floor rule. Every cursorless read (Herdr,
# cmux, Orca, Zellij, Tern) used to take that rail for a live shape below the composer and
# answer `unknown`, which made fm-control.sh refuse exit and relaunch on an idle worker. The
# portable regression (test_matrix_opencode2_status_rail_cursorless in
# tests/fm-composer-lib.test.sh) pins the classifier on captured screens; only the real binary
# proves the screen still looks like that.
#
# The installed `opencode --standalone` TUI runs in a private tmux server against the scripted
# local stand-in model (tests/fixtures/fm-openai-script-stub.py), with a clean environment and
# a private HOME and XDG directories, so no model is called, no tokens are spent, and no login
# or credential is read. No Herdr server is started or touched: bin/backends/herdr.sh is
# sourced and only its viewport capture is pointed at the private tmux pane, so the verdict
# comes from fm_backend_herdr_composer_state itself. The pane is 120 columns wide because a
# wider pane with no provider connected draws OpenCode's `/connect` card over the composer rows,
# a separate known limitation (.agents/skills/harness-adapters/references/harness/opencode.md).
# Enabled by default wherever opencode, tmux, python3, jq and git are installed;
# FM_OPENCODE_IDLE_COMPOSER_LIVE=1 makes an absent tool or an unusable run a failure, and =0
# skips.
set -eu

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

fm_live_gate default-on FM_OPENCODE_IDLE_COMPOSER_LIVE opencode tmux python3 jq git

TMP_ROOT=$(cd "$(fm_test_tmproot fm-opencode-idle-composer)" && pwd -P)
OPENCODE_VERSION=$(opencode --version 2>/dev/null | head -n 1)
OPENCODE_VERSION=${OPENCODE_VERSION#opencode }
OPENCODE_VERSION=${OPENCODE_VERSION#v}
REAL_TMUX=$(command -v tmux)
SOCKET="fm-oc-idle-$$"
TARGET=oc:0
STUB_PID=''
cleanup() {
  "$REAL_TMUX" -L "$SOCKET" kill-server >/dev/null 2>&1 || true
  [ -z "$STUB_PID" ] || kill "$STUB_PID" 2>/dev/null || true
  fm_test_cleanup
}
# lib.sh's own EXIT trap is fm_test_cleanup; this one replaces it, so it must run it too.
trap cleanup EXIT

unusable() {
  if [ "${FM_OPENCODE_IDLE_COMPOSER_LIVE:-}" = 1 ] || [ "${FM_LIVE:-}" = 1 ]; then
    fail "$1"
  fi
  printf 'skip: live: %s\n' "$1"
  exit 0
}

ptmux() { "$REAL_TMUX" -L "$SOCKET" "$@"; }
screen_plain() { ptmux capture-pane -p -t "$TARGET" 2>/dev/null || true; }
show_screen() { screen_plain | sed 's/[[:space:]]*$//' | grep -v '^$' | tail -n 12 >&2 || true; }

L=$TMP_ROOT/lab
mkdir -p "$L/env-home" "$L/xdg-config" "$L/xdg-data" "$L/xdg-state" "$L/xdg-cache" "$L/wt"
git -C "$L/wt" init -q -b main
printf '%s\n' '[{"text":"finished the check"}]' >"$L/script.json"
python3 -I "$ROOT/tests/fixtures/fm-openai-script-stub.py" "$L/port" "$L/script.json" "$L/capture.jsonl" &
STUB_PID=$!
for _ in $(seq 1 50); do
  [ -s "$L/port" ] && break
  sleep 0.1
done
[ -s "$L/port" ] || fail "the stand-in model did not start"
jq -cn --arg base "http://127.0.0.1:$(cat "$L/port")/v1" '{
  providers: {stub: {name: "Stub", package: "aisdk:@ai-sdk/openai-compatible",
    settings: {apiKey: "synthetic", baseURL: $base}, models: {stub: {name: "Stub"}}}},
  model: "stub/stub", autoupdate: false, permission: {"*": "allow"}}' >"$L/config.json"
cat >"$L/launch.sh" <<EOF
#!/usr/bin/env bash
cd $(printf '%q' "$L/wt") || exit 1
env -i PATH=$(printf '%q' "$PATH") HOME=$(printf '%q' "$L/env-home") TERM=xterm-256color COLORTERM=truecolor \\
  XDG_CONFIG_HOME=$(printf '%q' "$L/xdg-config") XDG_DATA_HOME=$(printf '%q' "$L/xdg-data") \\
  XDG_STATE_HOME=$(printf '%q' "$L/xdg-state") XDG_CACHE_HOME=$(printf '%q' "$L/xdg-cache") \\
  OPENCODE_DB=$(printf '%q' "$L/opencode.db") OPENCODE_DISABLE_AUTOUPDATE=1 OPENCODE_DISABLE_MODELS_FETCH=1 \\
  OPENCODE_CONFIG_CONTENT="\$(cat $(printf '%q' "$L/config.json"))" \\
  opencode --standalone --prompt 'say hello'
echo FM-OPENCODE-EXITED
sleep 600
EOF
chmod +x "$L/launch.sh"
ptmux -f /dev/null new-session -d -s oc -x 120 -y 40 "$L/launch.sh" \
  || fail "could not start the private tmux server"
ptmux set-option -t oc window-size manual >/dev/null 2>&1 || true

# Idle after one finished turn: the reply is on screen, no turn is running, and the footer is drawn.
idle=0
for _ in $(seq 1 120); do
  s=$(screen_plain)
  case "$s" in
    *FM-OPENCODE-EXITED*) show_screen; fail "opencode $OPENCODE_VERSION exited before going idle" ;;
  esac
  if [ -s "$L/capture.jsonl" ] && printf '%s' "$s" | grep -q 'finished the check' \
    && printf '%s' "$s" | grep -Eq '┃ +(Build|Plan) · ' \
    && ! printf '%s' "$s" | grep -q 'esc interrupt'; then
    idle=1
    break
  fi
  sleep 0.5
done
if [ "$idle" != 1 ]; then
  show_screen
  [ -s "$L/capture.jsonl" ] || unusable "opencode $OPENCODE_VERSION sent no request to the stand-in model"
  fail "opencode $OPENCODE_VERSION never reached an idle screen after its first turn"
fi
sleep 1

# Non-vacuousness: something must be drawn below the floor rule, or the read below proves nothing
# about it.
s=$(screen_plain)
rail=$(printf '%s\n' "$s" | awk '/^[[:space:]]*╹▀/ { getline; print; exit }')
[ -n "${rail//[[:space:]]/}" ] \
  || { show_screen; fail "opencode $OPENCODE_VERSION drew no floor rule with a status row below it, so the shape this guard checks has changed"; }

# The Herdr adapter's own composer read, with only its viewport capture pointed at this pane.
herdr_state() {
  # shellcheck disable=SC2016
  bash -c '
    . "$1/bin/backends/herdr.sh"
    tmux_bin=$2 socket=$3 pane=$4
    fm_backend_herdr_visible_capture_ansi() { "$tmux_bin" -L "$socket" capture-pane -e -p -t "$pane"; }
    fm_backend_herdr_visible_capture() { "$tmux_bin" -L "$socket" capture-pane -p -t "$pane"; }
    fm_backend_herdr_composer_identity() { return 1; }
    fm_backend_herdr_composer_state fm:oc-pane
  ' _ "$ROOT" "$REAL_TMUX" "$SOCKET" "$TARGET"
}
# The same screen through the cursorless unstyled profile (cmux, Orca) and tmux's cursor read.
classify() {  # <caps> [cursor]
  # shellcheck disable=SC2016
  bash -c '. "$1/bin/fm-composer-lib.sh"; fm_composer_classify_screen "$2" "$3" "${4:-}"' \
    _ "$ROOT" "$1" "$(ptmux capture-pane -e -p -t "$TARGET")" "${2:-}"
}

verdict=$(herdr_state)
[ "$verdict" = empty ] || { show_screen; fail "opencode $OPENCODE_VERSION idle after a turn: the Herdr composer read is '$verdict', not empty, so fm-control.sh would refuse exit and relaunch"; }
verdict=$(classify styled=0)
[ "$verdict" = empty ] || { show_screen; fail "opencode $OPENCODE_VERSION idle after a turn: the unstyled cursorless read is '$verdict', not empty"; }
cy=$(ptmux display-message -p -t "$TARGET" '#{cursor_y}')
verdict=$(classify $'styled=1\ncursor=1\nidentity=1' "$cy")
[ "$verdict" = empty ] || { show_screen; fail "opencode $OPENCODE_VERSION idle after a turn: the tmux cursor read is '$verdict', not empty"; }
pass "opencode $OPENCODE_VERSION: the idle composer after a turn reads empty through the Herdr adapter, the unstyled cursorless read and the tmux cursor read"

ptmux send-keys -t "$TARGET" -l 'fix the doorbell skip'
sleep 1.5
verdict=$(herdr_state)
[ "$verdict" = pending ] || { show_screen; fail "opencode $OPENCODE_VERSION with typed text: the Herdr composer read is '$verdict', not pending"; }
verdict=$(classify styled=0)
[ "$verdict" = unknown ] || { show_screen; fail "opencode $OPENCODE_VERSION with typed text: the unstyled cursorless read is '$verdict', not unknown"; }
pass "opencode $OPENCODE_VERSION: typed text reads pending through the Herdr adapter and unknown unstyled"

# The OpenCode 2 exit fm-control.sh sends once the composer is proven empty: Ctrl-U, Ctrl-C, and
# one more Ctrl-C if the agent is still alive.
ptmux send-keys -t "$TARGET" C-u
sleep 1
verdict=$(herdr_state)
[ "$verdict" = empty ] || { show_screen; fail "opencode $OPENCODE_VERSION after Ctrl-U: the Herdr composer read is '$verdict', not empty"; }
ptmux send-keys -t "$TARGET" C-c
exited=0
for i in $(seq 1 40); do
  if screen_plain | grep -q FM-OPENCODE-EXITED; then
    exited=1
    break
  fi
  [ "$i" != 10 ] || ptmux send-keys -t "$TARGET" C-c
  sleep 0.5
done
[ "$exited" = 1 ] || { show_screen; fail "opencode $OPENCODE_VERSION did not exit on the Ctrl-C exit from a proven-empty composer"; }
pass "opencode $OPENCODE_VERSION: the exit keys from the proven-empty composer stop the agent"
