#!/bin/bash
source "$(dirname "$0")/common.sh"
log="$work/msm.log"
expect() {
    printf '=== 2026-01-01 10:00:00: started with 1024 MB ===\nOutOfMemoryError in an older run\n=== 2026-01-01 11:00:00: started with 1024 MB ===\n%s\n' "$1" > "$log"
    [[ "$(errors_explain "$log")" == *"$2"* ]] || fail "'$1' gave '$(errors_explain "$log")'"
}
expect "Exception UnsupportedClassVersionError: X has been compiled by a more recent version of the Java Runtime (class file version 65.0), this version only recognizes class file versions up to 61.0" "Java 21 or newer"
expect "	 - Mod 'Sodium Extra' (sodium-extra) 0.4 requires any version of sodium, which is missing!" "Mod 'Sodium Extra' (sodium-extra) 0.4 requires any version of sodium"
expect "	Mod ID: 'jei', Requested by: 'addon', Expected range: '[1,)', Actual version: '[MISSING]'" "Mod ID: 'jei'"
expect "java.lang.OutOfMemoryError: Java heap space" "Give it more"
expect "[12:00:00] [Server thread/WARN]: **** FAILED TO BIND TO PORT!" "port is in use"
expect "=== 2026-01-01 11:00:01: crashed (exit code 137) ===" "Lower the memory"
expect "[12:00:00] [Server thread/INFO]: all is well" ""
[ -z "$(errors_explain "$log")" ] || fail "an error of an older run is shown"
[ -z "$(errors_explain "$work/none")" ] || fail "a missing log"

[[ "$(_playit_explain '"RequiresVerifiedAccount"')" == Verify* ]] || fail "playit account"
[[ "$(_playit_explain '{"type":"auth","message":"InvalidAgentKey"}')" == *"key of this agent"* ]] || fail "playit key"
[[ "$(_playit_explain '{"type":"validation","message":"failed to parse"}')" == *"Update this app"* ]] || fail "playit validation"
echo "OK"
