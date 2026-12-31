#!/bin/bash
command -v tmux >/dev/null 2>&1 || { echo "FAIL : tmux is needed"; exit 1; }
work=$(realpath "$(mktemp -d)")
export TMUX_TMPDIR="$work"
unset TMUX
trap 'tmux kill-server 2>/dev/null; rm -rf "$work"' EXIT
fail() { echo "FAIL : $1"; exit 1; }

cp -r "$(dirname "$0")/../src" "$work/src"
rm -rf "$work/src/data"
mkdir -p "$work/bin" "$work/src/data" "$work/env/servers"
cat > "$work/bin/java" <<'JAVA'
#!/bin/bash
[ -f crash ] && { echo "[Server thread/ERROR]: boom"; exit 1; }
echo "[Server thread/INFO]: Done (0.1s)! For help, type \"help\""
while IFS= read -r line; do
    echo "got $line"
    case "$line" in
        "save-all flush") echo "[Server thread/INFO]: Saved the game" ;;
        stop) exit 0 ;;
    esac
done
JAVA
chmod +x "$work/bin/java"
export PATH="$work/bin:$PATH"
jq -n --arg root "$work/env" '{setup: true, servers_root: $root}' > "$work/src/data/config.json"
cd "$work/src" || exit 1
source lib/init.sh

root="$work/env/servers"
make() {
    create_server_files "$root/$2/$1" "$1" "$2" 1.21.1 latest "$3" 1024 "${4:-true}" || fail "create $1"
    touch "$root/$2/$1/server.jar"
}
state() { servers_refresh_state "$1"; printf '%s' "$SRV_STATE"; }
start() { _open_srv_start "$root/$2/$1" "$1" "$2" 1.21.1 "$3" < /dev/null > /dev/null 2>&1; }

