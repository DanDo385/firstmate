#!/usr/bin/env bash
# fm-harness-permission-lib.sh - per-harness worker permission modes.
#
# config/<harness>-permission-mode (optional, local, gitignored) selects how
# bin/fm-spawn.sh launches that harness's workers: crewmates, scouts, and
# relaunches. Absent, or the token `bypass`, keeps the historical unrestricted
# launch so an unconfigured home is unchanged. docs/configuration.md "Worker
# permission modes" owns the meaning and eligibility of each mode; this header
# owns the tokens and mechanics.
#
#   harness   tokens                 non-bypass launch
#   agy       bypass|sandbox         --mode auto --sandbox plus --add-dir grants
#                                    for the task's Firstmate channels and Git data
#   opencode  bypass|ask|worker      ask: a permission map that asks for shell,
#                                    network and outside-directory use;
#                                    worker: fm_opencode_worker_permission below
#   omp       bypass|ask             --approval-mode always-ask-cached
#
# OpenCode `worker` is the unattended mode. Its map denies every action first
# and then allows only the worker loop, so no rule ever resolves to "ask" and
# nothing parks the worker waiting for a person: reads, searches, skills and
# edits; outside the worktree only this home's state/, the task's data/<id>
# and the code root's .agents/skills; and a shell allow list of local Git,
# the task's exact status, ledger, doorbell and inbox commands, read-only
# listing, and common test and build runners. Every other action, MCP and
# plugin tools, subagents, web access, questions to the user and any other
# shell command is refused back to the model. OpenCode evaluates each command
# of a compound shell line separately (substitutions included) and the last
# matching rule wins, so the trailing deny patterns close known arbitrary-
# execution or arbitrary-write flags on otherwise allowed commands. The allow
# list is a scope guard, not containment: a permitted test or build runner
# executes code the worker can edit, and OpenCode has no OS sandbox.
# Single quotes in the map are written as \u0027 so the JSON can ride the
# launch line's single-quoted OPENCODE_CONFIG_CONTENT unchanged.
#
# Muse has no mode here: its sandbox cannot grant the task's Firstmate channels
# or Git data outside the worktree, and with the sandbox off its approval judge
# passes destructive commands, so docs/configuration.md marks it ineligible
# for supervised dispatch rather than offering a mode that only looks safe.
#
# The file holds one token, optionally followed by a newline. Any other
# content, an unreadable or non-regular file, or a dangling symlink refuses the
# launch before any mutation; Firstmate never falls back to bypass on a bad
# file.
#
# fm_harness_permission_mode <config-dir> <harness>
#   Prints the selected token (bypass when the file is absent); exits 1 naming
#   the problem on stderr.
# fm_opencode_worker_permission <state-dir> <task-data-dir> <skills-dir> <worktree> <code-root> <task-id>
#   Prints the compact `worker` permission object; exits 1 when a granted
#   directory does not resolve.
# fm_opencode_worker_tools
#   Prints the OpenCode tool names the `worker` map leaves available, one per
#   line. OpenCode drops every other tool, MCP and plugin tools included, from
#   the model's tool list in that mode, which is how bin/fm-exclude-tools-lib.sh
#   honors config/crew-exclude-tools for it.

fm_harness_permission_tokens() {  # <harness>
  case "$1" in
    agy) printf 'bypass sandbox' ;;
    opencode) printf 'bypass ask worker' ;;
    omp) printf 'bypass ask' ;;
    *) return 1 ;;
  esac
}

fm_opencode_worker_tools() {
  printf '%s\n' read glob grep list skill edit write patch shell bash
}

_fm_perm_sq() {  # <string> -> the string single-quoted the way fm-brief.sh quotes paths
  printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}

_fm_perm_json_array() {  # <item>... -> one JSON array of strings
  if [ "$#" -eq 0 ]; then
    printf '[]'
    return 0
  fi
  printf '%s\0' "$@" | jq -cRs 'split("\u0000")[:-1]'
}

