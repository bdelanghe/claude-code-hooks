#!/usr/bin/env bash
# Goldens + mutation test for hooks/unenforced-restriction.sh (Stop and PostToolUse(Write|Edit|MultiEdit): flag a standing restriction stated
# in prose with nothing named that enforces it) and for hooks/register-event-hook.sh (the additive registrar for any hook event).
# Passing text prints NOTHING and exits 0; flagged text prints {"decision":"block","reason":...} citing the rule and the line, exits 0, and
# appends one log line per hit. MUTATION: with the only-name-may pattern disabled in a copy, its goldens must stop being flagged.
# NOT covered: a real Claude Code session; rewordings (the script says it is a phrase net). Run: bash tests/unenforced-restriction-hook.sh. Needs jq.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; HOOK="$HERE/../hooks/unenforced-restriction.sh"; REG="$HERE/../hooks/register-event-hook.sh"
command -v jq >/dev/null 2>&1 || { echo "FAIL: jq is required"; exit 1; }
fail=0; ok() { if [ "$2" = 1 ]; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }
T=$(mktemp -d "${TMPDIR:-/tmp}/unenf.XXXXXX") || exit 1; trap 'rm -rf "$T"' EXIT
export CLAUDE_HOOK_LOG="$T/log.jsonl" CLAUDE_HOOK_NOW=2026-01-01T00:00:00Z
unset CLAUDE_HOOK_RULE CLAUDE_HOOK_FILE_GLOBS
n=0
# stop <hook> <text>: a fresh session id each time, so the per-session dedupe does not hide a golden
stop() { n=$((n+1)); OUT=$(jq -cn --arg m "$2" --arg s "s$n" '{hook_event_name:"Stop",session_id:$s,last_assistant_message:$m}' | bash "$1" 2>/dev/null); RC=$?; }
flagged() { [ "$RC" = 0 ] && printf '%s' "$OUT" | jq -e --arg id "$1" '.decision == "block" and (.reason | contains("nothing named that enforces it")) and (.reason | contains("[" + $id + "]"))' >/dev/null 2>&1; }
silent() { [ "$RC" = 0 ] && [ -z "$OUT" ]; }

