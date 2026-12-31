#!/bin/bash
export LC_ALL=C PATH=/usr/sbin:/usr/bin:/sbin:/bin
servers_root="$1" servers_dat="$2"
declare -A offsets=() strikes=() addresses=()
declare -a dirs=()
last_ports=""
re_ip='([0-9]{1,3}(\.[0-9]{1,3}){3}|\[[0-9a-fA-F:]+(%[A-Za-z0-9]+)?\])'
re_prefix='^(\[[^]]*\] ?)+: (.*)$'
re_login="^([A-Za-z0-9_.*-]{1,40})\[/$re_ip:[0-9]+\] logged in with entity id"
re_lost="^(Disconnecting )?(/|[^][<* ][^ ]{0,200}[]A-Za-z0-9_] \(/)$re_ip:[0-9]+\)?( lost connection)?: (.*)"
re_chat='^(\[Not Secure\] )?<([A-Za-z0-9_.*-]{1,40})> (.*)'
re_command='^([A-Za-z0-9_.*-]{1,40}) issued server command: (.*)'
re_jndi='\$\{[^ ]{0,80}(jndi|lower:|upper:|::-)'
re_broken='(DecoderException|CorruptedFrameException|Badly compressed|TooLongFrame|wider than 21-bit|larger than|IndexOutOfBounds|OutOfMemory)'
re_strike='(Failed to verify username|Took too long to log in|Invalid (characters|player name|session)|Unexpected (hello|key|custom))'

guard_public() {
    case "$1" in
        127.0.0.1|0.*|10.*|192.168.*|169.254.*) return 1 ;;
        172.1[6-9].*|172.2[0-9].*|172.3[01].*)  return 1 ;;
        100.6[4-9].*|100.[7-9][0-9].*|100.1[01][0-9].*|100.12[0-7].*) return 1 ;;
        ::*|[fF][cCdDeE]*) return 1 ;;
    esac
}

guard_ban() {
    local ip="$1" time="$2" reason="$3" set=banned4
    guard_public "$ip" || return 0
    [[ "$ip" == *:* ]] && set=banned6
    nft add element inet mcsm "$set" "{ $ip timeout $time }" && echo "blocked $ip for $time: $reason"
}

guard_strike() {
    strikes["$1"]=$(( ${strikes["$1"]:-0} + 1 ))
    if (( ${strikes["$1"]} == 5 )); then
        guard_ban "$1" 1h "$2"
    fi
}

