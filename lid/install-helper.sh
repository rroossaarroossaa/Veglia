#!/bin/sh
# Installs the Veglia system helper for the "work with the lid closed" mode.
# Runs once as an administrator (macOS asks for the password itself).
#
# Why a helper: closing the lid puts the Mac to sleep regardless of what apps ask for.
# The only way around it is the `pmset disablesleep` setting, which only root can change.
# Asking for a password at every start and end of a session would be unbearable, so we
# install a tiny launchd daemon that watches a flag file in the user's folder and toggles
# the setting. Veglia creates and removes the flag itself, only while it is actively
# holding the Mac awake.
#
# Argument 1: the flag directory (the user's Application Support folder).
# To remove the helper:
#   sudo launchctl bootout system/com.rosathings.veglia.lid
#   sudo rm /Library/LaunchDaemons/com.rosathings.veglia.lid.plist /Library/PrivilegedHelperTools/veglia-lid.sh
#   sudo pmset -a disablesleep 0
set -e
FLAGDIR="$1"
[ -n "$FLAGDIR" ] || { echo "flag directory required" >&2; exit 1; }
LABEL="com.rosathings.veglia.lid"
SCRIPT="/Library/PrivilegedHelperTools/veglia-lid.sh"
PLIST="/Library/LaunchDaemons/$LABEL.plist"

mkdir -p /Library/PrivilegedHelperTools
cat > "$SCRIPT" <<EOF
#!/bin/sh
# veglia-lid 2
# Veglia helper: the Mac does not sleep, even with the lid closed, while the flag file names
# a living Veglia process. If Veglia crashes or is killed, sleep is allowed again in seconds.
FLAG="$FLAGDIR/lid-awake"
alive() {
  [ -f "\$FLAG" ] || return 1
  pid="\$(cat "\$FLAG" 2>/dev/null)"
  # Veglia 0.4 and older leave the flag empty: then any running Veglia will do.
  if [ -z "\$pid" ]; then /usr/bin/pgrep -x Veglia >/dev/null; return; fi
  case "\$pid" in ''|*[!0-9]*) return 1 ;; esac
  case "\$(/bin/ps -p "\$pid" -o comm= 2>/dev/null)" in */Veglia) return 0 ;; esac
  return 1
}
while :; do
  if alive; then
    /usr/bin/pmset -a disablesleep 1
    while alive; do sleep 5; done
  fi
  /usr/bin/pmset -a disablesleep 0
  alive || break
done
EOF
chmod 755 "$SCRIPT"; chown root:wheel "$SCRIPT"

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>/bin/sh</string><string>$SCRIPT</string></array>
  <key>WatchPaths</key><array><string>$FLAGDIR</string></array>
  <key>RunAtLoad</key><true/>
</dict></plist>
EOF
chmod 644 "$PLIST"; chown root:wheel "$PLIST"

# Drop daemons left by earlier versions under another name: they run the same script.
for old in /Library/LaunchDaemons/*.plist; do
  [ "$old" = "$PLIST" ] && continue
  if grep -qF "$SCRIPT" "$old" 2>/dev/null; then
    launchctl bootout "system/$(basename "$old" .plist)" 2>/dev/null || true
    rm -f "$old"
  fi
done

launchctl bootout system/$LABEL 2>/dev/null || true
launchctl bootstrap system "$PLIST"
echo "ok"
