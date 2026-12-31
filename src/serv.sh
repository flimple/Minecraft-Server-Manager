#!/bin/bash
cd "$(dirname "$(realpath "$0")")" || exit 1
[ "$(locale charmap 2>/dev/null)" = "UTF-8" ] || export LC_ALL=C.UTF-8

usage() {
    cat <<TEXT
Usage: ./serv.sh [command]

  (no command)      open the menu
  list              list every server and its state
  start  <server>   start a server in the background
  stop   <server>   stop a server and wait for it to save
  backup <server>   back up a server, even while it runs
  stop-all          stop every running server
  dashboard         sign in with an account, used by the SSH dashboard
  setup             run the setup again

<server> is a name, or type/name when two servers share a name.
TEXT
}

case "${1:-}" in
    setup) exec bash lib/stp.sh ;;
    help|-h|--help) usage; exit 0 ;;
esac

if ! command -v jq >/dev/null 2>&1 || [ "$(jq -r '.setup' data/config.json 2>/dev/null)" != "true" ]; then
    echo "The app is not set up yet. Run ./serv.sh setup first." >&2
    exit 1
fi

source lib/init.sh

case "${1:-}" in
    "") launch_navigation ;;
    list) servers_print ;;
    stop-all) servers_stop_all ;;
    dashboard) dashboard_main ;;
    start|stop|backup)
        servers_find "${2:-}" || exit 1
        case "$1" in
            start)  _open_srv_start "$SRV_SEL_DIR" "$SRV_SEL_NAME" "$SRV_SEL_TYPE" "$SRV_SEL_VERSION" "$SRV_SEL_PORT" ;;
            stop)   _open_srv_stop "$SRV_SEL_DIR" "$SRV_SEL_NAME" ;;
            backup) backup_run "$SRV_SEL_DIR" "$SRV_SEL_TYPE" ;;
        esac
        ;;
    *) usage >&2; exit 2 ;;
esac
