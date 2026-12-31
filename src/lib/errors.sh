#!/bin/bash

_errors_last_run() {
    [ -f "$1" ] || return 0
    tail -n 5000 "$1" | tac | sed '/^=== .*: started with/q' | tac
}

_errors_list() {
    grep -E -- "$1" <<< "$2" | sed -E 's/^\[[^]]*\] \[[^]]*\][^:]*: //; s/^[[:space:]-]+//' | awk '!seen[$0]++' | head -n 5
}

_errors_has() { grep -qE -- "$1" <<< "$run"; }

errors_explain() {
    local run need list
    run=$(_errors_last_run "$1")

    if _errors_has 'UnsupportedClassVersionError'; then
        need=$(grep -oE 'class file version [0-9]+' <<< "$run" | head -n 1 | grep -oE '[0-9]+')
        [ -n "$need" ] && need=$(( need - 44 ))
        echo "This server needs Java ${need:-of a newer version}${need:+ or newer}. Install it with: sudo apt install openjdk-${need:-<version>}-jre-headless"
    elif list=$(_errors_list "requires .* of .*, (which is missing|but only the wrong version)" "$run") && [ -n "$list" ]; then
        printf 'Mods are missing or have the wrong version. Install these, or turn off the mod that asks for them:\n%s\n' "$list"
    elif list=$(_errors_list "Mod ID: .*Requested by: " "$run") && [ -n "$list" ]; then
        printf 'Mods are missing or have the wrong version. Install these, or turn off the mod that asks for them:\n%s\n' "$list"
    elif _errors_has 'Incompatible mods? (set )?found|DuplicateModsFound|[Ff]ound duplicate mods'; then
        echo "Some mods do not work together, or one is installed twice. The log names them. Turn one of them off in Mods."
    elif _errors_has 'environment type SERVER|for invalid dist DEDICATED_SERVER|NoClassDefFoundError: net/minecraft/client'; then
        echo "A mod that only works for players is on the server. The log names it. Turn it off in Mods."
    elif _errors_has 'Could not reserve enough space|Cannot allocate memory|insufficient memory for the Java Runtime'; then
        echo "This machine has too little free memory. Lower the memory in Settings, or stop another server."
    elif _errors_has 'OutOfMemoryError'; then
        echo "The server ran out of memory. Give it more in Settings, Memory."
    elif _errors_has 'crashed \(exit code 137\)'; then
        echo "The system closed the server, most likely because the machine ran out of memory. Lower the memory in Settings."
    elif _errors_has 'FAILED TO BIND TO PORT|Address already in use'; then
        echo "The port is in use, or server-ip in server.properties is not an address of this machine."
    elif _errors_has 'session\.lock|DirectoryLock'; then
        echo "The world is in use by another server that still runs. Stop that one first."
    elif _errors_has 'No space left on device'; then
        echo "The disk is full. Delete old backups or other files."
    elif _errors_has 'Unable to access jarfile|Invalid or corrupt jarfile'; then
        echo "The server jar is damaged or missing. Delete it from the server folder, it is downloaded again at the next start."
    elif _errors_has 'AccessDeniedException|Permission denied'; then
        echo "The server may not read or write some of its files. Check who owns the server folder."
    fi
}

errors_print() {
    local line
    while IFS= read -r line; do ui_err "$line"; done <<< "$1"
}