guard_line() {
    local dir="$1" line="$2" ip name text
    [[ "$line" =~ $re_prefix ]] || return 0
    line="${BASH_REMATCH[2]}"
    if [[ "$line" =~ $re_login ]]; then
        name="${BASH_REMATCH[1]}" ip="${BASH_REMATCH[2]//[][]/}"
        (( ${#addresses[@]} > 5000 )) && addresses=()
        addresses["$dir|$name"]="${ip%%%*}"
    elif [[ "$line" =~ $re_chat || "$line" =~ $re_command ]]; then
        name="${BASH_REMATCH[-2]}" text="${BASH_REMATCH[-1],,}"
        ip="${addresses["$dir|$name"]:-}"
        [ -n "$ip" ] && [[ "$text" =~ $re_jndi ]] && guard_ban "$ip" 24h "$name tried a Log4Shell exploit"
    elif [[ "$line" =~ $re_lost ]]; then
        ip="${BASH_REMATCH[3]//[][]/}" text="${BASH_REMATCH[-1]}"
        ip="${ip%%%*}"
        if [[ "${line,,}" =~ $re_jndi ]]; then
            guard_ban "$ip" 24h "a Log4Shell exploit"
        elif [[ "$text" =~ $re_broken ]]; then
            guard_strike "$ip" "broken packets"
        elif [[ "$text" =~ $re_strike ]]; then
            guard_strike "$ip" "repeated bad logins"
        fi
    fi
    return 0
}

guard_scan() {
    local dir log line size
    for dir in "${dirs[@]}"; do
        log="$dir/logs/msm.log"
        [ -f "$log" ] || continue
        size=$(stat -Lc %s "$log") || continue
        if [ -z "${offsets[$dir]:-}" ]; then
            offsets["$dir"]=$size
            continue
        fi
        (( size < offsets[$dir] )) && offsets["$dir"]=0
        (( size == offsets[$dir] )) && continue
        while IFS= read -r line; do
            guard_line "$dir" "$line"
        done < <(tail -c +"$(( offsets[$dir] + 1 ))" "$log" | head -c $(( size - offsets[$dir] )) | tail -c 524288 |
            grep -aE 'lost connection|Disconnecting|logged in with entity|\$\{' | cut -c1-2000 | tr -d '\r\000')
        offsets["$dir"]=$size
    done
}

guard_discover() {
    local dir port rcon ports=" " closed=" "
    dirs=()
    for dir in "$servers_root"/servers/*/*/; do
        [ -d "$dir" ] && dirs+=("${dir%/}")
    done
    while IFS=$'\t' read -r _ _ _ _ dir; do
        [ -d "$dir" ] && [[ " ${dirs[*]} " != *" $dir "* ]] && dirs+=("$dir")
    done < <(cat "$servers_dat" 2>/dev/null)
    for dir in "${dirs[@]}"; do
        [ -f "$dir/server.properties" ] || continue
        port=$(sed -nE 's/^server-port=([0-9]{1,5})\r?$/\1/p' "$dir/server.properties" | head -n 1)
        port="${port:-25565}"
        [[ "$ports" == *" $port "* ]] || (( 10#$port < 1024 || 10#$port > 65535 )) || ports+="$port "
        grep -q '^enable-rcon=true' "$dir/server.properties" || continue
        rcon=$(sed -nE 's/^rcon\.port=([0-9]{1,5})\r?$/\1/p' "$dir/server.properties" | head -n 1)
        rcon="${rcon:-25575}"
        [[ "$closed" == *" $rcon "* ]] || (( 10#$rcon < 1024 || 10#$rcon > 65535 )) || closed+="$rcon "
    done
    nft list set inet mcsm ports >/dev/null 2>&1 || { guard_rules || return; last_ports=""; }
    [ "$last_ports" = "$ports|$closed" ] && return
    {
        echo "flush set inet mcsm ports"
        echo "flush set inet mcsm closed"
        for port in $ports; do echo "add element inet mcsm ports { $port }"; done
        for port in $closed; do echo "add element inet mcsm closed { $port }"; done
    } | nft -f - && last_ports="$ports|$closed" && echo "protecting ports$ports"
}

guard_rules() {
    nft -f - <<'NFT'
table inet mcsm
delete table inet mcsm
table inet mcsm {
    set ports { type inet_service; }
    set closed { type inet_service; }
    set banned4 { type ipv4_addr; flags timeout; }
    set banned6 { type ipv6_addr; flags timeout; }
    set rate4 { type ipv4_addr; size 65535; flags dynamic,timeout; timeout 2m; }
    set rate6 { type ipv6_addr; size 65535; flags dynamic,timeout; timeout 2m; }
    set open4 { type ipv4_addr; size 65535; flags dynamic; }
    set open6 { type ipv6_addr; size 65535; flags dynamic; }
    chain input {
        type filter hook input priority filter - 10; policy accept;
        iifname "tailscale0" accept
        ip saddr { 127.0.0.1, 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16 } accept
        ip6 saddr { ::1, fe80::/10, fc00::/7 } accept
        tcp dport @closed counter drop
        meta l4proto { tcp, udp } th dport @ports jump game
    }
    chain game {
        ip saddr @banned4 counter drop
        ip6 saddr @banned6 counter drop
        meta l4proto udp accept
        ct state invalid counter drop
        ct state != new accept
        tcp flags & (fin | syn | rst | ack) != syn accept
        add @rate4 { ip saddr limit rate over 30/minute burst 20 packets } counter drop
        add @rate6 { ip6 saddr limit rate over 30/minute burst 20 packets } counter drop
        add @open4 { ip saddr ct count over 10 } counter drop
        add @open6 { ip6 saddr ct count over 10 } counter drop
        limit rate over 50/second burst 200 packets counter drop
    }
}
NFT
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    guard_rules || exit 1
    trap 'nft delete table inet mcsm; exit 0' TERM INT
    for (( tick = 0; ; tick++ )); do
        (( tick % 5 == 0 )) && guard_discover
        (( tick % 30 == 0 )) && strikes=()
        guard_scan
        sleep 2 &
        wait $!
    done
fi
