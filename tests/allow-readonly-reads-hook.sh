#!/usr/bin/env bash
# Goldens for hooks/allow-readonly-reads.sh (PreToolUse(Bash): approve plain reads, say nothing about anything else).
# READS must be approved; ASKS must get no answer (no output, exit 0), so the normal question comes. No command listed
# here is ever run: each is only handed to the hook as text. Every name in them is made up.
# NOT covered: a real Claude Code session. Run: bash tests/allow-readonly-reads-hook.sh. Needs jq.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; HOOK="$HERE/../hooks/allow-readonly-reads.sh"
command -v jq >/dev/null 2>&1 || { echo "FAIL: jq is required"; exit 1; }
T=$(mktemp -d "${TMPDIR:-/tmp}/readonly.XXXXXX") || exit 1; trap 'rm -rf "$T"' EXIT
export XDG_STATE_HOME="$T/state"
fail=0; ok() { if [ "$2" = 1 ]; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }
run() { OUT=$(jq -cn --arg c "$1" '{tool_name:"Bash",cwd:"/w",tool_input:{command:$c}}' | bash "$HOOK" 2>"$T/err"); RC=$?; }
approved() { [ "$RC" = 0 ] && printf '%s' "$OUT" | jq -e '.hookSpecificOutput.permissionDecision == "allow"' >/dev/null 2>&1; }
silent() { [ "$RC" = 0 ] && [ -z "$OUT" ] && [ ! -s "$T/err" ]; }

READS=(
  'ls'
  'ls -la src'
  'pwd'
  'cd /w/app && grep -rn foo src/x.ts'
  'cd /w/app && grep -rln "foo bar" src | head -20'
  "cd /w/app; grep -n 'a.*b\$' src/x.ts"
  'cd ~/app && cat README.md'
  $'cd /w/app\ngrep -n foo x.ts\nls -l'
  "grep -rn --include='*.ts' foo src"
  'grep -rn --include=*.ts --exclude-dir=dist foo src'
  'grep -n -A3 -B 2 foo x.ts'
  'grep -E "^foo\.bar$" x.txt'
  'grep -c foo src/*.ts'
  'egrep -i foo x.txt'
  'rg -n foo src'
  "rg -n -g '*.ts' -t ts foo"
  'rg --files src | wc -l'
  "sed -n '1,40p' x.ts"
  "sed -n 12p x.ts"
  "sed -n '5,\$p' x.ts"
  "sed 's/foo/bar/g' x.ts"
  "sed -n '/foo/p' x.ts"
  'cat -n x.ts | head -n 5'
  'head -c 100 x.ts'
  'tail -n +5 x.ts'
  'tail -20 x.log'
  'wc -l src/*.ts'
  'sort -u x.txt'
  'sort -t, -k2,2n x.csv | uniq -c | sort -rn'
  'uniq x.txt'
  "cut -d: -f1 x.txt"
  "cut -d ' ' -f 2-3 x.txt"
  "cat x.txt | tr -d '\\n'"
  'echo "== part one" && cat x.txt'
  "printf '%s\\n' foo"
  "find . -name '*.ts' -type f"
  "find src -maxdepth 2 -name '*.ts' -not -path './dist/*' -mtime -7"
  "jq -r '.name' x.json"
  'jq . x.json'
  'file x.bin'
  'file -b --mime-type x.bin'
  'stat x.ts'
  "stat -c '%s' x.ts"
  'basename /w/app/x.ts'
  'dirname /w/app/x.ts'
  'realpath x.ts'
  'test -f x.ts && echo yes'
  'true'
  'date'
  'date -u +%Y-%m-%d'
)

