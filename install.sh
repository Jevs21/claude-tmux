#!/usr/bin/env bash
# install.sh — interactive installer for claude-tmux.
#
# Adds the claude-tmux hooks to your Claude Code settings and sources a tmux
# preset from your tmux config. Both steps show a diff and ask before writing,
# both back up the file they touch, and both are safe to re-run: if everything
# is already in place, nothing is written.

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK_SCRIPT="${REPO_DIR}/claude-tmux-hook.sh"
BEGIN_MARKER="# >>> claude-tmux >>>"
END_MARKER="# <<< claude-tmux <<<"
PRESETS=(colors label full)

SETTINGS_PATH="${HOME}/.claude/settings.json"
TMUX_CONF=""
PRESET=""
ASSUME_YES=0
DRY_RUN=0
WORK_DIR=""
RELOAD=1
INTERRUPT_BINDING=1

usage() {
    cat <<'USAGE'
Usage: ./install.sh [options]

  --preset <colors|label|full>  tmux preset to source (default: ask, else colors)
  --no-interrupt-binding        skip the Ctrl-C interrupt workaround
  --settings <path>             Claude Code settings file
                                (default: ~/.claude/settings.json)
  --tmux-conf <path>            tmux config file (default: autodetected)
  --yes, -y                     accept every change without asking
  --dry-run                     show the diffs, write nothing
  --no-reload                   do not source the tmux config afterwards
  --help, -h                    this message
USAGE
}

log() { printf '%s\n' "$*"; }
err() { printf 'error: %s\n' "$*" >&2; }

die() {
    err "$*"
    exit 1
}

parse_args() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --preset)
                [ $# -ge 2 ] || die "--preset needs a value"
                PRESET="$2"
                shift 2
                ;;
            --no-interrupt-binding)
                INTERRUPT_BINDING=0
                shift
                ;;
            --settings)
                [ $# -ge 2 ] || die "--settings needs a value"
                SETTINGS_PATH="$2"
                shift 2
                ;;
            --tmux-conf)
                [ $# -ge 2 ] || die "--tmux-conf needs a value"
                TMUX_CONF="$2"
                shift 2
                ;;
            --yes | -y)
                ASSUME_YES=1
                shift
                ;;
            --dry-run)
                DRY_RUN=1
                shift
                ;;
            --no-reload)
                RELOAD=0
                shift
                ;;
            --help | -h)
                usage
                exit 0
                ;;
            *)
                usage >&2
                die "unknown option: $1"
                ;;
        esac
    done
}

preflight() {
    command -v python3 >/dev/null 2>&1 || die "python3 is required (used to edit settings.json safely)"
    command -v tmux >/dev/null 2>&1 || die "tmux is required"
    [ -f "$HOOK_SCRIPT" ] || die "hook script not found: $HOOK_SCRIPT"
    [ -x "$HOOK_SCRIPT" ] || die "hook script is not executable: chmod +x $HOOK_SCRIPT"

    if [ -n "$PRESET" ]; then
        local known
        for known in "${PRESETS[@]}"; do
            [ "$PRESET" = "$known" ] && return 0
        done
        die "unknown preset: ${PRESET} (choose one of: ${PRESETS[*]})"
    fi
}

# Asks a yes/no question. --yes answers everything; without a terminal there is
# nobody to ask, so the run stops rather than guessing.
confirm() {
    local prompt="$1" reply
    if [ "$ASSUME_YES" -eq 1 ]; then
        return 0
    fi
    if [ ! -t 0 ]; then
        die "nothing to read answers from; re-run with --yes to accept changes unattended"
    fi
    read -r -p "${prompt} [y/N] " reply
    case "$reply" in
        [yY] | [yY][eE][sS]) return 0 ;;
        *) return 1 ;;
    esac
}

backup_file() {
    local path="$1" backup
    backup="${path}.bak-$(date +%Y%m%d%H%M%S)"
    cp "$path" "$backup"
    log "  backed up to ${backup}"
}

