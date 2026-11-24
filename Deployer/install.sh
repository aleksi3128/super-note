#!/bin/zsh
# Compile « Super Note Deployer », l'installe dans ~/Applications et le lance
# à chaque ouverture de session (agent de lancement).
set -euo pipefail

HERE="${0:A:h}"
PROJECT="${HERE:h}/Super Note.xcodeproj"
APP="$HOME/Applications/Super Note Deployer.app"
LABEL="com.aleksiiiiiii.supernote.deployer"
AGENT="$HOME/Library/LaunchAgents/$LABEL.plist"
UID_NUM=$(id -u)

echo "→ Compilation"
swift build -c release --package-path "$HERE"
BIN="$(swift build -c release --package-path "$HERE" --show-bin-path)/SuperNoteDeployer"

echo "→ Installation dans $APP"
launchctl bootout "gui/$UID_NUM/$LABEL" 2>/dev/null || true
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/SuperNoteDeployer"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleIdentifier</key><string>$LABEL</string>
	<key>CFBundleName</key><string>Super Note Deployer</string>
	<key>CFBundleDisplayName</key><string>Super Note Deployer</string>
	<key>CFBundleExecutable</key><string>SuperNoteDeployer</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>1.0</string>
	<key>CFBundleVersion</key><string>1</string>
	<key>LSMinimumSystemVersion</key><string>15.0</string>
	<!-- Icône seulement dans la barre des menus, pas dans le Dock. -->
	<key>LSUIElement</key><true/>
</dict>
</plist>
PLIST
codesign --force --sign - "$APP"

echo "→ Lancement à l'ouverture de session"
mkdir -p "$HOME/Library/LaunchAgents"
cat > "$AGENT" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key><string>$LABEL</string>
	<key>ProgramArguments</key>
	<array>
		<string>$APP/Contents/MacOS/SuperNoteDeployer</string>
		<string>--project</string>
		<string>$PROJECT</string>
	</array>
	<key>RunAtLoad</key><true/>
	<!-- Relancé s'il plante, pas si on choisit « Quitter ». -->
	<key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
	<key>LimitLoadToSessionType</key><string>Aqua</string>
	<key>ProcessType</key><string>Interactive</string>
</dict>
</plist>
PLIST
launchctl bootstrap "gui/$UID_NUM" "$AGENT"

echo "✓ Installé. L'icône iPad est dans la barre des menus."