fm_opencode_worker_permission() {  # <state-dir> <task-data-dir> <skills-dir> <worktree> <code-root> <task-id>
  local state=$1 data=$2 skills=$3 wt=$4 root=$5 id=$6 d real q_wt q_status q_inbox q_ledger q_bell p map
  local -a ext=() allow=() deny=()
  local -a git_sub=(status 'status *' diff 'diff *' log 'log *' show 'show *' 'add *' 'commit *'
    'rev-parse *' 'branch --show-current' 'checkout -b *' 'switch -c *' 'restore *' 'rm *' 'mv *'
    'rebase *' 'merge-base *' ls-files 'ls-files *' 'cat-file *' 'blame *' 'grep *')
  for d in "$state" "$data" "$skills"; do
    real=$(cd "$d" 2>/dev/null && pwd -P) || return 1
    ext+=("$d/*")
    [ "$real" = "$d" ] || ext+=("$real/*")
  done
  q_wt=$(_fm_perm_sq "$wt")
  q_status=$(_fm_perm_sq "$state/$id.status")
  q_inbox=$(_fm_perm_sq "$state/$id.inbox")
  q_ledger=$(_fm_perm_sq "$root/bin/fm-fleet-ledger.sh")
  q_bell=$(_fm_perm_sq "$root/bin/fm-watch-doorbell.sh")
  for p in "${git_sub[@]}"; do
    allow+=("git $p" "git -C $wt $p" "git -C $q_wt $p")
  done
  allow+=(
    "echo * >> $q_status" "$q_ledger appended *" "$q_bell *" true
    "find $q_inbox -maxdepth 1 -name '*.msg'" "find $q_inbox -maxdepth 1 -name '*.msg' 2>/dev/null"
    'sort -V' "mv $q_inbox/* $q_inbox/handled/"
    date 'date *' pwd ls 'ls *' 'bash -n *'
    'bash tests/*' 'bash ./tests/*' "bash $wt/tests/*" "bash '$wt/tests/*" "bash $q_wt/tests/*"
    bin/fm-lint.sh 'bin/fm-lint.sh *' 'bash bin/fm-lint.sh' 'bash bin/fm-lint.sh *'
    'make test' 'make test *' 'make check' 'make check *' 'npm test' 'npm test *' 'npm run test*'
    'npm run lint*' 'npm run build*' 'pnpm test*' 'yarn test*' 'bun test*' 'go test *' 'go vet *'
    'go build *' 'cargo test*' 'cargo check*' 'cargo build*' 'cargo clippy*' 'pytest*'
    'python3 -m pytest*' 'uv run pytest*'
  )
  deny=('git *--output*' 'git *--exec*' 'git rebase *-x*' 'find *-exec*' 'find *-delete*'
    'find *-ok*' 'find *-fprint*' 'find *-fls*')
  map=$(jq -cn --argjson ext "$(_fm_perm_json_array "${ext[@]}")" \
    --argjson allow "$(_fm_perm_json_array "${allow[@]}")" \
    --argjson deny "$(_fm_perm_json_array "${deny[@]}")" '
    def rules($v): map({(.): $v}) | add // {};
    {"*": "deny",
     "read": {"*": "allow", "*.env": "deny", "*.env.*": "deny", "*.env.example": "allow"},
     "glob": "allow", "grep": "allow", "list": "allow", "skill": "allow", "edit": "allow",
     "external_directory": ({"*": "deny"} + ($ext | rules("allow"))),
     "bash": ({"*": "deny"} + ($allow | rules("allow")) + ($deny | rules("deny")))}') || return 1
  printf '%s\n' "${map//\'/\\u0027}"
}

fm_harness_permission_mode() {  # <config-dir> <harness>
  local dir=$1 harness=$2 file tokens mode t
  tokens=$(fm_harness_permission_tokens "$harness") || {
    printf 'bypass\n'
    return 0
  }
  file="$dir/$harness-permission-mode"
  if [ ! -e "$file" ] && [ ! -L "$file" ]; then
    printf 'bypass\n'
    return 0
  fi
  if [ ! -f "$file" ] || [ ! -r "$file" ]; then
    echo "error: config/$harness-permission-mode must be a readable regular file holding one of: $tokens" >&2
    return 1
  fi
  if ! mode=$(perl -0777 -pe 's/\A\s+|\s+\z//g' <"$file"); then
    echo "error: could not read config/$harness-permission-mode" >&2
    return 1
  fi
  for t in $tokens; do
    if [ "$mode" = "$t" ]; then
      printf '%s\n' "$mode"
      return 0
    fi
  done
  echo "error: config/$harness-permission-mode holds '$mode'; accepted values are: $tokens (bypass is the default when the file is absent)" >&2
  return 1
}
