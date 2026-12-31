#!/bin/bash
# allow-readonly-reads — PreToolUse(Bash): approve genuinely read-only commands
# so a leading `cd` stops stalling agent sessions on a permission prompt.
#
# WHY THIS EXISTS
# Six times on 2026-09-05, sessions stalled on prompts of the form:
#   "grep on 'src/x.ts' after a cd would search a directory that cannot be
#    determined here, and a Read() deny rule is configured"
# The commands were harmless greps every time. The escalation is not about the
# command — it is that a leading `cd` makes later relative paths unresolvable to
# static inspection, so the deny rules cannot be cleared. Two of the six came
# from subagent-authored commands, which no amount of instructing the parent
# session can fix. PreToolUse hooks DO fire inside subagents, so this reaches
# them.
#
# DESIGN: allowlist, not denylist. A command is approved only if EVERY segment
# is a known read-only command in a known form (its options and operands too) AND
# the whole string trips none of the hard rejects. Anything else prints nothing and exits 0, which is explicitly
# "no decision" — the normal permission flow still runs. This hook can only ever
# turn a prompt into an approval; it can never turn an approval into a denial,
# and it never speaks unless it is certain.
#
# THE ONE RULE THAT MUST NOT ROT: an "allow" here outranks the settings.json
# deny rules, so the secret-path rejects below are load-bearing. Never add a
# form below that can write, execute, fetch, or interpret.
#
# Audit trail: every approval is logged. Read it.
set -uo pipefail

LOG="${XDG_STATE_HOME:-$HOME/.local/state}/claude-hooks/allow-readonly-reads.log"
mkdir -p "$(dirname "$LOG")" 2>/dev/null

IN=$(cat)
# A command with a control character other than newline counts as no command.
CMD=$(printf '%s' "$IN" | jq -r '.tool_input.command
  | select(type == "string" and (explode | all(. == 10 or (. >= 32 and . != 127))))' 2>/dev/null)
CWD=$(printf '%s' "$IN" | jq -r '.cwd // empty' 2>/dev/null)
AGENT=$(printf '%s' "$IN" | jq -r '.agent_id // "main"' 2>/dev/null)

[ -n "$CMD" ] || exit 0

decline() { exit 0; }   # silence = no decision, normal permission flow

# ---- hard rejects, checked against the whole command string ----------------
# Anything that could write, execute, fetch, interpret, or reach a secret.
# A background `&` is rejected; `&&` is fine. Kept out of the case below
# because a bare & in a case pattern is a bash syntax error — and a syntax
# error exits 2, which BLOCKS the tool call. This hook must never exit 2.
if printf '%s' "$CMD" | grep -qE '(^|[^&])&([^&]|$)'; then decline; fi

# Secret-path matching is done on a lowercased copy: `grep TOKEN config.json`
# slipped through a case-sensitive check during testing.
LOW=$(printf '%s' "$CMD" | tr '[:upper:]' '[:lower:]')

case "$CMD" in
  *'$('*|*'`'*|*'>'*|*'<'*|*'${'*)                                 decline ;;
esac
secret_name() {
  case "$1" in
    *.env*|*secrets*|*secret*|*.ssh*|*id_rsa*|*.netrc*|*.aws*)     return 0 ;;
    *credential*|*token*|*password*|*passwd*|*keychain*|*apikey*)  return 0 ;;
    *api_key*|*private_key*|*.pem*|*.p12*|*.gpg*|*.age*)           return 0 ;;
  esac
  return 1
}
if secret_name "$LOW"; then decline; fi
# Dangerous FLAGS only. Command names are NOT checked by substring here — the
# known forms below is the real gate, and substring matching on short
# names is actively wrong: `*ln *` matched the flag `-rln `, silently killing
# every recursive grep. Same trap waits in rm/mv/cp/dd inside ordinary words.
case "$CMD" in
  *-exec*|*-execdir*|*-delete*|*-ok\ *)                            decline ;;
  *sed\ -i*|*--in-place*|*sort\ -o*)                               decline ;;
esac