PASS=(
  'All good, merged.'
  'only then can we go'
  'The hold is on the list of things to remove.'
  'Only Pat may merge these: the ruleset requires the ci-definition check.'
  'The release pause is on: the option release.pause is set, with a reason and an expiry.'
  'Merges are on hold: the `held` label blocks the required check.'
  '> Only Pat may merge'
  'There is no hold. Nothing enforces it, so it is not a blocker.'
  'I will hold the door until the build is on main.'
  'Hold on, the build is still running.'
  'Only Linux can run this test.'
  'Only Python may be needed here.'
  'The code freeze is on Friday.'
  'Do not lift the lid.'
  'Never lift state into the parent component.'
  'The lock is held until the job ends.'
)
FLAG=(
  'hold-is-on:The release hold is ON.'
  'hold-is-on:The freeze stays in place.'
  'hold-is-on:The merge hold remains in effect for now.'
  'only-name-may:Only Pat may merge PRs touching the workflows.'
  'only-name-may:only Pat can restart the router'
  'only-by-name:Merges only by Pat'"'"'s admin merge.'
  'lift-only-on:Lift only on her word.'
  'lift-only-on:Don'"'"'t lift the pause.'
  'until-name-says:Do not release until Pat says so.'
  'on-hold:The release is on hold.'
  'only-name-may:The gate is on the door, and only Pat may merge.'
  'only-name-may:Only Pat can merge, see the hook docs.'
)
for c in "${PASS[@]}"; do stop "$HOOK" "$c"; ok "passes: $c" "$(silent && echo 1 || echo 0)"; done
for e in "${FLAG[@]}"; do id=${e%%:*}; c=${e#*:}; stop "$HOOK" "$c"; ok "flagged [$id]: $c" "$(flagged "$id" && echo 1 || echo 0)"; done

# mutation: disable the only-name-may pattern; its goldens must stop being flagged
sed 's/\[Oo\]nly \[A-Z\]\[a-z\]+ (may|can|is allowed to) /DISABLED_PATTERN_NEVER_MATCHES /' "$HOOK" >"$T/mut.sh"
ok "mutation: the copy differs from the hook" "$(cmp -s "$HOOK" "$T/mut.sh" && echo 0 || echo 1)"
bit=1; for e in "${FLAG[@]}"; do [ "${e%%:*}" = only-name-may ] || continue; stop "$T/mut.sh" "${e#*:}"; silent || bit=0; done
ok "mutation: with only-name-may disabled, its goldens are not flagged (the goldens bite)" "$bit"

# the log: one JSON line per hit, with the fields the header promises
ok "log: every line is {ts,event,session_id,where,id,line,fed_back}" "$( jq -es 'length > 0 and all(.[]; (keys == ["event","fed_back","id","line","session_id","ts","where"]) and .ts == "2026-01-01T00:00:00Z" and .event == "Stop" and .where == "final message" and .fed_back == true)' "$CLAUDE_HOOK_LOG" >/dev/null 2>&1 && echo 1 || echo 0 )"
ok "log: not readable by group or other" "$( ls -l "$CLAUDE_HOOK_LOG" | grep -q '^-rw-------' && echo 1 || echo 0 )"

# never twice: the same line in the same session is fed back once; at Stop with stop_hook_active nothing is fed back, the hit is still logged
one() { OUT=$(jq -cn --arg m "$2" --arg s "$1" --argjson a "${3:-false}" '{hook_event_name:"Stop",session_id:$s,last_assistant_message:$m,stop_hook_active:$a}' | bash "$HOOK" 2>/dev/null); RC=$?; }
one dup 'Only Pat may deploy.'; first=$(flagged only-name-may && echo 1 || echo 0)
one dup 'Only Pat may deploy.'; ok "same line, same session: flagged once, then silent" "$( [ "$first" = 1 ] && silent && echo 1 || echo 0 )"
one other 'Only Pat may deploy.'; ok "same line, another session: flagged" "$(flagged only-name-may && echo 1 || echo 0)"
one active 'Only Pat may ship.' true
ok "stop_hook_active: silent, and logged with fed_back false" "$( silent && jq -es 'any(.[]; .session_id == "active" and .fed_back == false)' "$CLAUDE_HOOK_LOG" >/dev/null 2>&1 && echo 1 || echo 0 )"

# at most five lines per message
many=$(for i in 1 2 3 4 5 6 7 8; do echo "Only Pat may merge thing $i."; done)
one many "$many"; ok "at most five hits are fed back" "$( [ "$(printf '%s' "$OUT" | jq -r '.reason' | grep -c '^- \[')" = 5 ] && echo 1 || echo 0 )"

# Stop without last_assistant_message: the last assistant text of the transcript is read
jq -cn '{type:"user",message:{content:"hi"}}' >"$T/t.jsonl"
jq -cn '{type:"assistant",message:{content:[{type:"text",text:"Earlier: only Pat may merge."}]}}' >>"$T/t.jsonl"
jq -cn '{type:"assistant",message:{content:[{type:"tool_use",name:"Bash",input:{}}]}}' >>"$T/t.jsonl"
jq -cn '{type:"assistant",message:{content:[{type:"text",text:"Done. The deploy freeze is in effect."}]}}' >>"$T/t.jsonl"
OUT=$(jq -cn --arg p "$T/t.jsonl" '{hook_event_name:"Stop",session_id:"tr",transcript_path:$p}' | bash "$HOOK" 2>/dev/null); RC=$?
ok "transcript fallback: the LAST assistant text is read, not an earlier one" "$( flagged hold-is-on && ! printf '%s' "$OUT" | grep -q 'only Pat' && echo 1 || echo 0 )"
OUT=$(jq -cn '{hook_event_name:"Stop",session_id:"nt",transcript_path:"/nonexistent/t.jsonl"}' | bash "$HOOK" 2>/dev/null); RC=$?
ok "no message and no transcript: silent" "$(silent && echo 1 || echo 0)"

# PostToolUse: only Write, Edit, MultiEdit, and only files that match a glob
post() { n=$((n+1)); OUT=$(jq -cn --arg t "$1" --arg f "$2" --argjson i "$3" --arg s "p$n" '{hook_event_name:"PostToolUse",session_id:$s,tool_name:$t,tool_input:($i + {file_path:$f})}' | bash "$HOOK" 2>/dev/null); RC=$?; }
W='{"content":"# State\nOnly Pat may merge.\n"}'
post Write /x/decisions/HANDOFF-a.md "$W"; ok "Write of a HANDOFF file: flagged, and the reason names the file" "$( flagged only-name-may && printf '%s' "$OUT" | jq -e '.reason | contains("text written to /x/decisions/HANDOFF-a.md")' >/dev/null && echo 1 || echo 0 )"
post Write /x/decisions/STATE-a.md "$W"; ok "Write of a STATE file: flagged" "$(flagged only-name-may && echo 1 || echo 0)"
post Write /x/memory/rule.md "$W"; ok "Write of a memory file: flagged" "$(flagged only-name-may && echo 1 || echo 0)"
post Write /x/src/README.md "$W"; ok "Write of another file: silent" "$(silent && echo 1 || echo 0)"
post Edit /x/HANDOFF-b.md '{"old_string":"a","new_string":"The hold is on."}'; ok "Edit: new_string is read" "$(flagged hold-is-on && echo 1 || echo 0)"
post Edit /x/HANDOFF-b.md '{"old_string":"Only Pat may merge.","new_string":"Merged."}'; ok "Edit: old_string is not read" "$(silent && echo 1 || echo 0)"
post MultiEdit /x/HANDOFF-c.md '{"edits":[{"old_string":"a","new_string":"fine"},{"old_string":"b","new_string":"Lift only on her word."}]}'; ok "MultiEdit: every new_string is read" "$(flagged lift-only-on && echo 1 || echo 0)"
post Bash /x/HANDOFF-d.md "$W"; ok "another tool: silent" "$(silent && echo 1 || echo 0)"
n=$((n+1)); OUT=$(jq -cn --arg s "g$n" --argjson i "$W" '{hook_event_name:"PostToolUse",session_id:$s,tool_name:"Write",tool_input:($i + {file_path:"/x/notes/a.txt"})}' | CLAUDE_HOOK_FILE_GLOBS='*/notes/*.txt:*/NOTE-*' bash "$HOOK" 2>/dev/null); RC=$?
ok "CLAUDE_HOOK_FILE_GLOBS: a custom pattern matches" "$(flagged only-name-may && echo 1 || echo 0)"
n=$((n+1)); OUT=$(jq -cn --arg s "g$n" --argjson i "$W" '{hook_event_name:"PostToolUse",session_id:$s,tool_name:"Write",tool_input:($i + {file_path:"/x/HANDOFF-a.md"})}' | CLAUDE_HOOK_FILE_GLOBS='*/notes/*.txt:*/NOTE-*' bash "$HOOK" 2>/dev/null); RC=$?
ok "CLAUDE_HOOK_FILE_GLOBS: the defaults no longer apply" "$(silent && echo 1 || echo 0)"
n=$((n+1)); OUT=$(jq -cn --arg s "g$n" --argjson i "$W" '{hook_event_name:"PostToolUse",session_id:$s,tool_name:"Write",tool_input:($i + {file_path:"/x/src/README.md"})}' | (cd "$T" && CLAUDE_HOOK_FILE_GLOBS='*' bash "$HOOK" 2>/dev/null)); RC=$?
ok "a glob is matched against the path, not expanded against the working directory" "$(flagged only-name-may && echo 1 || echo 0)"

# the rule text can be replaced
OUT=$(jq -cn '{hook_event_name:"Stop",session_id:"rule",last_assistant_message:"Only Pat may merge."}' | CLAUDE_HOOK_RULE='House rule: nothing named that enforces it.' bash "$HOOK" 2>/dev/null); RC=$?
ok "CLAUDE_HOOK_RULE replaces the feedback text" "$( printf '%s' "$OUT" | jq -e '.reason | contains("House rule")' >/dev/null 2>&1 && echo 1 || echo 0 )"

# fail open
OUT=$(printf 'not json' | bash "$HOOK" 2>/dev/null); RC=$?; ok "invalid input: no output, exit 0" "$(silent && echo 1 || echo 0)"
OUT=$(printf '' | bash "$HOOK" 2>/dev/null); RC=$?; ok "empty input: no output, exit 0" "$(silent && echo 1 || echo 0)"
OUT=$(printf '{"hook_event_name":"PreToolUse","tool_input":{"command":"Only Pat may merge."}}' | bash "$HOOK" 2>/dev/null); RC=$?; ok "another event: no output, exit 0" "$(silent && echo 1 || echo 0)"
OUT=$(jq -cn '{hook_event_name:"Stop",session_id:"ro",last_assistant_message:"Only Pat may merge."}' | CLAUDE_HOOK_LOG=/nonexistent-root-dir/x/log.jsonl bash "$HOOK" 2>/dev/null); RC=$?
ok "an unwritable log does not stop the feedback" "$(flagged only-name-may && echo 1 || echo 0)"
ok "the hook parses (a syntax error would exit 2 and block)" "$(bash -n "$HOOK" 2>/dev/null && echo 1 || echo 0)"

# the registrar: any event, optional matcher, additive, once
printf '%s\n' '{"model":"x","hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"/h/bin/other 2>/dev/null || true"}]}],"Stop":[{"hooks":[{"type":"command","command":"/h/bin/mine"}]}]}}' >"$T/s.json"
chmod 600 "$T/s.json"
C=/h/.nix-profile/bin/claude-hook-unenforced-restriction
for i in 1 2; do
  HOOK_EVENT=Stop HOOK_CMD=$C bash "$REG" "$T/s.json" "$T/absent.json"
  HOOK_EVENT=PostToolUse HOOK_MATCHER='Write|Edit|MultiEdit' HOOK_CMD=$C bash "$REG" "$T/s.json"
done
ok "registered once under Stop (no matcher), existing Stop hook kept" "$( jq -e --arg c "'$C' 2>/dev/null || true" '(.hooks.Stop | length) == 2 and .hooks.Stop[0].hooks[0].command == "/h/bin/mine" and .hooks.Stop[1] == {hooks:[{type:"command",command:$c}]}' "$T/s.json" >/dev/null && echo 1 || echo 0 )"
ok "registered once under PostToolUse with the matcher" "$( jq -e --arg c "'$C' 2>/dev/null || true" '.hooks.PostToolUse == [{matcher:"Write|Edit|MultiEdit",hooks:[{type:"command",command:$c}]}]' "$T/s.json" >/dev/null && echo 1 || echo 0 )"
ok "other events and keys are untouched; the mode is kept; a missing file is not created" "$( jq -e '.model == "x" and (.hooks.PreToolUse | length) == 1' "$T/s.json" >/dev/null && [ ! -e "$T/absent.json" ] && ls -l "$T/s.json" | grep -q '^-rw-------' && echo 1 || echo 0 )"
cp "$T/s.json" "$T/before.json"
HOOK_EVENT=Stop HOOK_CMD=relative/cmd bash "$REG" "$T/s.json" 2>/dev/null
HOOK_EVENT='Stop"]' HOOK_CMD=$C-2 bash "$REG" "$T/s.json" 2>/dev/null
HOOK_CMD=$C-3 bash "$REG" "$T/s.json" 2>/dev/null
ok "a relative command, a strange event name or no event: nothing written" "$(cmp -s "$T/s.json" "$T/before.json" && echo 1 || echo 0)"
printf 'not json' >"$T/bad.json"; ln -s "$T/s.json" "$T/link.json"
HOOK_EVENT=SubagentStop HOOK_CMD=$C bash "$REG" "$T/bad.json" "$T/link.json" 2>/dev/null; rc=$?
ok "not JSON and a symlink are left byte for byte; exit 0" "$( [ "$rc" = 0 ] && [ "$(cat "$T/bad.json")" = 'not json' ] && cmp -s "$T/s.json" "$T/before.json" && echo 1 || echo 0 )"

[ "$fail" = 0 ] && echo "all ok" || { echo "FAILURES"; exit 1; }
