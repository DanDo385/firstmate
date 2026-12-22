#!/usr/bin/env bash
# tests/fm-worker-channel.test.sh - bin/fm-worker-channel.sh, the one-command
# form of a worker's status line, inbox listing and acknowledgement.
#
# The helper must do exactly what the brief's compound lines do: append the
# status line, record it in the fleet ledger and ring the fast-wake doorbell
# only when each is enabled, list unhandled records in numeric order, and move
# one record into handled/. It must refuse anything that would reach another
# file through its arguments, because an allow rule admits its trailing text.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-worker-channel)
CHANNEL="$ROOT/bin/fm-worker-channel.sh"

# A home with state/, config/ and one task's inbox.
make_home() {  # <name> -> echoes the home
  local home="$TMP_ROOT/$1"
  mkdir -p "$home/state/t1.inbox/handled" "$home/config"
  printf '%s' "$home"
}

# The helper as a worker runs it: no firstmate environment at all.
channel() {
  env -i PATH="$PATH" "$CHANNEL" "$@"
}

test_status_appends_and_honors_the_ledger_and_doorbell_switches() {
  local home status out
  home=$(make_home status-off)
  status="$home/state/t1.status"
  channel status "$home/config" "$status" 'working [at=1]: started' || fail "a status append must succeed"
  [ "$(cat "$status")" = 'working [at=1]: started' ] || fail "the status line must be appended verbatim, got '$(cat "$status")'"
  assert_absent "$home/state/fleet-ledger.jsonl" "the ledger must stay untouched while config/fleet-ledger is absent"
  assert_absent "$home/state/.watch-doorbell" "the doorbell must not ring while fast wake is off"

  home=$(make_home status-on)
  status="$home/state/t1.status"
  : > "$home/config/fleet-ledger"
  : > "$home/config/watch-fast-wake"
  channel status "$home/config" "$status" 'working [at=1]: started' || fail "the first status append must succeed"
  channel status "$home/config" "$status" "done [at=2]: it's \$(not) run" || fail "the second status append must succeed"
  [ "$(sed -n 2p "$status")" = "done [at=2]: it's \$(not) run" ] || fail "status text must be stored literally, got '$(sed -n 2p "$status")'"
  [ "$(grep -c 'task.status' "$home/state/fleet-ledger.jsonl")" = 2 ] \
    || fail "each status line must be recorded once in the ledger: $(cat "$home/state/fleet-ledger.jsonl" 2>/dev/null)"
  assert_present "$home/state/.watch-doorbell" "the doorbell must ring when config/watch-fast-wake exists"

  out=$(channel status "$home/config" "$status" $'two\nlines' 2>&1) && fail "a status line holding a newline must refuse"
  assert_contains "$out" "must be one line" "the refusal must say why"
  [ "$(grep -c . "$status")" = 2 ] || fail "a refused status line must not be written"
  out=$(channel status "$home/config" "$status" 'x' "$TMP_ROOT/elsewhere" 2>&1)
  [ $? -eq 2 ] || fail "an extra argument must be a usage error"
  assert_absent "$TMP_ROOT/elsewhere" "an extra argument must not reach another file"
  out=$(channel status "$home/config" "$TMP_ROOT/missing-dir/t1.status" 'x' 2>&1) && fail "an unwritable status file must fail"
  pass "fm-worker-channel status: appends literally and records the ledger and doorbell only when enabled"
}

test_inbox_lists_unhandled_records_in_numeric_order() {
  local home out
  home=$(make_home inbox)
  for n in 010 002 001 100; do
    printf 'm%s\n' "$n" > "$home/state/t1.inbox/$n.msg"
  done
  printf 'handled\n' > "$home/state/t1.inbox/handled/003.msg"
  printf 'note\n' > "$home/state/t1.inbox/notes.txt"
  out=$(channel inbox "$home/state/t1.inbox") || fail "the inbox listing must succeed"
  [ "$out" = "$(printf '%s\n' "$home/state/t1.inbox/001.msg" "$home/state/t1.inbox/002.msg" "$home/state/t1.inbox/010.msg" "$home/state/t1.inbox/100.msg")" ] \
    || fail "the listing must hold only unhandled records in numeric order, got: $out"
  out=$(channel inbox "$home/state/absent.inbox") || fail "an absent inbox must not be an error"
  [ -z "$out" ] || fail "an absent inbox must list nothing, got '$out'"
  pass "fm-worker-channel inbox: lists unhandled records numerically and treats an absent inbox as empty"
}

test_ack_moves_only_a_named_record_into_handled() {
  local home out name
  home=$(make_home ack)
  printf 'm\n' > "$home/state/t1.inbox/001.msg"
  printf 'secret\n' > "$home/state/keep.msg"
  channel ack "$home/state/t1.inbox" 001.msg || fail "acknowledging a waiting record must succeed"
  assert_present "$home/state/t1.inbox/handled/001.msg" "the record must move into handled/"
  assert_absent "$home/state/t1.inbox/001.msg" "the record must leave the inbox"
  for name in ../keep.msg notes.txt 1.msg.bak handled; do
    out=$(channel ack "$home/state/t1.inbox" "$name" 2>&1) && fail "acknowledging '$name' must refuse"
    assert_contains "$out" "is not a record name" "the refusal for '$name' must say why"
  done
  assert_present "$home/state/keep.msg" "a path argument must not move a file outside the inbox"
  out=$(channel ack "$home/state/t1.inbox" 002.msg 2>&1) && fail "acknowledging a missing record must refuse"
  assert_contains "$out" "no unhandled record 002.msg" "the refusal must name the missing record"
  out=$(channel ack "$home/state/t1.inbox" 001.msg extra 2>&1)
  [ $? -eq 2 ] || fail "an extra argument must be a usage error"
  pass "fm-worker-channel ack: moves only a named record from the inbox itself into handled/"
}

test_status_appends_and_honors_the_ledger_and_doorbell_switches
test_inbox_lists_unhandled_records_in_numeric_order
test_ack_moves_only_a_named_record_into_handled
