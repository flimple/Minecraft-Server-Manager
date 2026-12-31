#!/bin/bash
MODRINTH_API="https://api.modrinth.com/v2"
MODRINTH_AGENT="minecraft-mod-installer/1.0"

modrinth_request() {
    local path="$1"
    shift
    curl -fsS --proto '=https' --retry 2 --connect-timeout 10 --max-time 60 -A "$MODRINTH_AGENT" "$@" "$MODRINTH_API/$path"
}

modrinth_download() {
    curl -fsSL --proto '=https' --retry 2 --connect-timeout 10 -A "$MODRINTH_AGENT" -o "$2" "$1"
}

mods_supported() { [[ "$1" =~ ^(fabric|forge|neoforge|quilt|paper|spigot)$ ]]; }

mods_folder() {
    if [[ "$1" =~ ^(paper|spigot)$ ]]; then printf plugins; else printf mods; fi
}

mods_loaders() {
    case "$1" in
        quilt)    echo '["quilt","fabric"]' ;;
        paper)    echo '["paper","spigot","bukkit"]' ;;
        spigot)   echo '["spigot","bukkit"]' ;;
        neoforge) if [ "$2" = 1.20.1 ]; then echo '["neoforge","forge"]'; else echo '["neoforge"]'; fi ;;
        *)        echo "[\"$1\"]" ;;
    esac
}

modrinth_search() {
    local loader="$1" mc_version="$2" query="$3" limit="${4:-20}" kind='["project_type:mod"],["server_side:required","server_side:optional"]'
    [ "$(mods_folder "$loader")" = plugins ] && kind='["project_type:plugin"]'
    modrinth_request search -G \
        --data-urlencode "query=$query" \
        --data-urlencode "facets=[$kind,$(mods_loaders "$loader" "$mc_version" | jq -c 'map("categories:" + .)'),[\"versions:$mc_version\"]]" \
        --data-urlencode "limit=$limit"
}

modrinth_best_version() {
    local loader="$1" mc_version="$2" project="$3"
    modrinth_request "project/$project/version" -G \
        --data-urlencode "loaders=$(mods_loaders "$loader" "$mc_version")" \
        --data-urlencode "game_versions=[\"$mc_version\"]" |
        jq -ce '(map(select(.version_type == "release")) + .)[0] // empty'
}

