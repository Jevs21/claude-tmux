#!/usr/bin/env bash
# claude-tmux-hook.sh — Claude Code hook that exposes session state via tmux.
#
# Usage: Configured in ~/.claude/settings.json as a hook command.
# Receives the target state as $1 (busy, waiting, idle, name, or reset).
# The hooks config maps Claude Code events to these states.

set -euo pipefail

STATE="${1:-}"

# Claude Code pipes a JSON payload on every event; `name` reads it, the rest
# just need stdin drained to avoid a broken pipe.
PAYLOAD=$(cat)

# Exit early if not in tmux or no state provided
if [ -z "${TMUX:-}" ] || [ -z "${STATE}" ]; then
    exit 0
fi

WINDOW_TARGET=$(tmux display-message -t "$TMUX_PANE" -p '#{session_name}:#{window_index}' 2>/dev/null) || exit 0

# Print the last value of a flat JSON string field read from stdin. Not a
# general parser — the fields it reads are flat and unescaped.
json_field() {
    sed -n "s/.*\"$1\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" | tail -n 1
}

# Print stdin as a tmux-safe slug of at most three dash-separated words.
slugify() {
    tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9' '-' | tr -s '-' \
        | sed -e 's/^-//' -e 's/-$//' | cut -d'-' -f1-3
}

# Print a window name derived from, in order of preference: the session title
# Claude Code generates, the branch's ticket id, the branch, the directory.
derive_name() {
    local transcript title cwd branch ticket

    transcript=$(printf '%s' "$PAYLOAD" | json_field transcript_path)
    if [ -n "$transcript" ] && [ -r "$transcript" ]; then
        title=$(grep '"type":"ai-title"' "$transcript" | json_field aiTitle) || title=""
        if [ -n "$title" ]; then
            printf '%s' "$title" | slugify
            return 0
        fi
    fi

    cwd=$(printf '%s' "$PAYLOAD" | json_field cwd)
    [ -n "$cwd" ] || cwd=$PWD

    branch=$(git -C "$cwd" branch --show-current 2>/dev/null) || branch=""
    case "$branch" in
        "" | main | master | develop) ;;
        *)
            ticket=$(printf '%s' "$branch" | grep -oE '[A-Za-z]+-[0-9]+' | head -n 1) || ticket=""
            printf '%s' "${ticket:-${branch#*/}}" | slugify
            return 0
            ;;
    esac

    basename "$cwd" | slugify
}

# Set @claude-name on the window, renaming the window itself when
# @claude-autoname is on. A window renamed by hand is left alone from then on.
apply_name() {
    local desired current actual
    desired=$(derive_name)
    current=$(tmux show-options -w -t "$WINDOW_TARGET" -qv @claude-name)
    if [ -z "$desired" ] || [ "$desired" = "$current" ]; then
        return 0
    fi

    if [ "$(tmux display-message -t "$TMUX_PANE" -p '#{@claude-autoname}')" = "on" ]; then
        actual=$(tmux display-message -t "$TMUX_PANE" -p '#{window_name}')
        if [ -n "$current" ] && [ "$actual" != "$current" ]; then
            return 0
        fi
        if [ -z "$current" ]; then
            tmux set-window-option -t "$WINDOW_TARGET" @claude-name-prev "$actual"
        fi
        tmux rename-window -t "$WINDOW_TARGET" "$desired"
    fi

    tmux set-window-option -t "$WINDOW_TARGET" @claude-name "$desired"
}

# Unset @claude-name and restore the window name stashed before the rename,
# unless the window has since been renamed by hand.
clear_name() {
    local prev current actual
    prev=$(tmux show-options -w -t "$WINDOW_TARGET" -qv @claude-name-prev)
    current=$(tmux show-options -w -t "$WINDOW_TARGET" -qv @claude-name)
    actual=$(tmux display-message -t "$TMUX_PANE" -p '#{window_name}')
    if [ -n "$prev" ]; then
        if [ "$actual" = "$current" ]; then
            tmux rename-window -t "$WINDOW_TARGET" "$prev"
        fi
        tmux set-window-option -t "$WINDOW_TARGET" -u @claude-name-prev
    fi
    tmux set-window-option -t "$WINDOW_TARGET" -u @claude-name
}

case "${STATE}" in
    name)
        apply_name 2>/dev/null || true
        ;;
    reset)
        tmux set-window-option -t "${WINDOW_TARGET}" -u @claude-state 2>/dev/null || true
        clear_name 2>/dev/null || true
        ;;
    *)
        tmux set-window-option -t "${WINDOW_TARGET}" @claude-state "${STATE}" 2>/dev/null || true
        ;;
esac
