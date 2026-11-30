# claude-tmux

A bash hook script that exposes Claude Code session state to tmux via a window option.

## Tech Stack

- Bash
- tmux — `@claude-state` window option

## Project Structure

```
claude-tmux-hook.sh   # Hook script — the entire product
install.sh            # Interactive installer (hooks + tmux config)
tmux/                 # tmux presets sourced by the installer
  colors.conf         #   per-state background color (default)
  label.conf          #   [busy] text label
  full.conf           #   full status bar
  interrupt.conf      #   Ctrl-C workaround, see README Known Issues
tests/install.bats    # bats-core suite for install.sh
.github/workflows/    # CI: shellcheck, preset validation, bats
README.md             # Installation and usage docs
LICENSE               # MIT license
```

## Architecture

`claude-tmux-hook.sh` is configured as a Claude Code hook. It receives the target state as `$1` (`busy`, `waiting`, `idle`, or `reset`), drains stdin (Claude Code pipes a JSON payload regardless), and sets or unsets a `@claude-state` tmux window option. The event-to-state mapping is handled in the `~/.claude/settings.json` hooks config, not in the script itself.

### `@claude-state` User Option

The hook sets `@claude-state` on the current tmux window. Users reference `#{@claude-state}` in their `tmux.conf` format strings to build whatever visual treatment they prefer (background colors, text indicators, icons, etc.). On `reset`, the option is unset and the tab reverts to its default appearance.

### States

| State     | Meaning                              |
|-----------|--------------------------------------|
| `busy`    | Claude is working (tools, thinking)  |
| `waiting` | Permission or input needed           |
| `idle`    | Ready for your next prompt           |
| `reset`   | Unsets `@claude-state` (session end) |

## Commands

- `bash -n claude-tmux-hook.sh install.sh` — Syntax check the scripts
- `shellcheck --severity=style claude-tmux-hook.sh install.sh` — Lint
- `bats tests/` — Run the installer test suite
- `./install.sh --dry-run` — Show what the installer would change, writing nothing

## Installer notes

`install.sh` edits `~/.claude/settings.json` through `python3` (merge, diff, write), replacing only
entries whose command contains `claude-tmux-hook.sh` and leaving every other hook alone. The tmux
side appends a `# >>> claude-tmux >>>` marker block of `source-file` lines, so re-runs rewrite the
block in place instead of duplicating it.

Tests must stay hermetic: always pass `--settings`, `--tmux-conf` and `--no-reload` so a run can
never touch the real `~/.claude` or source a preset into a live tmux server.
