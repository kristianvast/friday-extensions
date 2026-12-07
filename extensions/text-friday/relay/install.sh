#!/bin/sh
set -eu
dir=$(cd "$(dirname "$0")" && pwd)
bun=$(command -v bun)
home="$HOME/.friday-relay"
plist="$HOME/Library/LaunchAgents/dev.vastveit.friday-relay.plist"
mkdir -p "$home" "$HOME/Library/LaunchAgents"
chmod 700 "$home"
cat > "$plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>dev.vastveit.friday-relay</string>
  <key>ProgramArguments</key><array><string>$bun</string><string>$dir/relay.ts</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>StandardOutPath</key><string>$home/relay.log</string>
  <key>StandardErrorPath</key><string>$home/relay.log</string>
</dict>
</plist>
EOF
launchctl bootout "gui/$(id -u)" "$plist" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$plist"
echo "Friday relay started. Log: $home/relay.log"