# ---- known good forms ------------------------------------------------------
# The command is read once, character by character, into segments and words.
# The reader knows a small part of the shell's language: plain words, words in
# single or double quotes, and the separators && || ; | and newline. Anything
# else (a variable, a brace, a parenthesis, a backslash outside quotes, a
# comment, a separator or a newline inside quotes) is not known, so: no answer.
#
# Then each segment must match the known forms of its command: its options come
# from a short list, and its operands are counted where one could be written to.
# To add an option, first check that it cannot write, run or fetch on GNU and on
# BSD. A form that is missing here costs one question; a wrong one costs more.
#
# Pure bash 3.2 (tr only lowercases), so there is no GNU/BSD difference to trip on.
LC_ALL=C                                   # bytes, and [a-z] means a-z
NL=$'\n'
[ "${#CMD}" -le 4000 ] || decline

W=(); G=(); N=0                            # words of the segment; G: has a *

# Every word that starts with a dash, wherever it stands, must match $1 whole.
# "-" alone is an operand (stdin). Sets OPS, the number of operands, and OP1,
# the index of the first.
options() {
  local i re="^($1)\$"
  OPS=0; OP1=0
  for ((i = 1; i < N; i++)); do
    case "${W[i]}" in
      -) ;;
      -*) [[ "${W[i]}" =~ $re ]] || decline; continue ;;
    esac
    OPS=$((OPS + 1)); [ "$OP1" -gt 0 ] || OP1=$i
  done
}
no_star() { local i; for ((i = 1; i < N; i++)); do [ "${G[i]}" = 0 ] || decline; done; }

check_segment() {
  local i re low
  [ "$N" -gt 0 ] || return 0
  # The secret names again, now that quotes are gone from the words.
  low=$(printf '%s ' "${W[@]}" | tr '[:upper:]' '[:lower:]')
  if secret_name "$low"; then decline; fi
  case "${W[0]}" in
    true)              [ "$N" = 1 ] || decline ;;
    pwd)               options '-[LP]'; [ "$OPS" = 0 ] || decline ;;
    cd)                no_star; [ "$N" = 2 ] && [ "${W[1]:0:1}" != - ] || decline ;;
    echo)              ;;
    printf)            # no -v, and no conversion but %s: others can set a variable
      options '--'; no_star; [ "$OP1" = 1 ] || decline
      re='^([^%]|%s|%%)*$'; [[ "${W[1]}" =~ $re ]] || decline ;;
    test)              # one question about one file or string
      no_star; [ "$N" = 3 ] || decline
      re='^-[defhLnrswxz]$'; [[ "${W[1]}" =~ $re ]] || decline ;;
    date)              # an operand without + sets the clock
      options '-u'; no_star; [ "$OPS" -le 1 ] || decline
      [ "$OPS" = 0 ] || [ "${W[OP1]:0:1}" = + ] || decline ;;
    ls)                options '-[1aAdFGhilLnopqrRsStTuU]+|--color=never|--all' ;;
    cat)               options '-[AbeEnstTuv]+' ;;
    head)              options '-[qv]|-[nc]?[0-9]+|-[nc]' ;;
    tail)              options '-[qrv]|-[nc]?[+]?[0-9]+|-[nc]' ;;
    wc)                options '-[clmwL]+' ;;
    cut)               options '-[bcf][0-9,-]*|-d.?|-s' ;;
    tr)                options '-[cCdsu]+' ;;
    basename)          options '-[as]' ;;
    dirname)           options '--' ;;
    realpath)          options '-[emPqsL]' ;;
    file)              options '-[bhiIL]+|--brief|--mime|--mime-type|--mime-encoding' ;;
    stat)              options '-[FlLnqrstx]+|-[cf](%[A-Za-z]+)?' ;;
    sort)              options '-[bcdfghiMnrRsuV]+|-[bdfghiMnrRsuV]*k[0-9.,bdfghiMnrRV]*|-t.?' ;;
    uniq)              # a second operand is written to
      options '-[cdiu]+'; no_star; [ "$OPS" -le 1 ] || decline ;;
    grep|egrep|fgrep)
      options '-[EFGPivwxcLlqsonHhbaIrR]*([ABCm][0-9]*|e.*)?|-[0-9]+|--|--(include|exclude|exclude-dir)=.*|--colou?r=never|--(line-number|ignore-case|recursive|count|files-with-matches|fixed-strings|extended-regexp|only-matching|no-messages)' ;;
    rg)
      options '-[FiSsvwxclLnNoHIPUu0]*([ABCm][0-9]*|[gtTe].*)?|--|--(glob|type|type-not|max-count|max-depth|context)=.*|--color=never|--(files|hidden|no-ignore|glob|type|line-number|no-heading|no-filename|ignore-case|fixed-strings|word-regexp|count|files-with-matches|only-matching|multiline|json)' ;;
    find)
      options '-[EHL]|-(name|iname|path|ipath|regex|iregex|type|maxdepth|mindepth|mtime|mmin|size|newer|empty|not|a|and|o|or|prune|print|print0|ls)|-[0-9]+[A-Za-z]?' ;;
    sed)               # one script, and it can only print, drop, stop or replace
      options '-n|-E|-r|-nE|-En|-nr|-rn'; [ "$OPS" -ge 1 ] || decline
      re='^([0-9]+|[$])(,([0-9]+|[$]))?[pdq]$|^/[^/\]*/[pd]$|^s/[^/\]*/[^/\]*/(g|p|gp|[0-9])?$'
      [[ "${W[OP1]}" =~ $re ]] || decline ;;
    jq)                # the filter can read the environment or load a module
      options '-[acCejMnrsS]+|--raw-output|--compact-output|--slurp|--null-input|--sort-keys'
      [ "$OPS" -ge 1 ] && [ "${G[OP1]}" = 0 ] || decline
      for ((i = 1; i < N; i++)); do
        case "${W[i]}" in *env*|*ENV*|*import*|*include*) decline ;; esac
      done ;;
    *)                 decline ;;
  esac
}

