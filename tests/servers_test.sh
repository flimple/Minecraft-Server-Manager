#!/bin/bash
source "$(dirname "$0")/common.sh"

make sur vanilla 41001
make survival vanilla 41002
make sur fabric 41003
make a.b vanilla 41004
make a_b vanilla 41005
make noeula vanilla 41006 false

servers_discover
(( ${#SRV_DIRS[@]} == 6 )) || fail "expected 6 servers, found ${#SRV_DIRS[@]}"
[ "$(_create_free_port)" = 25565 ] || fail "free port"
[ "$(_create_clean_name '../my server!')" = "my-server" ] || fail "clean name: $(_create_clean_name '../my server!')"

start noeula vanilla 41006 && fail "a server started without the EULA"

start survival vanilla 41002 || fail "start survival"
[ "$(state "$root/vanilla/survival")" = running ] || fail "survival is not running"
[ "$(state "$root/vanilla/sur")" = stopped ] || fail "sur is mixed up with survival"
_open_srv_stop "$root/vanilla/sur" sur > /dev/null
[ "$(state "$root/vanilla/survival")" = running ] || fail "stopping sur stopped survival"

echo "OK"
