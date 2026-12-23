#!/bin/sh
set -eu

command="${1:-install}"
if [ "$#" -gt 0 ]; then shift; fi

runtime_root="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
label="ai.prospero.daemon.rust"
uid="$(id -u)"
if launchctl print "gui/$uid" >/dev/null 2>&1; then
  domain="gui/$uid"
else
  domain="user/$uid"
fi
service="$domain/$label"
launch_agents="$HOME/Library/LaunchAgents"
plist="$launch_agents/$label.plist"
data_dir="$HOME/Library/Application Support/Prospero Rust/daemon"
legacy_home="$HOME/.prospero"
binary="$runtime_root/prosperod-rs"
node="$runtime_root/node/node"
node_explicit=0
port="7424"
bind="0.0.0.0"
log_dir="$HOME/Library/Logs/Prospero"
path_value="$runtime_root:$runtime_root/node:${PATH:-/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin}"
path_explicit=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    --label) label="$2"; service="$domain/$label"; plist="$launch_agents/$label.plist"; shift 2 ;;
    --data-dir) data_dir="$2"; shift 2 ;;
    --legacy-home) legacy_home="$2"; shift 2 ;;
    --binary) binary="$2"; shift 2 ;;
    --node) node="$2"; node_explicit=1; shift 2 ;;
    --port) port="$2"; shift 2 ;;
    --bind) bind="$2"; shift 2 ;;
    --log-dir) log_dir="$2"; shift 2 ;;
    --path) path_value="$2"; path_explicit=1; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 1 ;;
  esac
done

if [ "$path_explicit" -eq 0 ]; then
  user_shell="${SHELL:-/bin/zsh}"
  captured_path="$("$user_shell" -lc 'printf %s "$PATH"' 2>/dev/null || true)"
  raw_path="$runtime_root:$runtime_root/node:${captured_path:-}:${PATH:-}:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
  path_value="$(printf '%s' "$raw_path" | awk -v RS=':' '!seen[$0]++ && length($0) { out = (out ? out ":" : "") $0 } END { print out }')"
fi

if [ "$node_explicit" -eq 0 ] && [ ! -x "$node" ]; then
  user_shell="${SHELL:-/bin/zsh}"
  resolved_node="$(PATH="$path_value" command -v node 2>/dev/null || true)"
  if [ -z "$resolved_node" ]; then
    resolved_node="$("$user_shell" -lc 'command -v node 2>/dev/null || true' 2>/dev/null || true)"
  fi
  if [ -n "$resolved_node" ] && [ -x "$resolved_node" ]; then
    node="$resolved_node"
  fi
fi

xml_escape() {
  printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's/"/\&quot;/g'
}

emit_plist() {
    printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?>'
    printf '%s\n' '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
    printf '%s\n' '<plist version="1.0">'
    printf '%s\n' '<dict>'
    printf '%s\n' '  <key>Label</key>'
    printf '  <string>%s</string>\n' "$(xml_escape "$label")"
    printf '%s\n' '  <key>AssociatedBundleIdentifiers</key>'
    printf '%s\n' '  <string>ai.prospero.desktop</string>'
    printf '%s\n' '  <key>ProgramArguments</key>'
    printf '%s\n' '  <array>'
    for item in "$binary" start --home "$data_dir" --port "$port" --bind "$bind"; do
      printf '    <string>%s</string>\n' "$(xml_escape "$item")"
    done
    printf '%s\n' '  </array>'
    printf '%s\n' '  <key>EnvironmentVariables</key>'
    printf '%s\n' '  <dict>'
    printf '%s\n' '    <key>PATH</key>'
    printf '    <string>%s</string>\n' "$(xml_escape "$path_value")"
    printf '%s\n' '    <key>PROSPERO_HOME</key>'
    printf '    <string>%s</string>\n' "$(xml_escape "$data_dir")"
    printf '%s\n' '    <key>PROSPERO_LEGACY_HOME</key>'
    printf '    <string>%s</string>\n' "$(xml_escape "$legacy_home")"
    printf '%s\n' '    <key>PROSPERO_NODE</key>'
    printf '    <string>%s</string>\n' "$(xml_escape "$node")"
    printf '%s\n' '  </dict>'
    printf '%s\n' '  <key>WorkingDirectory</key>'
    printf '  <string>%s</string>\n' "$(xml_escape "$HOME")"
    printf '%s\n' '  <key>LimitLoadToSessionType</key>'
    printf '%s\n' '  <array>'
    printf '%s\n' '    <string>Aqua</string>'
    printf '%s\n' '    <string>Background</string>'
    printf '%s\n' '  </array>'
    printf '%s\n' '  <key>RunAtLoad</key>'
    printf '%s\n' '  <true/>'
    printf '%s\n' '  <key>KeepAlive</key>'
    printf '%s\n' '  <true/>'
    printf '%s\n' '  <key>ThrottleInterval</key>'
    printf '%s\n' '  <integer>10</integer>'
    printf '%s\n' '  <key>StandardOutPath</key>'
    printf '  <string>%s</string>\n' "$(xml_escape "$log_dir/prosperod-rs.out.log")"
    printf '%s\n' '  <key>StandardErrorPath</key>'
    printf '  <string>%s</string>\n' "$(xml_escape "$log_dir/prosperod-rs.err.log")"
    printf '%s\n' '  <key>Umask</key>'
    printf '%s\n' '  <integer>63</integer>'
    printf '%s\n' '</dict>'
    printf '%s\n' '</plist>'
}

write_plist() {
  mkdir -p "$launch_agents" "$data_dir" "$log_dir"
  tmp="$plist.$$"
  emit_plist > "$tmp"
  chmod 600 "$tmp"
  mv "$tmp" "$plist"
}

wait_unloaded() {
  tries=0
  while launchctl print "gui/$uid/$label" >/dev/null 2>&1 || launchctl print "user/$uid/$label" >/dev/null 2>&1; do
    tries=$((tries + 1))
    [ "$tries" -lt 50 ] || { echo "timed out unloading $service" >&2; exit 1; }
    sleep 0.1
  done
}

print_json() {
  printf '{"ok":true,"label":"%s","plist":"%s","dataDir":"%s","service":"%s"}\n' "$label" "$plist" "$data_dir" "$service"
}

case "$command" in
  install|restart)
    [ -x "$binary" ] || { echo "missing Rust daemon binary: $binary" >&2; exit 1; }
    write_plist
    launchctl bootout "gui/$uid/$label" >/dev/null 2>&1 || true
    launchctl bootout "user/$uid/$label" >/dev/null 2>&1 || true
    wait_unloaded
    launchctl bootstrap "$domain" "$plist"
    launchctl enable "$service"
    # RunAtLoad starts the freshly bootstrapped service. A second synchronous
    # kickstart -k can race that start, wait forever, or terminate a healthy
    # daemon before it publishes status.json.
    print_json
    ;;
  uninstall)
    launchctl bootout "gui/$uid/$label" >/dev/null 2>&1 || true
    launchctl bootout "user/$uid/$label" >/dev/null 2>&1 || true
    rm -f "$plist"
    print_json
    ;;
  status)
    launchctl print "$service"
    ;;
  print-plist)
    emit_plist
    ;;
  *)
    echo "unknown command: $command" >&2
    exit 1
    ;;
esac