word=''; inword=0; quoted=0; star=0; q=''
# A * is known only as DIR/*.ext, where no name it finds can look like an option
# or start with a dot, and in grep's --include=*.ext.
end_word() {
  [ "$inword" = 1 ] || return 0
  if [ "$star" = 1 ]; then
    [ "$quoted" = 0 ] || decline
    local re='^([^*-][^*]*)?/[*][.][A-Za-z0-9]+$|^--(include|exclude)=[*][.][A-Za-z0-9]+$'
    [[ "$word" =~ $re ]] || decline
  fi
  # The command itself is a bare name: no quotes, no folder.
  if [ "$N" = 0 ] && [ "$quoted" = 1 ]; then decline; fi
  W[N]=$word; G[N]=$star; N=$((N + 1))
  word=''; inword=0; quoted=0; star=0
}
end_segment() { end_word; check_segment; W=(); G=(); N=0; }

len=${#CMD}
for ((p = 0; p < len; p++)); do
  c=${CMD:p:1}; next=${CMD:p+1:1}
  if [ -n "$q" ]; then
    case "$c" in "$NL"|'|'|';'|'&') decline ;; esac
    if [ "$c" = "$q" ]; then q=''; continue; fi
    if [ "$q" = '"' ]; then
      case "$c" in
        '$')  [ "$next" = '"' ] || decline ;;           # "end$" is only text
        '\')  case "$next" in '$'|'"'|'\'|'`') decline ;; esac ;;
        '!'|'`') decline ;;
      esac
    fi
    word+=$c; continue
  fi
  case "$c" in
    "'"|'"')           q=$c; inword=1; quoted=1 ;;
    ' ')               end_word ;;
    "$NL"|';'|'|')     end_segment ;;
    '&')               [ "$next" = '&' ] || decline; p=$((p + 1)); end_segment ;;
    '*')               word+=$c; inword=1; star=1 ;;
    '~')               # only ~ or ~/... : the home folder
      [ "$inword" = 0 ] || decline
      case "$next" in ''|/|' '|"$NL"|';'|'|'|'&') ;; *) decline ;; esac
      word+=$c; inword=1 ;;
    =)                 [ "$inword" = 1 ] || decline; word+=$c ;;
    [A-Za-z0-9_./,:@%+-]) word+=$c; inword=1 ;;
    *)                 decline ;;
  esac
done
[ -z "$q" ] || decline
end_segment

# ---- approve ---------------------------------------------------------------
printf '%s %s agent=%s cwd=%s :: %s\n' \
  "$(date -u +%FT%TZ)" ALLOW "$AGENT" "$CWD" "$CMD" >> "$LOG" 2>/dev/null

jq -n --arg r "Read-only command (known commands in known forms, no writes, redirection, substitution, network or secret paths). Approved by allow-readonly-reads so a leading cd does not stall the session." '{
  hookSpecificOutput: {
    hookEventName: "PreToolUse",
    permissionDecision: "allow",
    permissionDecisionReason: $r
  }
}'
