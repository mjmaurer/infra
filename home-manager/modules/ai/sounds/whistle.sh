#!/usr/bin/env bash
# Plays the notification whistle (Claude Code hooks, Codex `notify`).
# macOS has afplay; on Linux use a PipeWire/PulseAudio player if there is one. With no player
# or no audio session (a server, an SSH session, a sandbox) it does nothing, and it always
# succeeds so that a missing sound never shows up as a failed hook.
sound="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/short_whistle.mp3"

for player in afplay pw-play paplay; do
  if command -v "$player" > /dev/null 2>&1; then
    "$player" "$sound" > /dev/null 2>&1
    break
  fi
done
exit 0
