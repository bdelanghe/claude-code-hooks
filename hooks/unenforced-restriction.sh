#!/usr/bin/env bash
# Stop and PostToolUse(Write|Edit|MultiEdit) hook: FLAG a standing restriction that is stated in prose with nothing named that enforces it
# ("the release hold is on", "only Pat may merge", "lift only on her word", "until Pat says"). A restriction that lives only in a hand-over
# note or a final message is invisible to the person it is attributed to, outlives its reason, and spreads between sessions as if it were a
# rule. If something must not happen, a check, a label, an option, a ruleset or a missing capability says so; the prose names it.
#
# WHAT IT READS
#   Stop          the session's final message: `last_assistant_message` when the hook input carries it, else the last assistant text in
#                 `transcript_path`.
#   PostToolUse   the text just written by Write (`content`), Edit (`new_string`) or MultiEdit (every `new_string`), only when the file path
#                 matches one of CLAUDE_HOOK_FILE_GLOBS (colon-separated shell patterns; default: hand-over, state and memory files).
#
# WHAT IT FLAGS: a line that matches a restriction pattern and names no enforcement ON THE SAME LINE (a ruleset, a required check, a
# label or option named in backticks, a capability, a deny or permission rule, "enforced by ..."; a bare mention of a hook or a gate is not one). A line that says the restriction is not
# enforced ("nothing enforces it", "not a blocker") passes: that is the honest form. A blockquote line (`>`) is someone else's words: skipped.
#
# WHAT IT DOES ON A HIT: feedback to the session, never a refusal of work. It answers {"decision":"block","reason":...}, which on PostToolUse
# hands the reason to the model after the write has happened, and on Stop asks the model for one more turn. It never asks twice: at Stop with
# `stop_hook_active` it stays silent, and a line already flagged in this session is not flagged again. Every hit is appended to a log
# (CLAUDE_HOOK_LOG, JSON lines: ts, event, session_id, where, id, line, fed_back) so false positives can be counted.
#
# HONEST LIMITS: a phrase net over text. It catches the habit and puts the rule in front of the session; it enforces nothing, and a rewording
# passes it. The enforcement is the check, option or capability the line should have named. FAILS OPEN on any parse problem (no output,
# exit 0); register it with `2>/dev/null || true`, because a Stop hook that exits 2 keeps the session from stopping. Bash 3.2 safe. Needs jq
# built with regular expressions (Oniguruma), which nixpkgs' jq is.
input=$(cat 2>/dev/null) || exit 0
[ -n "$input" ] || exit 0
field() { printf '%s' "$input" | jq -r "$1 // empty" 2>/dev/null; }

LOG=${CLAUDE_HOOK_LOG:-${HOME:-/tmp}/.local/state/claude-code-hooks/unenforced-restriction.jsonl}
GLOBS=${CLAUDE_HOOK_FILE_GLOBS:-'*/HANDOFF-*:*/STATE-*:*/memory/*.md'}
# The feedback text: CLAUDE_HOOK_RULE (set by the Home Manager module's wrapper from unenforcedRestriction.rule) or this default.
# It must keep the phrase "nothing named that enforces it".
RULE=${CLAUDE_HOOK_RULE:-'A standing restriction is stated with nothing named that enforces it. On the same line, name the check, label, option, ruleset or capability that enforces it. If nothing enforces it, say so: then it is not a blocker. If it was a one-off request about particular items, scope it to those items and end it when its condition is met. This is feedback, not a refusal: nothing was undone.'}

event=$(field .hook_event_name)
sid=$(field .session_id)
case "$event" in
  Stop)
    where="final message"
    text=$(field .last_assistant_message)
    if [ -z "$text" ]; then
      tp=$(field .transcript_path)
      [ -n "$tp" ] && [ -f "$tp" ] || exit 0
      text=$(tail -n 400 "$tp" 2>/dev/null | jq -rRs '
        [ split("\n")[] | (fromjson? // empty) | select(.type == "assistant") | .message.content
          | if type == "array" then [ .[] | select(.type == "text") | .text ] | join("\n") elif type == "string" then . else "" end
          | select(length > 0) ] | last // empty' 2>/dev/null)
    fi
    ;;
  PostToolUse)
    case "$(field .tool_name)" in Write|Edit|MultiEdit) ;; *) exit 0;; esac
    where=$(field .tool_input.file_path)
    [ -n "$where" ] || exit 0
    hit=0
    IFS_SAVE=$IFS; IFS=:
    set -f
    # shellcheck disable=SC2086
    set -- $GLOBS
    set +f
    IFS=$IFS_SAVE
    for g in "$@"; do
      [ -n "$g" ] || continue
      # shellcheck disable=SC2254
      case "$where" in $g) hit=1; break;; esac
    done
    [ "$hit" = 1 ] || exit 0
    text=$(printf '%s' "$input" | jq -r '.tool_input | (.content // .new_string // ([.edits[]?.new_string] | join("\n")) // empty)' 2>/dev/null)
    ;;
  *) exit 0;;
