#!/usr/bin/env bash
# Copies the luna Claude Code plugin into the app bundle, laid out as a
# marketplace, so Settings can install it with no network and no GitHub access.
# Runs as a build phase; Xcode sets SRCROOT (apple/) and the bundle paths. The
# mod and its marketplace file live in tools/plugins/luna/, one level up.
set -euo pipefail

DEST="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/ClaudePlugin"
REPO="$SRCROOT/.."
SRC="$REPO/tools/plugins/luna"

rm -rf "$DEST"
mkdir -p "$DEST/.claude-plugin" "$DEST/plugin/luna/.claude-plugin" "$DEST/plugin/luna/hooks"
cp "$SRC/marketplace.json" "$DEST/.claude-plugin/"
cp "$SRC/.claude-plugin/plugin.json" "$DEST/plugin/luna/.claude-plugin/"
cp "$SRC/hooks/hooks.json" "$SRC/hooks/register.js" "$DEST/plugin/luna/hooks/"
cp "$SRC/README.md" "$DEST/plugin/luna/"
cp -R "$SRC/skills" "$DEST/plugin/luna/"

# Codex in a terminal (Labs: Session tools): the hook bridge Settings → Mod
# copies to Application Support and names in ~/.codex/hooks.json.
CODEX_DEST="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/CodexHook"
rm -rf "$CODEX_DEST"
mkdir -p "$CODEX_DEST"
cp "$SRC/codex/luna-codex-hook.js" "$CODEX_DEST/"
