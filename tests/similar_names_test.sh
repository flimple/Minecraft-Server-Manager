#!/bin/bash
source "$(dirname "$0")/common.sh"

make sur vanilla 41031
make sur fabric 41033
make a.b vanilla 41034
make a_b vanilla 41035

start sur vanilla 41031 && start sur fabric 41033 && start a.b vanilla 41034 && start a_b vanilla 41035 || fail "start servers with similar names"
_open_srv_stop "$root/fabric/sur" sur > /dev/null || fail "stop fabric sur"
[ "$(state "$root/fabric/sur")$(state "$root/vanilla/sur")" = stoppedrunning ] || fail "same name in two types"
_open_srv_stop "$root/vanilla/a_b" a_b > /dev/null
[ "$(state "$root/vanilla/a.b")" = running ] || fail "a.b is mixed up with a_b"

servers_stop_all > /dev/null || fail "stop all"
for dir in "$root"/*/*; do [ "$(state "$dir")" = stopped ] || fail "stop all left $dir"; done
echo "OK"