esac
[ -n "$text" ] || exit 0

# Lines already flagged in this session (by text), so one sentence is raised once.
seen='[]'
if [ -n "$sid" ] && [ -f "$LOG" ]; then
  seen=$(tail -n 2000 "$LOG" 2>/dev/null | jq -cRs --arg s "$sid" '[ split("\n")[] | (fromjson? // empty) | select(.session_id == $s) | .line ] | .[-60:]' 2>/dev/null) || seen='[]'
  [ -n "$seen" ] || seen='[]'
fi

# The net. Each pattern: an id for the log and a regular expression (Oniguruma). Names are a capitalised word, matched case-sensitively, so
# "only then can" is not a hit. `enforced` is what a line must name to pass. NO APOSTROPHE may appear inside this single-quoted jq program
# (an apostrophe in the text is matched with `.`): one would end the shell string, and a syntax error exits 2.
hits=$(printf '%s' "$text" | jq -cRs --argjson seen "$seen" '
  def patterns: [
    { id: "hold-is-on",      re: "(?i)\\b(hold|freeze|pause)\\b[^.\\n]{0,24}\\b(is|stays|remains)\\b( still| now)? (on|in place|in effect|active)\\b(?! (the|a|an|my|our|his|her|their|this|that|top|behalf|(mon|tues|wednes|thurs|fri|satur|sun)day|january|february|march|april|may|june|july|august|september|october|november|december|[0-9])\\b)" },
    { id: "on-hold",         re: "(?i)\\b(is|are|stays?|remains?) on hold\\b" },
    { id: "only-name-may",   re: "\\b[Oo]nly [A-Z][a-z]+ (may|can|is allowed to) (merge|deploy|release|sign|approve|ship|push|lift|restart|land|publish|decide|unblock|revert|close|stop|start|send)\\b" },
    { id: "only-by-name",    re: "\\b[Oo]nly (by|on|with|after) [A-Z][a-z]+.s\\b" },
    { id: "lift-only-on",    re: "(?i)\\b(lift(ed|s)? only (on|by|when|after|with)|(do not|don.t|never) lift (the |this |that )?(hold|freeze|pause|block|ban|restriction))\\b" },
    { id: "until-name-says", re: "\\buntil [A-Z][a-z]+ (says|lifts|approves|agrees|gives)\\b" }
  ];
  def enforced: test("(?i)enforced by|ruleset|required (status )?check|status check|\\bCI check|\\bcheck `|\\blabel `|` label\\b|\\boption `|\\boption [a-z0-9_-]+\\.[a-z0-9_.-]+|capabilit|deny rule|permission rule|\\bhook (denies|blocks|refuses)|branch protection|codeowners|not a blocker|nothing enforces|not enforced|no enforcement|enforces nothing");
  [ split("\n")[]
    | gsub("^\\s+|\\s+$"; "")
    | select(length > 0 and (startswith(">") | not))
    | . as $line
    | (first(patterns[] | select(. as $p | $line | test($p.re)) | .id) // null) as $id
    | select($id != null and ($line | enforced | not))
    | { id: $id, line: $line[0:300] }
    | select(.line as $l | $seen | index($l) | not)
  ] | unique_by(.line) | .[0:5]' 2>/dev/null) || exit 0
[ -n "$hits" ] && [ "$hits" != "[]" ] || exit 0

fed=true
[ "$event" = Stop ] && [ "$(field .stop_hook_active)" = true ] && fed=false

ts=${CLAUDE_HOOK_NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}
( umask 077
  mkdir -p "${LOG%/*}" 2>/dev/null
  printf '%s' "$hits" | jq -c --arg ts "$ts" --arg ev "$event" --arg s "$sid" --arg w "$where" --argjson fed "$fed" \
    '.[] | { ts: $ts, event: $ev, session_id: $s, where: $w, id: .id, line: .line, fed_back: $fed }' >>"$LOG" 2>/dev/null
) 2>/dev/null || true

[ "$fed" = true ] || exit 0
printf '%s' "$hits" | jq -c --arg r "$RULE" --arg w "$where" \
  '{ decision: "block", reason: ("In the " + (if $w == "final message" then $w else "text written to " + $w end) + ": " + $r + "\n" + ([ .[] | "- [" + .id + "] " + .line ] | join("\n"))) }' 2>/dev/null
exit 0
