#!/bin/bash
source lib/init.sh

SERVERS_STATE_FILE='/dev/shm/mc_server_states/global.dat'
SERVERS_LOCAL_DATA='data/'
SERVERS_CREATED_FILE='data/servers.dat'
if ! file_exists "$SERVERS_CREATED_FILE"; then
    create_folder "$SERVERS_LOCAL_DATA"
    create_file "$SERVERS_CREATED_FILE"
fi

arg1="${1:-false}"

if [ "$arg1" = "setup" ]; then
    (cd lib && ./stp.sh)
    exit 0
fi

if [ ! -d "data/" ]; then
    echo "The app data folder was not found. Please reinstall."
    exit 1
elif [ ! -f "data/config.json" ]; then
    echo "The app config was not found. Please reinstall."
    exit 1
else
    if ! [ "$(jq -r '.setup' "data/config.json")" = "true" ]; then
        printf "There seems to be an issue with the config.\nRunning the setup is suggested.\n"
        exit 1
    fi
fi

if [ "$arg1" = "false" ]; then
    source lib/ui.sh
    launch_navigation
    exit 0
else
    echo "Argument oriented process."
    exit 0
fi