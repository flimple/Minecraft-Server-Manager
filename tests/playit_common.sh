#!/bin/bash
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
sleep() { command sleep 0.2; }

mkdir -p "$PLAYIT_DIR"
printf '#!/bin/bash\nread -r _\n' > "$PLAYIT_DIR/$PLAYIT_AGENT"
chmod +x "$PLAYIT_DIR/$PLAYIT_AGENT"
api="$work/api.json"
echo '{"agent_id":"agent","tunnels":[],"pending":[]}' > "$api"

cat > "$work/bin/curl" <<'CURL'
#!/bin/bash
api="$(dirname "$0")/../api.json"
[[ "$*" == *ipify* ]] && exit 7
[ -f "$api.down" ] && exit 7
[[ "$*" == *5ec7e7* ]] && { echo "the key is visible in the process list" >> "$api.leak"; }
if [[ "$*" == */claim/setup* ]]; then
    echo '{"status":"success","data":"UserAccepted"}'
    exit 0
elif [[ "$*" == */claim/exchange* ]]; then
    echo '{"status":"success","data":{"secret_key":"5ec7e7"}}'
    exit 0
fi
grep -q "Agent-Key 5ec7e7" || { echo '{"status":"error","data":{"type":"auth"}}'; exit 0; }
while (( $# )); do
    [ "$1" = -d ] && body="$2"
    [[ "$1" == https://api.playit.gg/* ]] && path="${1#https://api.playit.gg/}"
    shift
done
case "$path" in
    v1/agents/rundata) ;;
    v1/tunnels/create)
        jq -e '.protocol == {type: "tunnel-type", details: "minecraft-java"} and .endpoint.type == "region" and (has("ports") or has("alloc") | not)' <<< "$body" >/dev/null ||
            { echo '{"status":"error","data":{"type":"validation","message":"failed to parse"}}'; exit 0; }
        new=$(jq --argjson body "$body" '.tunnels += [{id: "t\(.tunnels | length)", name: $body.name, port_type: "tcp", disabled_reason: null,
            display_address: "mc\(.tunnels | length).joinmc.link", agent_config: $body.origin.data.config}]' "$api") ;;
    tunnels/enable)
        new=$(jq --argjson body "$body" '(.tunnels[] | select(.id == $body.tunnel_id) | .disabled_reason) =
            (if $body.enabled then null else "by user" end)' "$api") ;;
    v1/tunnels/config)
        new=$(jq --argjson body "$body" '(.tunnels[] | select(.id == $body.tunnel_id) | .agent_config) = $body.new_config' "$api") ;;
    tunnels/rename)
        new=$(jq --argjson body "$body" '(.tunnels[] | select(.id == $body.tunnel_id) | .name) = $body.name' "$api") ;;
    tunnels/delete)
        new=$(jq --argjson body "$body" 'del(.tunnels[] | select(.id == $body.tunnel_id))' "$api") ;;
    *) echo '{"status":"fail","data":"Unknown"}'; exit 0 ;;
esac
[ -n "${new:-}" ] && printf '%s\n' "$new" > "$api"
[ "$path" = v1/tunnels/create ] && { jq '{status: "success", data: .tunnels[-1]}' "$api"; exit 0; }
jq '{status: "success", data: .}' "$api"
CURL
chmod +x "$work/bin/curl"
agent() { tmux has-session -t "=$PLAYIT_SESSION" 2>/dev/null; }
disabled() { jq -r --argjson i "$1" '.tunnels[$i].disabled_reason' "$api"; }
