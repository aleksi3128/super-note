#!/bin/zsh
# Arrête et retire « Super Note Deployer » (l'app et son lancement automatique).
set -euo pipefail

LABEL="com.aleksiiiiiii.supernote.deployer"
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist"
rm -rf "$HOME/Applications/Super Note Deployer.app"
echo "✓ Désinstallé (le journal reste dans ~/Library/Logs/SuperNoteDeployer.log)."
