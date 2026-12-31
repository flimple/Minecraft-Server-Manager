#!/bin/bash
source "$(dirname "$0")/playit_common.sh"

make one vanilla 41091
make two vanilla 41092
one="$root/vanilla/one" two="$root/vanilla/two"
tunnel() { jq -r --arg id "$1" "$PLAYIT_JQ"'.tunnels[] | select(.id == $id) | "\(local_port) \(.disabled_reason)"' "$api"; }
address() { _open_srv_meta "$1" playit_address; }

echo 5ec7e7 > "$PLAYIT_SECRET"
_playit_agents_load
[ "$active" = main ] && [ -f "$PLAYIT_AGENTS/main.toml" ] || fail "the existing key was not kept as an agent"
for dir in "$one" "$two"; do _open_srv_set_meta "$dir" playit true; done
start one vanilla 41091 && start two vanilla 41092 || fail "start"
[ "$(address "$one") $(address "$two")" = "mc0.joinmc.link mc1.joinmc.link" ] || fail "automatic tunnels"

_playit_tunnel_new "$one" 41091 agent > /dev/null || fail "new tunnel"
[ "$(address "$one")" = mc2.joinmc.link ] || fail "a new tunnel is not used: $(address "$one")"
[ "$(tunnel t0)|$(tunnel t2)" = "41091 by user|41091 null" ] || fail "the old tunnel stayed open"

jq '.tunnels[1].agent_config.fields += [{name: "proxy_protocol", value: "proxy-protocol-v2"}]' "$api" > "$api.new" && mv "$api.new" "$api"
[ "$(_playit_users t1 mc1.joinmc.link | cut -f2)" = two ] || fail "who uses a tunnel"
playit_tunnel_use "$one" t1 > /dev/null || fail "use a tunnel of another port"
[ "$(tunnel t1)|$(tunnel t2)" = "41091 null|41091 by user" ] || fail "the tunnel was not moved: $(tunnel t1)|$(tunnel t2)"
jq -e '.tunnels[1].agent_config.fields | any(.name == "proxy_protocol")' "$api" > /dev/null || fail "moving a tunnel lost its settings"
[ "$(_playit_taken "$two")" = t1 ] || fail "taken tunnels"
[ "$(address "$two")" = mc3.joinmc.link ] || fail "two did not get its own tunnel: $(address "$two")"

playit_tunnel_delete t1 mc1.joinmc.link || fail "delete"
[ -z "$(tunnel t1)$(address "$one")$(_open_srv_meta "$one" playit_tunnel)" ] || fail "traces of a deleted tunnel"
[ "$(address "$two")" = mc3.joinmc.link ] || fail "deleting hit another server"
playit_tunnel_use "$one" ""
[ -z "$(address "$one")" ] || fail "a closed server was opened"
touch "$api.down"
playit_tunnel_delete t2 mc2.joinmc.link 2> /dev/null && fail "a failed delete was reported as done"
rm "$api.down"

echo bad0 > "$PLAYIT_AGENTS/other.toml"
playit_agent_use other > /dev/null 2>&1
[ "$(< "$PLAYIT_SECRET")" = bad0 ] && [ -z "$(address "$two")" ] || fail "the old address is shown after switching"
_playit_agents_load
[ "$active ${#agents[@]}" = "other 2" ] || fail "agents: $active ${#agents[@]}"
playit_agent_use main > /dev/null || fail "switch back"
_playit_reapply "$two" > /dev/null
[ "$(address "$two")" = mc3.joinmc.link ] && agent || fail "the address after switching back"
playit_agent_remove other main
[ -f "$PLAYIT_SECRET" ] && [ ! -e "$PLAYIT_AGENTS/other.toml" ] || fail "removing an unused agent"
playit_agent_remove main main
[ ! -e "$PLAYIT_SECRET" ] && ! agent || fail "removing the agent in use"
echo "OK"