modrinth_resolve() {
    local loader="$1" mc_version="$2" project pinned file_name version
    local queue=("$3 - -")
    local -A seen=()

    while (( ${#queue[@]} )); do
        read -r project pinned file_name <<< "${queue[0]}"
        queue=("${queue[@]:1}")
        [ -n "${seen[$project]}" ] && continue

        if [ "$project" = "-" ] && [ "$pinned" = "-" ]; then
            echo "${C_ERR}Warning : '$file_name' is required but is not on Modrinth, install it manually.${C_OFF}" >&2
            continue
        fi

        version=""
        if [ "$pinned" != "-" ]; then
            version=$(modrinth_request "version/$pinned" | jq -ce --argjson l "$(mods_loaders "$loader" "$mc_version")" --arg v "$mc_version" \
                'select(any(.loaders[]; IN($l[])) and (.game_versions | index($v)))' 2>/dev/null)
        fi
        if [ -z "$version" ] && [ "$project" != "-" ]; then
            version=$(modrinth_best_version "$loader" "$mc_version" "$project")
        fi
        if [ -z "$version" ]; then
            echo "${C_ERR}Could not get a $loader $mc_version version of the project '$project' (version '$pinned').${C_OFF}" >&2
            return 1
        fi

        project=$(jq -r '.project_id' <<< "$version")
        [ -n "${seen[$project]}" ] && continue
        seen["$project"]=1
        echo "$version"

        mapfile -t -O "${#queue[@]}" queue < <(jq -r '.dependencies[] | select(.dependency_type == "required")
            | "\(.project_id // "-") \(.version_id // "-") \(.file_name // "-")"' <<< "$version")
    done
}

_mods_render_server_box() {
    local srv_name="$1" loader="$2" mc_version="$3" srv_dir="$4" srv_port="${5:-}"
    local info="${loader} ${mc_version}"
    [ -n "$srv_port" ] && info="${info} (:${srv_port})"

    open_box
    box_row "server" "$srv_name"
    box_row "loader/ver" "$info"
    [ -n "$DASH_USER" ] || box_row "path" "$srv_dir"
    close_box
}

modrinth_install() (
    server_dir="$1" loader="$2" mc_version="$3" project="$4"
    srv_name="${5:-${server_dir##*/}}"
    srv_port="${6:-}"
    mods_dir="$server_dir/$(mods_folder "$loader")"

    ui_clear
    display_sub_title "Review Mod"
    _mods_render_server_box "$srv_name" "$loader" "$mc_version" "$server_dir" "$srv_port"
    ui_spin "Finding the mod and its dependencies" modrinth_resolve "$loader" "$mc_version" "$project" || return 1
    mapfile -t versions <<< "$UI_OUT"

    mkdir -p "$mods_dir" || return 1
    tmp_dir=$(mktemp -d "$mods_dir/.msm.XXXXXX") || return 1
    trap 'rm -rf "$tmp_dir"' EXIT

    declare -A installed_jar=() installed_date=() installed_ok=() jar_hash=()
    for jar in "$mods_dir"/*.jar; do
        [ -f "$jar" ] || continue
        read -r hash _ < <(sha512sum < "$jar")
        jar_hash["$jar"]="$hash"
    done
    if (( ${#jar_hash[@]} )); then
        printf '%s\n' "${jar_hash[@]}" | jq -Rn '{algorithm: "sha512", hashes: [inputs]}' > "$tmp_dir/hashes.json"
        known=$(modrinth_request version_files -H 'Content-Type: application/json' --data-binary "@$tmp_dir/hashes.json" 2>/dev/null) || known="{}"
        for jar in "${!jar_hash[@]}"; do
            IFS=$'\t' read -r id date ok < <(jq -r --arg h "${jar_hash[$jar]}" --argjson l "$(mods_loaders "$loader" "$mc_version")" --arg v "$mc_version" '.[$h] // empty
                | [.project_id, .date_published, (any(.loaders[]; IN($l[])) and (.game_versions | index($v)) != null)] | @tsv' <<< "$known") || continue
            installed_jar["$id"]="$jar"
            installed_date["$id"]="$date"
            installed_ok["$id"]="$ok"
        done
    fi

    names=() urls=() hashes=() old_jars=() dep_lines=()
    local v_idx=0
    for version in "${versions[@]}"; do
        IFS=$'\t' read -r id date name url hash ver_num < <(jq -r '((.files | map(select(.primary)) + .)[0]) as $f
            | [.project_id, .date_published, $f.filename, $f.url, $f.hashes.sha512, (.version_number // "")] | @tsv' <<< "$version")
        if [[ "$name" != *.jar || "$name" == */* || "$name" == .* || "$url" != https://cdn.modrinth.com/* || -z "$hash" ]]; then
            echo "${C_ERR}Modrinth returned an unexpected file ($name). Nothing was installed.${C_OFF}"
            return 1
        fi

        old="${installed_jar[$id]}"
        status="new"
        if [ -n "$old" ] && [ "${installed_ok[$id]}" = "true" ] && [[ ! "${installed_date[$id]}" < "$date" ]]; then
            status="up-to-date"
        else
            [ -z "$old" ] && [ -e "$mods_dir/$name" ] && old="$mods_dir/$name"
            [ -n "$old" ] && status="replaces ${old##*/}"
            names+=("$name") urls+=("$url") hashes+=("$hash") old_jars+=("$old")
        fi

        if (( v_idx == 0 )); then
            main_line="$name ($ver_num) [$status]"
        else
            dep_lines+=("$name ($ver_num) [$status]")
        fi
        ((v_idx++))
    done

    ui_clear
    display_sub_title "Review Mod"
    _mods_render_server_box "$srv_name" "$loader" "$mc_version" "$server_dir" "$srv_port"
    echo "  ${C_KEY}Selected mod:${C_OFF} $main_line"
    echo "  ${C_KEY}Required dependencies (${#dep_lines[@]}):${C_OFF}"
    if (( ${#dep_lines[@]} == 0 )); then
        echo "    (none)"
    else
        local d
        for d in "${dep_lines[@]}"; do
            echo "    - $d"
        done
    fi
    echo ""

    if (( ${#names[@]} == 0 )); then
        echo "${C_OK}Everything is already up to date.${C_OFF}"
        return 0
    fi

    if ! nav_confirm_yn "Install mod & dependencies?"; then
        echo "Installation cancelled."
        return 0
    fi

    for i in "${!names[@]}"; do
        if ! ui_spin "Downloading ${names[i]}" modrinth_download "${urls[i]}" "$tmp_dir/${names[i]}" ||
            [ "$(sha512sum < "$tmp_dir/${names[i]}" | cut -d' ' -f1)" != "${hashes[i]}" ]; then
            echo "${C_ERR}The download of ${names[i]} failed. Nothing was installed.${C_OFF}"
            return 1
        fi
    done

    for i in "${!names[@]}"; do
        if [ -n "${old_jars[i]}" ]; then
            mv --backup=numbered "${old_jars[i]}" "${old_jars[i]}.disabled" || return 1
        fi
        mv "$tmp_dir/${names[i]}" "$mods_dir/${names[i]}" || return 1
    done
    echo "${C_OK}Installed ${#names[@]} file(s). Restart the server to load them.${C_OFF}"
)

mods_format_jar_label() {
    local file_name="$1"
    local disabled=0 base name_part ver_part

    if [[ "$file_name" == *.disabled ]]; then
        disabled=1
        base="${file_name%.disabled}"
    else
        base="$file_name"
    fi
    base="${base%.jar}"

    if [[ "$base" =~ ^(.+)-([0-9]+([._+~-][A-Za-z0-9+._~-]+)*)$ ]]; then
        name_part="${BASH_REMATCH[1]}"
        ver_part="${BASH_REMATCH[2]}"
    else
        name_part="$base"
        ver_part=""
    fi

    name_part="${name_part//[-_]/ }"
    name_part=$(printf '%s' "$name_part" | awk '{
        for (i = 1; i <= NF; i++) {
            $i = toupper(substr($i, 1, 1)) substr($i, 2)
        }
        print
    }')

    if [ -n "$ver_part" ]; then
        printf '%s (%s)%s' "$name_part" "$ver_part" "$( (( disabled )) && printf ' [disabled]' )"
    else
        printf '%s%s' "$name_part" "$( (( disabled )) && printf ' [disabled]' )"
    fi
}

_mods_load_results() {
    local results
    ids=() titles=() descs=() note=""
    if ! ui_spin "Searching Modrinth" modrinth_search "$loader" "$mc_version" "$query" 40; then
        note="${C_ERR}Could not reach Modrinth.${C_OFF}"
        return 0
    fi
    results="$UI_OUT"
    mapfile -t ids    < <(jq -r '.hits[].project_id' <<< "$results")
    mapfile -t titles < <(jq -r '.hits[].title | gsub("[[:cntrl:]]"; " ")' <<< "$results")
    mapfile -t descs  < <(jq -r '.hits[].description | gsub("[[:cntrl:]]"; " ")' <<< "$results")
    (( ${#ids[@]} )) || note="No $loader $mc_version server $(mods_folder "$loader") matched '$query'."
}

_mods_load_installed() {
    local file
    installed=()
    for file in "$server_dir/$(mods_folder "$loader")"/*.jar*; do
        [[ "$file" =~ \.jar(\.disabled)?$ ]] && [ -f "$file" ] && installed+=("$file")
    done
}

mods_toggle() {
    local file="$1" target
    if [[ "$file" == *.disabled ]]; then target="${file%.disabled}"; else target="$file.disabled"; fi
    [ -e "$target" ] && return 1
    mv -- "$file" "$target"
}

_mods_render_browser() {
    local -i i end
    local label desc

    display_sub_title "$title"
    _mods_render_server_box "$srv_name" "$loader" "$mc_version" "$server_dir" "$srv_port"
    if [ "$tab" = discovery ]; then
        printf '  %s Discover %s  Installed (%d)    %s%s%s\n\n' "$C_SEL" "$C_OFF" "${#installed[@]}" "$C_DIM" \
            "$([ -n "$query" ] && printf 'results for "%s"' "$query" || printf 'most relevant %s' "${title,,}")" "$C_OFF"
    else
        printf '  Discover  %s Installed (%d) %s\n\n' "$C_SEL" "${#installed[@]}" "$C_OFF"
    fi

    end=$(( page * per_page + per_page < count ? page * per_page + per_page : count ))
    for (( i = page * per_page; i < end; i++ )); do
        if [ "$tab" = discovery ]; then
            label="${titles[i]}" desc="${descs[i]}"
        else
            label=$(mods_format_jar_label "${installed[i]##*/}")
            desc="● on"
            [[ "$label" == *" [disabled]" ]] && desc="○ off"
            label="${label% \[disabled\]}"
        fi
        nav_row $(( i + 1 )) "$label" "$desc" $(( i == idx )) 30
    done
    if [ -n "$note" ]; then
        printf '\n  %s\n' "$note"
    elif (( count == 0 )); then
        printf '  No %s are installed yet.\n' "$(mods_folder "$loader")"
    fi

    printf '\n  %sPage %d/%d%s\n' "$C_DIM" $(( page + 1 )) "$pages" "$C_OFF"
    if [ "$tab" = discovery ]; then
        nav_hint "↑↓" move "←→" page Enter install / search Tab installed Esc back
    else
        nav_hint "↑↓" move "←→" page Enter "on/off" / search Tab discover Esc back
    fi
}

mods_browser_menu() {
    local server_dir="$1" loader="$2" mc_version="$3" srv_name="$4" srv_port="$5"
    local title=Mods
    [ "$(mods_folder "$loader")" = plugins ] && title=Plugins
    local tab=discovery query="" note="" key first=1
    local -a ids titles descs installed
    local -i idx=0 page=0 pages=1 per_page=8 count=0

    ui_size
    ui_clear
    display_sub_title "$title"
    _mods_load_results
    while true; do
        _mods_load_installed
        ui_size
        per_page=$(( UI_LINES >= 30 ? 10 : UI_LINES - 14 ))
        (( per_page < 3 )) && per_page=3
        if [ "$tab" = discovery ]; then count=${#ids[@]}; else count=${#installed[@]}; fi
        (( idx < count )) || idx=$(( count > 0 ? count - 1 : 0 ))
        pages=$(( count > 0 ? (count + per_page - 1) / per_page : 1 ))
        page=$(( idx / per_page ))
        ui_paint "$(_mods_render_browser)" "$first"
        first=""

        key=$(nav_read_key)
        case "$key" in
            ESC) return 0 ;;
            TAB)
                if [ "$tab" = discovery ]; then tab=installed; else tab=discovery; fi
                idx=0 note=""
                ;;
            /)
                echo ""
                ui_ask "Search (blank for the most relevant ${title,,})"
                query="$REPLY" tab=discovery idx=0
                _mods_load_results
                ;;
            UP)   (( count )) && idx=$(( (idx - 1 + count) % count )) ;;
            DOWN) (( count )) && idx=$(( (idx + 1) % count )) ;;
            RIGHT|n|']') idx=$(( ((page + 1) % pages) * per_page )) ;;
            LEFT|p|'[')  idx=$(( ((page - 1 + pages) % pages) * per_page )) ;;
            ENTER)
                (( count )) || continue
                note=""
                if [ "$tab" = discovery ]; then
                    modrinth_install "$server_dir" "$loader" "$mc_version" "${ids[idx]}" "$srv_name" "$srv_port"
                    ui_pause
                elif mods_toggle "${installed[idx]}"; then
                    note="Restart the server to apply the change."
                else
                    note="${C_ERR}Could not switch it, the other version of this file already exists.${C_OFF}"
                fi
                ;;
        esac
    done
}

install_mods() {
    local server_dir="${1:-}" loader="${2:-}" mc_version="${3:-}"
    local srv_name="${4:-}" srv_port="${5:-}"

    if [ -z "$server_dir" ]; then
        servers_select "Mods" mods
        case $? in
            0)
                server_dir="$SRV_SEL_DIR" loader="$SRV_SEL_TYPE" mc_version="$SRV_SEL_VERSION"
                srv_name="$SRV_SEL_NAME" srv_port="$SRV_SEL_PORT"
                ;;
            2)
                echo ""
                ui_ask "Server folder (the one with the server jar)"
                server_dir="${REPLY/#\~/$HOME}"
                if [ -z "$server_dir" ] || [ ! -d "$server_dir" ]; then
                    ui_err "This folder doesn't exist."
                    ui_pause
                    return 0
                fi
                server_dir=$(realpath -- "$server_dir")
                ui_ask "Server type (fabric, forge, neoforge, quilt, paper or spigot)" fabric
                loader="${REPLY,,}"
                if ! mods_supported "$loader"; then
                    ui_err "That is not one of these types."
                    ui_pause
                    return 0
                fi
                ;;
            *) return 0 ;;
        esac
    fi

    if [ -z "$mc_version" ] || [ "$mc_version" = unknown ]; then
        echo ""
        ui_ask "Minecraft version of this server" "$(jq -r --arg l "$loader" '.[$l].latest_version' "$SERVERS_CONFIG")"
        mc_version="$REPLY"
    fi
    mods_browser_menu "$server_dir" "$loader" "$mc_version" "${srv_name:-${server_dir##*/}}" "$srv_port"
}
