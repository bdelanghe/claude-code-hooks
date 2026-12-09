#!/bin/bash
# register-event-hook.sh <settings.json>...: add one command hook under hooks.<HOOK_EVENT> in each Claude settings file, ONLY IF no entry of
# that event already names the command (by its basename). The same contract as register-no-bypass-hook.sh, for any event:
#   - a file that does not exist is NOT created; a symlink, a non-regular file, or something that is not a JSON object is left byte for byte (a note on stderr);
#   - existing hooks of every event and every other key are preserved; the entry is appended once (idempotent);
#   - written through a temp file next to the target and an atomic rename; the file mode is kept.
# Env: HOOK_EVENT (required: Stop, PostToolUse, PreToolUse, SubagentStop, ...; letters only), HOOK_CMD (required, ABSOLUTE path; registered single-quoted, so a space in it is safe, with
# `2>/dev/null || true`, because a hook that exits 2 blocks: at Stop it keeps the session from stopping), HOOK_MATCHER (optional: the tool
# matcher, e.g. "Write|Edit|MultiEdit"; events without tools, such as Stop, take none), JQ (default jq).
# Always exits 0 (a switch must not fail on a settings file).
set -u
JQ=${JQ:-jq}
ME=register-event-hook
EVENT=${HOOK_EVENT:-}
CMD=${HOOK_CMD:-}
MATCHER=${HOOK_MATCHER:-}
case "$EVENT" in ''|*[!A-Za-z]*) echo "$ME: HOOK_EVENT is missing or not a plain event name ($EVENT); nothing written" >&2; exit 0;; esac
case "$CMD" in /*) ;; *) echo "$ME: the command path is not absolute ($CMD); nothing written" >&2; exit 0;; esac
NAME=${CMD##*/}
ENTRY=$("$JQ" -cn --arg c "$CMD" --arg m "$MATCHER" \
  '(if $m == "" then {} else {matcher: $m} end) + {hooks: [{type: "command", command: (($c | @sh) + " 2>/dev/null || true")}]}' 2>/dev/null) || { echo "$ME: jq not usable; nothing written" >&2; exit 0; }
for f in "$@"; do
  if [ -L "$f" ]; then echo "$ME: $f is a symlink; left alone" >&2; continue; fi
  [ -e "$f" ] || continue
  if [ ! -f "$f" ]; then echo "$ME: $f is not a regular file; left alone" >&2; continue; fi
  if ! "$JQ" -e 'type == "object"' "$f" >/dev/null 2>&1; then echo "$ME: $f is not a JSON object; left alone" >&2; continue; fi
  if "$JQ" -e --arg n "$NAME" --arg ev "$EVENT" '[(.hooks[$ev] // [])[]? | .hooks[]? | .command // ""] | any(contains($n))' "$f" >/dev/null 2>&1; then continue; fi
  mode=$(/usr/bin/stat -f %Lp "$f" 2>/dev/null || stat -c %a "$f" 2>/dev/null)
  tmp=$(mktemp "$f.XXXXXX") || { echo "$ME: no temp file next to $f; left alone" >&2; continue; }
  if "$JQ" --argjson e "$ENTRY" --arg ev "$EVENT" '.hooks = ((.hooks // {}) | .[$ev] = ((.[$ev] // []) + [$e]))' "$f" >"$tmp" 2>/dev/null && [ -s "$tmp" ]; then
    [ -z "$mode" ] || chmod "$mode" "$tmp" 2>/dev/null
    mv -f "$tmp" "$f"
  else
    rm -f "$tmp"; echo "$ME: could not merge into $f; left alone" >&2
  fi
done
exit 0
