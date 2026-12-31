#!/bin/bash

declare -r GUARD_BIN="/usr/local/lib/mcsm/guard.sh"
declare -r GUARD_UNIT="/etc/systemd/system/mcsm-guard.service"

_guard_unit() {
    cat <<UNIT
[Unit]
Description=Minecraft Server Manager protection
After=network.target nftables.service

[Service]
ExecStart=/bin/bash $GUARD_BIN "$SRV_ROOT" "$PWD/$SERVERS_DAT"
Restart=always
RestartSec=5
CapabilityBoundingSet=CAP_NET_ADMIN CAP_DAC_READ_SEARCH
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=read-only

[Install]
WantedBy=multi-user.target
UNIT
}

guard_enable() {
    local unit
    SRV_ROOT=$(servers_resolve_root)
    if [[ ! "$SRV_ROOT$PWD" =~ ^[A-Za-z0-9\ ._/-]+$ ]]; then
        ui_err "The server folder may only have letters, digits, spaces, dots, dashes and underscores."
        return 1
    fi
    if ! PATH="$PATH:/usr/sbin" command -v nft >/dev/null; then
        as_root apt-get install -y nftables || { ui_err "nftables is needed."; return 1; }
    fi
    unit=$(_guard_unit)
    as_root install -D -m 755 -o root -g root lib/guard_daemon.sh "$GUARD_BIN" &&
        as_root tee "$GUARD_UNIT" <<< "$unit" >/dev/null &&
        as_root systemctl daemon-reload &&
        as_root systemctl enable mcsm-guard.service &&
        as_root systemctl restart mcsm-guard.service && sleep 1 && systemctl is-active -q mcsm-guard.service
}

guard_disable() {
    as_root systemctl disable --now mcsm-guard.service && as_root rm -f "$GUARD_UNIT" "$GUARD_BIN"
}

_guard_unblock() {
    local set=banned4
    ui_ask "IP to unblock (blank to cancel)"
    [ -z "$REPLY" ] && return 0
    if [[ ! "$REPLY" =~ ^[0-9a-fA-F.:]{3,45}$ ]]; then
        ui_err "That is not an IP."
        return 1
    fi
    [[ "$REPLY" == *:* ]] && set=banned6
    if as_root nft delete element inet mcsm "$set" "{ $REPLY }" 2>/dev/null; then
        ui_ok "$REPLY can connect again."
    else
        ui_info "$REPLY is not blocked."
    fi
}

guard_menu() {
    local state recent
    local -a actions
    while true; do
        state="off"
        systemctl is-active -q mcsm-guard.service 2>/dev/null && state="on"
        recent=$(journalctl -u mcsm-guard -n 200 -o cat 2>/dev/null | grep '^blocked' | tail -n 6 | cut -c1-90 | sed 's/^/  /')
        if [ "$state" = on ]; then
            actions=("Blocked — list the blocked IPs" "Unblock — let an IP connect again"
                "Update — install the rules of this version again" "Turn off")
        else
            actions=("Turn on")
        fi
        nav_pick_list "$(display_sub_title "Protection")
  Protection is $state. It limits floods, and blocks IPs that send broken packets, bad logins or exploits.
  Tailscale and your own network are never blocked. An IP in 127.x.x.x is a player who joins through playit.
${recent:+
$recent}" -- "${actions[@]}" "Back" || return 0
        echo ""
        case "${NAV_PICK_VALUE%% — *}" in
            "Turn on"|Update)
                ui_info "This installs a firewall service for the ports of your servers. It needs sudo."
                if guard_enable; then ui_ok "Protection is on."; else ui_err "Protection could not be started, see: journalctl -u mcsm-guard"; fi
                ;;
            Blocked)    as_root nft list set inet mcsm banned4; as_root nft list set inet mcsm banned6 ;;
            Unblock)    _guard_unblock ;;
            "Turn off") nav_confirm_yn "Turn protection off?" n && guard_disable ;;
            Back)       return 0 ;;
        esac
        ui_pause
    done
}