# Merges the claude-tmux hooks into the settings file. Writes the merged JSON
# to $2 and prints a diff. Exit 0: changes to apply. 10: already correct.
merge_settings() {
    python3 - "$SETTINGS_PATH" "$HOOK_SCRIPT" "$1" <<'PY'
import difflib
import json
import os
import sys

settings_path, hook_script, out_path = sys.argv[1:4]

MARKER = "claude-tmux-hook.sh"
EVENTS = [
    ("SessionStart", "idle"),
    ("SessionEnd", "reset"),
    ("UserPromptSubmit", "busy"),
    ("Stop", "idle"),
    ("PreToolUse", "busy"),
    ("PostToolUse", "busy"),
    ("PostToolUseFailure", "busy"),
    ("PermissionRequest", "waiting"),
]
NOTIFICATIONS = [
    ("idle_prompt", "idle"),
    ("permission_prompt", "waiting"),
    ("elicitation_dialog", "waiting"),
]


def fail(message):
    sys.stderr.write("error: %s\n" % message)
    raise SystemExit(2)


def entry(state, matcher=None):
    hooks = [{"type": "command", "command": "%s %s" % (hook_script, state)}]
    if matcher is None:
        return {"hooks": hooks}
    return {"matcher": matcher, "hooks": hooks}


def without_ours(entries, event):
    if not isinstance(entries, list):
        fail('hooks.%s is not a list; fix %s by hand' % (event, settings_path))
    kept = []
    for item in entries:
        commands = []
        if isinstance(item, dict) and isinstance(item.get("hooks"), list):
            commands = [h.get("command", "") for h in item["hooks"] if isinstance(h, dict)]
        if any(MARKER in command for command in commands):
            continue
        kept.append(item)
    return kept


if os.path.exists(settings_path):
    current_text = open(settings_path, encoding="utf-8").read()
else:
    current_text = ""

if current_text.strip() == "":
    current = {}
else:
    try:
        current = json.loads(current_text)
    except ValueError as exc:
        fail("%s is not valid JSON (%s); fix or move it, then re-run" % (settings_path, exc))
    if not isinstance(current, dict):
        fail("%s does not hold a JSON object" % settings_path)

merged = json.loads(json.dumps(current))
hooks = merged.setdefault("hooks", {})
if not isinstance(hooks, dict):
    fail('"hooks" in %s is not an object; fix it by hand' % settings_path)

for event, state in EVENTS:
    hooks[event] = without_ours(hooks.get(event, []), event) + [entry(state)]

hooks["Notification"] = without_ours(hooks.get("Notification", []), "Notification") + [
    entry(state, matcher=matcher) for matcher, state in NOTIFICATIONS
]

if merged == current:
    raise SystemExit(10)

merged_text = json.dumps(merged, indent=2) + "\n"
with open(out_path, "w", encoding="utf-8") as handle:
    handle.write(merged_text)

diff = difflib.unified_diff(
    current_text.splitlines(keepends=True) or ["(no file)\n"],
    merged_text.splitlines(keepends=True),
    fromfile=settings_path,
    tofile="%s (new)" % settings_path,
)
sys.stdout.writelines(diff)
PY
}

install_hooks() {
    local merged status
    merged="${WORK_DIR}/settings.json"

    log "Claude Code hooks → ${SETTINGS_PATH}"
    set +e
    merge_settings "$merged"
    status=$?
    set -e

    case "$status" in
        10)
            log "  hooks already configured, nothing to do"
            return 0
            ;;
        0) ;;
        *) exit "$status" ;;
    esac

    if [ "$DRY_RUN" -eq 1 ]; then
        log "  dry run, not writing"
        return 0
    fi

    confirm "  apply these changes to ${SETTINGS_PATH}?" || {
        log "  skipped"
        return 0
    }

    mkdir -p "$(dirname "$SETTINGS_PATH")"
    if [ -f "$SETTINGS_PATH" ]; then
        backup_file "$SETTINGS_PATH"
    fi
    cat "$merged" > "$SETTINGS_PATH"
    log "  hooks installed"
}

detect_tmux_conf() {
    local xdg="${XDG_CONFIG_HOME:-${HOME}/.config}"
    if [ -f "${xdg}/tmux/tmux.conf" ]; then
        printf '%s\n' "${xdg}/tmux/tmux.conf"
    else
        printf '%s\n' "${HOME}/.tmux.conf"
    fi
}

