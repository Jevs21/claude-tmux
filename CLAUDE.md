# claude-tmux

A bash hook script that exposes Claude Code session state to tmux via a window option.

## Tech Stack

- Bash
- tmux — `@claude-state` window option

## Project Structure

```
claude-tmux-hook.sh   # Hook script — the entire product
README.md             # Installation and usage docs
LICENSE               # MIT license
```

## Architecture

`claude-tmux-hook.sh` is configured as a Claude Code hook. It receives the target state as `$1` (`busy`, `waiting`, `idle`, `name`, or `reset`), reads the JSON payload Claude Code pipes on stdin, and sets or unsets `@claude-state` and `@claude-name` tmux window options. The event-to-state mapping is handled in the `~/.claude/settings.json` hooks config, not in the script itself.

### `@claude-state` User Option

The hook sets `@claude-state` on the current tmux window. Users reference `#{@claude-state}` in their `tmux.conf` format strings to build whatever visual treatment they prefer (background colors, text indicators, icons, etc.). On `reset`, the option is unset and the tab reverts to its default appearance.

### `@claude-name` User Option

`name` derives a short slug for the window, preferring the session title Claude Code writes to the
transcript as `ai-title`, then the branch's ticket id, then the branch, then the directory basename.
It sets `@claude-name`; with `@claude-autoname on` it also renames the window, stashing the previous
name in `@claude-name-prev` so `reset` can restore it. A window renamed by hand is left alone.

### States

| State     | Meaning                              |
|-----------|--------------------------------------|
| `busy`    | Claude is working (tools, thinking)  |
| `waiting` | Permission or input needed           |
| `idle`    | Ready for your next prompt           |
| `name`    | Sets `@claude-name` from the session |
| `reset`   | Unsets both options (session end)    |

## Commands

- `bash -n claude-tmux-hook.sh` — Syntax check the hook script
