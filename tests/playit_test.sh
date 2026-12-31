#!/bin/bash
source "$(dirname "$0")/playit_common.sh"

make pub vanilla 41041
make priv vanilla 41042
pub="$root/vanilla/pub"
priv="$root/vanilla/priv"
[ "$(playit_label "$pub" stopped)" = off ] || fail "playit is on by default"

_open_srv_set_meta "$pub" playit true
echo 5ec7e7 > "$PLAYIT_SECRET"
start pub vanilla 41041 || fail "start with playit"
[ "$(playit_label "$pub" running)" = mc0.joinmc.link ] || fail "address: $(playit_label "$pub" running)"
agent || fail "the agent does not run"
[ ! -f "$api.leak" ] || fail "$(< "$api.leak")"

start priv vanilla 41042 || fail "start priv"
_open_srv_stop "$priv" priv > /dev/null
agent || fail "stopping a server without playit stopped the agent"
_open_srv_set_meta "$pub" playit false
[ "$(playit_label "$pub" running)" = "mc0.joinmc.link, off after a restart" ] || fail "label after turning off"
_open_srv_stop "$pub" pub > /dev/null
agent && fail "the agent still runs without servers"

start pub vanilla 41041 || fail "start without playit"
[ "$(disabled 0)" = "by user" ] || fail "the tunnel of a server without playit stayed open"
[ "$(playit_label "$pub" running)" = off ] || fail "label when off"
_open_srv_stop "$pub" pub > /dev/null

_open_srv_set_meta "$pub" playit true
_playit_open 41041 127.0.0.1 > "$work/address" || fail "reopen"
[ "$(< "$work/address")$(jq '.tunnels | length' "$api")" = mc0.joinmc.link1 ] || fail "the tunnel was not reused"
echo "OK"