ASKS=(
  # settings before a command, and a command given by its folder
  'A=1 ls'
  'LANG=C sort x.txt'
  'A=1'
  '/usr/bin/grep foo x.txt'
  './ls'
  '../bin/cat x.txt'
  '~/bin/cat x.txt'
  '"ls" -l'
  # options and operands that write
  'sed -n -i.bak 1p x.txt'
  'sed -Ei s/a/b/ x.txt'
  "sed -n 'w y.txt' x.txt"
  "sed -n '1w y.txt' x.txt"
  "sed 's/a/b/w y.txt' x.txt"
  'sed -f x.sed x.txt'
  'sort x.txt -o y.txt'
  'sort -uo y.txt x.txt'
  'sort -oy.txt x.txt'
  'sort --output=y.txt x.txt'
  'sort --outp y.txt x.txt'
  "sort '-o' y.txt x.txt"
  'sort -T /w x.txt'
  'uniq x.txt y.txt'
  'uniq -c x.txt y.txt'
  'uniq src/*.txt'
  'find . -fprint y.txt'
  'find . -fprintf y.txt x'
  'find . -fls y.txt'
  'file -C -m x'
  # options that start another program
  "sed '1e date' x.txt"
  "sed 's/a/b/e' x.txt"
  'rg --pre cat foo'
  'rg --pre=cat foo'
  'rg --hostname-bin cat foo'
  'rg -z foo'
  'rg --search-zip foo'
  'sort --compress-program=cat x.txt'
  "find . -ok cat x"
  "find . '-exe''c' cat x"
  # commands that change the shell or the machine
  'printf -v A x'
  "printf '%n' A"
  "printf '%d' A=1"
  'test A=1 -eq 1'
  'date -s 2020-01-01'
  'date 010100002020'
  # words the shell would change before the command sees them
  'cat $A'
  'cat "$A"'
  "cat \$'x.txt'"
  'cat x{1,2}.txt'
  'cat x\ y.txt'
  'sort *'
  'sort *.txt'
  'cat x?.txt'
  'cat [xy].txt'
  'ls *(x)'
  'cat =x'
  'cat ~other/x.txt'
  'ls (x)'
  'ls !x'
  'ls # x'
  # quotes that do not close on their own line or hide a separator
  "cat 'x"
  'cat "x'
  $'cat \'x\ny\''
  $'cat x\\\ny'
  "grep 'a|cat b' x.txt"
  "grep 'a;cat b' x.txt"
  'grep "a && cat b" x.txt'
  $'ls\rx'
  $'ls\tx'
  # a guarded name put together from pieces
  "cat .e'n'v"
  'cat x/.ss"h"/y'
  'jq -n env'
  'jq -n "\$ENV"'
  "jq -n '\$ENV.A'"
  'cat .*/x.txt'
  # refused before, refused still
  'touch x'
  $'ls\ntouch x'
  'ls && touch x'
  'ls | touch x'
  'ls & touch x'
  'ls > x'
  'cat < x'
  'cat $(ls)'
  'cat `ls`'
  'cat ${A}'
  'sed -i s/a/b/ x.txt'
  'sort -o y.txt x.txt'
  'find . -delete'
  'find . -exec cat x'
  'cat .env'
)

for c in "${READS[@]}"; do run "$c"; approved && r=1 || r=0; ok "approved: ${c//$'\n'/ [newline] }" "$r"; done
for c in "${ASKS[@]}"; do run "$c"; silent && r=1 || r=0; ok "no answer: ${c//$'\n'/ [newline] }" "$r"; done

run "ls $(printf '%05000d' 0)"; silent && r=1 || r=0; ok "no answer: a very long command" "$r"

# Input it cannot use: no answer.
raw() { OUT=$(printf '%s' "$1" | bash "$HOOK" 2>"$T/err"); RC=$?; }
for i in '' 'not json' '{}' '{"tool_input":{"command":""}}' '{"tool_input":{"command":["ls"]}}' '{"tool_input":{"command":"ls \u0000x"}}'; do
  raw "$i"; silent && r=1 || r=0; ok "no answer to input: $i" "$r"
done

# Every approval, and nothing else, is in the log.
LOG="$XDG_STATE_HOME/claude-hooks/allow-readonly-reads.log"
n=$(grep -c ' ALLOW agent=main cwd=/w :: ' "$LOG"); [ "$n" = "${#READS[@]}" ] && r=1 || r=0
ok "log has one entry for each approval ($n of ${#READS[@]})" "$r"

[ "$fail" = 0 ] && echo "all passed"
exit "$fail"
