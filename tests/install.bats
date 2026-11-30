#!/usr/bin/env bats
#
# Hermetic tests for install.sh. Every invocation passes --settings and
# --tmux-conf so the suite never touches the real ~/.claude or tmux config,
# and --no-reload so it never sources anything into a live tmux server.

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
    INSTALL="$REPO_ROOT/install.sh"
    SETTINGS="$BATS_TEST_TMPDIR/settings.json"
    TMUX_CONF="$BATS_TEST_TMPDIR/tmux.conf"
    printf 'set -g mouse on\n' > "$TMUX_CONF"
}

run_install() {
    run "$INSTALL" --yes --no-reload \
        --settings "$SETTINGS" --tmux-conf "$TMUX_CONF" "$@"
}

# Prints one "<event> <state>" line per claude-tmux hook command in the file.
hook_pairs() {
    python3 - "$SETTINGS" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
for event, entries in data.get("hooks", {}).items():
    for entry in entries:
        for hook in entry.get("hooks", []):
            command = hook.get("command", "")
            if "claude-tmux-hook.sh" in command:
                print(event, command.rsplit(" ", 1)[-1])
PY
}

backup_count() {
    find "$BATS_TEST_TMPDIR" -name 'settings.json.bak-*' | wc -l | tr -d ' '
}

@test "creates settings.json when it does not exist" {
    run_install
    [ "$status" -eq 0 ]
    [ -f "$SETTINGS" ]
    python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$SETTINGS"
}

@test "configures every event with the absolute hook path" {
    run_install
    [ "$status" -eq 0 ]
    run hook_pairs
    [[ "$output" == *"SessionStart idle"* ]]
    [[ "$output" == *"SessionEnd reset"* ]]
    [[ "$output" == *"UserPromptSubmit busy"* ]]
    [[ "$output" == *"Stop idle"* ]]
    [[ "$output" == *"PreToolUse busy"* ]]
    [[ "$output" == *"PostToolUse busy"* ]]
    [[ "$output" == *"PostToolUseFailure busy"* ]]
    [[ "$output" == *"PermissionRequest waiting"* ]]
    [ "$(hook_pairs | grep -c '^Notification ')" -eq 3 ]
    grep -q "$REPO_ROOT/claude-tmux-hook.sh" "$SETTINGS"
}

@test "keeps the three Notification matchers" {
    run_install
    run python3 - "$SETTINGS" <<'PY'
import json, sys
hooks = json.load(open(sys.argv[1]))["hooks"]["Notification"]
print(sorted(e.get("matcher") for e in hooks if "claude-tmux-hook.sh" in e["hooks"][0]["command"]))
PY
    [[ "$output" == *"elicitation_dialog"* ]]
    [[ "$output" == *"idle_prompt"* ]]
    [[ "$output" == *"permission_prompt"* ]]
}

@test "preserves unrelated settings and unrelated hooks" {
    cat > "$SETTINGS" <<'JSON'
{
  "effortLevel": "xhigh",
  "hooks": {
    "PreToolUse": [
      { "hooks": [{ "type": "command", "command": "/usr/local/bin/audit.sh" }] }
    ],
    "SubagentStop": [
      { "hooks": [{ "type": "command", "command": "/usr/local/bin/notify.sh" }] }
    ]
  }
}
JSON
    run_install
    [ "$status" -eq 0 ]
    grep -q '"effortLevel"' "$SETTINGS"
    grep -q '/usr/local/bin/audit.sh' "$SETTINGS"
    grep -q '/usr/local/bin/notify.sh' "$SETTINGS"
    [ "$(hook_pairs | grep -c '^PreToolUse busy')" -eq 1 ]
}

@test "does nothing when the hooks are already correct" {
    printf '{}\n' > "$SETTINGS"
    run_install
    [ "$status" -eq 0 ]
    [ "$(backup_count)" -eq 1 ]
    run_install
    [ "$status" -eq 0 ]
    [[ "$output" == *"already configured"* ]]
    [ "$(backup_count)" -eq 1 ]
}

@test "replaces a claude-tmux hook that points at a stale path" {
    cat > "$SETTINGS" <<'JSON'
{
  "hooks": {
    "Stop": [
      { "hooks": [{ "type": "command", "command": "/old/path/claude-tmux-hook.sh idle" }] }
    ]
  }
}
JSON
    run_install
    [ "$status" -eq 0 ]
    ! grep -q '/old/path/claude-tmux-hook.sh' "$SETTINGS"
    [ "$(hook_pairs | grep -c '^Stop idle')" -eq 1 ]
}

@test "refuses to touch malformed settings.json" {
    printf '{ "hooks": not json\n' > "$SETTINGS"
    local before
    before="$(cat "$SETTINGS")"
    run_install
    [ "$status" -ne 0 ]
    [ "$before" = "$(cat "$SETTINGS")" ]
    [ "$(backup_count)" -eq 0 ]
}

@test "backs up settings.json before changing it" {
    printf '{"effortLevel": "high"}\n' > "$SETTINGS"
    run_install
    [ "$status" -eq 0 ]
    [ "$(backup_count)" -eq 1 ]
    run cat "$BATS_TEST_TMPDIR"/settings.json.bak-*
    [[ "$output" == *'"effortLevel": "high"'* ]]
    [[ "$output" != *"claude-tmux-hook.sh"* ]]
}

@test "adds the tmux block once, however often it runs" {
    run_install
    [ "$status" -eq 0 ]
    run_install
    [ "$status" -eq 0 ]
    [ "$(grep -c '# >>> claude-tmux >>>' "$TMUX_CONF")" -eq 1 ]
    [ "$(grep -c '# <<< claude-tmux <<<' "$TMUX_CONF")" -eq 1 ]
    grep -q "source-file $REPO_ROOT/tmux/colors.conf" "$TMUX_CONF"
    grep -q "source-file $REPO_ROOT/tmux/interrupt.conf" "$TMUX_CONF"
    grep -q 'set -g mouse on' "$TMUX_CONF"
}

@test "--preset picks the preset to source" {
    run_install --preset label
    [ "$status" -eq 0 ]
    grep -q "source-file $REPO_ROOT/tmux/label.conf" "$TMUX_CONF"
    ! grep -q 'colors.conf' "$TMUX_CONF"
}

@test "--preset rejects an unknown name" {
    run_install --preset neon
    [ "$status" -ne 0 ]
    [[ "$output" == *"neon"* ]]
}

@test "--no-interrupt-binding leaves the interrupt preset out" {
    run_install --no-interrupt-binding
    [ "$status" -eq 0 ]
    grep -q 'colors.conf' "$TMUX_CONF"
    ! grep -q 'interrupt.conf' "$TMUX_CONF"
}

@test "--dry-run writes nothing" {
    printf '{}\n' > "$SETTINGS"
    run_install --dry-run
    [ "$status" -eq 0 ]
    [ "$(cat "$SETTINGS")" = "{}" ]
    [ "$(cat "$TMUX_CONF")" = "set -g mouse on" ]
    [ "$(backup_count)" -eq 0 ]
}

@test "refuses to run unattended without --yes" {
    run "$INSTALL" --no-reload --settings "$SETTINGS" --tmux-conf "$TMUX_CONF" < /dev/null
    [ "$status" -ne 0 ]
    [[ "$output" == *"--yes"* ]]
    [ ! -f "$SETTINGS" ]
}