choose_preset() {
    if [ -n "$PRESET" ]; then
        return 0
    fi
    if [ "$ASSUME_YES" -eq 1 ] || [ ! -t 0 ]; then
        PRESET="colors"
        return 0
    fi

    local reply
    log "Which tmux preset should the tab display use?"
    log "  1) colors — per-state background color (default, theme-agnostic)"
    log "  2) label  — appends [busy] to the tab name, no color changes"
    log "  3) full   — full status bar, owns status-left/right and tab styling"
    read -r -p "  choice [1] " reply
    case "$reply" in
        "" | 1) PRESET="colors" ;;
        2) PRESET="label" ;;
        3) PRESET="full" ;;
        *) die "not one of 1, 2 or 3: ${reply}" ;;
    esac
}

tmux_block() {
    printf '%s\n' "$BEGIN_MARKER"
    printf 'source-file %s\n' "${REPO_DIR}/tmux/${PRESET}.conf"
    if [ "$INTERRUPT_BINDING" -eq 1 ]; then
        printf 'source-file %s\n' "${REPO_DIR}/tmux/interrupt.conf"
    fi
    printf '%s\n' "$END_MARKER"
}

install_tmux_conf() {
    local without_block candidate current
    without_block="${WORK_DIR}/tmux-stripped.conf"
    candidate="${WORK_DIR}/tmux-candidate.conf"
    current="$TMUX_CONF"
    [ -f "$TMUX_CONF" ] || current="/dev/null"

    log "tmux config → ${TMUX_CONF}"

    if [ -f "$TMUX_CONF" ]; then
        awk -v begin="$BEGIN_MARKER" -v end="$END_MARKER" '
            $0 == begin { skip = 1 }
            !skip       { print }
            $0 == end   { skip = 0 }
        ' "$TMUX_CONF" > "$without_block"
    else
        : > "$without_block"
    fi

    cat "$without_block" > "$candidate"
    # Keep exactly one blank line between their config and our block.
    if [ -s "$candidate" ]; then
        printf '\n' >> "$candidate"
    fi
    tmux_block >> "$candidate"

    if [ -f "$TMUX_CONF" ] && diff -q "$TMUX_CONF" "$candidate" >/dev/null 2>&1; then
        log "  tmux config already configured, nothing to do"
        return 0
    fi

    diff -u "$current" "$candidate" --label "$TMUX_CONF" --label "$TMUX_CONF (new)" || true

    if [ "$DRY_RUN" -eq 1 ]; then
        log "  dry run, not writing"
        return 0
    fi

    confirm "  apply these changes to ${TMUX_CONF}?" || {
        log "  skipped"
        return 0
    }

    mkdir -p "$(dirname "$TMUX_CONF")"
    if [ -f "$TMUX_CONF" ]; then
        backup_file "$TMUX_CONF"
    fi
    cat "$candidate" > "$TMUX_CONF"
    log "  preset '${PRESET}' sourced from ${TMUX_CONF}"
}

reload_tmux() {
    if [ "$RELOAD" -eq 0 ] || [ "$DRY_RUN" -eq 1 ]; then
        return 0
    fi
    if ! tmux list-sessions >/dev/null 2>&1; then
        log "no tmux server running; the config loads with your next tmux session"
        return 0
    fi
    if tmux source-file "$TMUX_CONF" 2>/dev/null; then
        log "reloaded ${TMUX_CONF}"
    else
        log "could not reload automatically; run: tmux source-file ${TMUX_CONF}"
    fi
}

main() {
    parse_args "$@"
    preflight
    WORK_DIR="$(mktemp -d)"
    trap 'rm -rf "$WORK_DIR"' EXIT
    [ -n "$TMUX_CONF" ] || TMUX_CONF="$(detect_tmux_conf)"

    install_hooks
    choose_preset
    install_tmux_conf
    reload_tmux

    log ""
    log "Done. Restart or /exit any running Claude Code session to pick up the hooks."
}

main "$@"
