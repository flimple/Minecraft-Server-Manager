#!/bin/bash
source "$(dirname "$0")/common.sh"

make sur vanilla 41011
servers_discover
start sur vanilla 41011 || fail "start"
echo world-1 > "$root/vanilla/sur/world.txt"
backup_run "$root/vanilla/sur" vanilla > /dev/null || fail "backup of a running server"
grep -q "got save-on" "$root/vanilla/sur/logs/msm.log" || sleep 1
grep -q "got save-on" "$root/vanilla/sur/logs/msm.log" || fail "saving was not turned back on"
archive=$(find "$work/env/backups/vanilla/sur" -name '*.tar.gz')
backup_restore "$archive" "$root/vanilla/sur" vanilla > /dev/null 2>&1 && fail "restored over a running server"
_open_srv_stop "$root/vanilla/sur" sur > /dev/null || fail "stop"

sleep 1
echo world-2 > "$root/vanilla/sur/world.txt"
backup_restore "$archive" "$root/vanilla/sur" vanilla > /dev/null || fail "restore"
[ "$(< "$root/vanilla/sur/world.txt")" = world-1 ] || fail "restore did not bring the files back"
(( $(find "$work/env/backups/vanilla/sur" -name '*.tar.gz' | wc -l) == 2 )) || fail "restore did not back up first"
echo broken > "$work/bad.tar.gz"
backup_restore "$work/bad.tar.gz" "$root/vanilla/sur" vanilla > /dev/null 2>&1 && fail "a corrupt backup was accepted"
[ "$(< "$root/vanilla/sur/world.txt")" = world-1 ] || fail "a corrupt backup damaged the server"

echo "OK"
