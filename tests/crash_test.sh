#!/bin/bash
source "$(dirname "$0")/common.sh"

make survival vanilla 41022
make sur vanilla 41021
make sur fabric 41023
touch "$root/vanilla/survival/crash"
start survival vanilla 41022 && fail "a crash was reported as a start"
[ "$(state "$root/vanilla/survival")" = crashed ] || fail "crash state is $(state "$root/vanilla/survival")"
rm "$root/vanilla/survival/crash"
start survival vanilla 41022 || fail "start after a crash"
_open_srv_stop "$root/vanilla/survival" survival > /dev/null

props="$root/vanilla/sur/server.properties"
printf 'rconXport=1\r\nmotd=a=b\n' > "$props"
_open_srv_set_prop "$props" rcon.port 25575
_open_srv_set_prop "$props" motd '\u00a7aHi & = there'
_open_srv_set_prop "$props" server-port 41050
[ "$(< "$props")" = $'rconXport=1\nmotd=\\u00a7aHi & = there\nrcon.port=25575\nserver-port=41050' ] || fail "properties: $(< "$props")"
servers_find vanilla/sur && [ "$SRV_SEL_PORT" = 41050 ] || fail "the port does not follow server.properties"
servers_find sur 2>/dev/null && fail "an ambiguous name was accepted"

touch "$root/fabric/sur/fabric-server-launch.jar"
servers_discover
[ -f "$root/fabric/sur/fabric-server-launch.jar" ] && [ "$(_open_srv_find_jar "$root/fabric/sur")" = fabric-server-launch.jar ] || fail "fabric launcher"
echo "OK"
