# claude-code-hooks

Claude Code `PreToolUse(Bash)` hooks as pinned binaries, with a Home Manager module.

| binary | does |
|---|---|
| `claude-hook-allow-readonly-reads` | approves plain read-only commands (a short list of commands, each in known forms; no answer to anything else; never denies), so a leading `cd` does not stall a session on a prompt |
| `claude-hook-auto-background-bash` | rewrites a short list of known-slow commands to `run_in_background` |
| `claude-hook-no-bypass-macos-blocks` | denies `codesign --force`/`-s`, `xattr -d/-c`, `spctl --add/--master-disable`, and ad hoc installs of agent CLIs |
| `claude-hook-no-adhoc-notifications` | denies an agent's own `osascript display notification`, `terminal-notifier`, `alerter` |
| `claude-hook-unenforced-restriction` | `Stop` and `PostToolUse(Write\|Edit\|MultiEdit)`, opt-in: feeds back (never refuses) a standing restriction stated in prose with nothing named that enforces it ("the hold is on", "only Pat may", "lift only on"), in the final message and in hand-over, state and memory files; logs every hit to `~/.local/state/claude-code-hooks/unenforced-restriction.jsonl` |

Every hook fails open (no output, exit 0) on a parse problem; register each with `2>/dev/null || true`, because a hook
that exits 2 blocks the tool call. The deny guards are regexes over the command string: they stop an honest agent
reaching for the wrong tool, not a determined one (see the scripts' HONEST LIMITS).

```nix
inputs.claude-code-hooks = { url = "github:bdelanghe/claude-code-hooks"; inputs.nixpkgs.follows = "nixpkgs"; inputs.home-manager.follows = "home-manager"; };
# modules = [ claude-code-hooks.homeManagerModules.default ];
programs.claudeCodeHooks = {
  enable = true;
  # register the two deny guards additively in these files at each switch (never created, never overwritten)
  settingsFiles = [ "${config.home.homeDirectory}/.claude/settings.json" ];
  noBypass.rule = "Never bypass a macOS block: ...";        # optional: your own denial text
  noAttribution.enable = true;                               # optional: includeCoAuthoredBy = false, attribution.{commit,pr} = ""
  unenforcedRestriction = {                                  # optional: installs the binary and registers Stop + PostToolUse in settingsFiles
    enable = true;
    fileGlobs = [ "*/HANDOFF-*" "*/STATE-*" "*/memory/*.md" ]; # optional: which written files are read (these are the defaults)
  };
};
```

The two other hooks are registered by hand in `settings.json`, e.g.
`{"matcher":"Bash","hooks":[{"type":"command","command":"claude-hook-allow-readonly-reads 2>/dev/null || true"}]}`.

## Checks

`nix flake check`: the module under Home Manager and the goldens of the read-only approvals (any system), and on macOS the goldens + mutation tests of the two deny guards.
