#!/bin/zsh
# Installs or updates Limit Meter from this folder into ~/Applications and starts it.
# Needs nothing extra (no Xcode). Run it once per Mac; later builds in this folder install themselves.
SRC="$(cd "$(dirname "$0")" && pwd)"
DEST="$HOME/Applications/Limit Meter.app"

pkill -x LimitMeter 2>/dev/null; sleep 0.5
mkdir -p "$HOME/Applications"
rm -rf "$DEST"
ditto --norsrc --noextattr "$SRC/Limit Meter.app" "$DEST"
xattr -cr "$DEST"                          # strip Dropbox / download attributes
codesign --force --sign - --entitlements /dev/stdin "$DEST/Contents/PlugIns/LimitWidget.appex" 2>/dev/null <<'ENT'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>com.apple.security.app-sandbox</key><true/>
  <key>com.apple.security.temporary-exception.files.home-relative-path.read-only</key>
  <array><string>/Library/Application Support/LimitMeter/</string></array>
</dict></plist>
ENT
codesign --force --sign - "$DEST" 2>/dev/null
# register the app and its widget so it shows up in Edit Widgets
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST" 2>/dev/null
pluginkit -a "$DEST/Contents/PlugIns/LimitWidget.appex" 2>/dev/null
pluginkit -e use -i local.limitmeter.widget 2>/dev/null
killall chronod 2>/dev/null    # widget service restarts on its own and re-reads the gallery
defaults write local.limitmeter limit-meter-source "$SRC"   # where to look for updates

open "$DEST" 2>/dev/null || nohup "$DEST/Contents/MacOS/LimitMeter" >/dev/null 2>&1 &
if defaults read -g AppleLanguages 2>/dev/null | sed -n 2p | grep -q '"\{0,1\}cs'; then
  echo "Limit Meter je nainstalovaný: $DEST"
else
  echo "Limit Meter is installed: $DEST"
fi
