#!/bin/bash
MODRINTH_API="https://api.modrinth.com/v2"
MODRINTH_AGENT="minecraft-mod-installer/1.0"

# Usage: modrinth_request <api path> [extra curl args]
modrinth_request() {
    local path="$1"
    shift
    curl -fsS --proto '=https' --retry 2 --connect-timeout 10 --max-time 60 -A "$MODRINTH_AGENT" "$@" "$MODRINTH_API/$path"
}

modrinth_download() {
    curl -fsSL --proto '=https' --retry 2 --connect-timeout 10 -A "$MODRINTH_AGENT" -o "$2" "$1"
}

modrinth_search() {
    local loader="$1" mc_version="$2" query="$3" limit="${4:-20}"
    modrinth_request search -G \
        --data-urlencode "query=$query" \
        --data-urlencode "facets=[[\"project_type:mod\"],[\"categories:$loader\"],[\"versions:$mc_version\"],[\"server_side:required\",\"server_side:optional\"]]" \
        --data-urlencode "limit=$limit"
}

# Prints the newest compatible version, preferring stable releases over betas.
modrinth_best_version() {
    local loader="$1" mc_version="$2" project="$3"
    modrinth_request "project/$project/version" -G \
        --data-urlencode "loaders=[\"$loader\"]" \
        --data-urlencode "game_versions=[\"$mc_version\"]" |
        jq -ce '(map(select(.version_type == "release")) + .)[0] // empty'
}

# Prints one version JSON per line: the mod itself, then every required dependency.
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
            version=$(modrinth_request "version/$pinned" | jq -ce --arg l "$loader" --arg v "$mc_version" \
                'select((.loaders | index($l)) and (.game_versions | index($v)))' 2>/dev/null)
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

# Reads a single key/arrow/WASD/Enter event.
# Echoes: UP | DOWN | ENTER | ESC | CHAR
_mods_read_key() {
    local key seq
    IFS= read -rsn1 key || { printf 'ESC\n'; return 0; }

    if [[ "$key" == $'\x1b' ]]; then
        IFS= read -rsn2 -t 0.05 seq || seq=""
        case "$seq" in
            '[A'|'OA') printf 'UP\n' ;;
            '[B'|'OB') printf 'DOWN\n' ;;
            *)         printf 'ESC\n' ;;
        esac
        return 0
    fi

    case "$key" in
        ''|$'\n'|$'\r') printf 'ENTER\n' ;;
        'w'|'W'|'k'|'K') printf 'UP\n' ;;
        's'|'S'|'j'|'J') printf 'DOWN\n' ;;
        'q'|'Q')         printf 'ESC\n' ;;
        *)               printf '%s\n' "$key" ;;
    esac
}

_mods_render_server_box() {
    local srv_name="$1" loader="$2" mc_version="$3" srv_dir="$4" srv_port="${5:-}"
    local info="${loader} ${mc_version}"
    [ -n "$srv_port" ] && info="${info} (:${srv_port})"

    open_box
    box_row "server" "$srv_name"
    box_row "loader/ver" "$info"
    box_row "path" "$srv_dir"
    close_box
}

# Interactive list selector using arrow keys or WASD + Enter.
# Sets MOD_PICK_ID, MOD_PICK_TITLE, MOD_PICK_SLUG. Returns 0 on select, 1 on cancel/re-search.
_mods_pick_result() {
    local results_json="$1" srv_name="$2" loader="$3" mc_version="$4" srv_dir="$5" query="$6" srv_port="$7"
    local -a ids=() titles=() slugs=() descs=()
    local -i count idx=0 top=0 visible=12 cols key_rc
    local key

    mapfile -t ids    < <(jq -r '.hits[].project_id' <<< "$results_json")
    mapfile -t slugs  < <(jq -r '.hits[].slug // ""' <<< "$results_json")
    mapfile -t titles < <(jq -r '.hits[].title | gsub("[[:cntrl:]]"; " ")' <<< "$results_json")
    mapfile -t descs  < <(jq -r '.hits[].description | gsub("[[:cntrl:]]"; " ")' <<< "$results_json")
    count=${#ids[@]}
    (( count == 0 )) && return 1

    while true; do
        clear
        display_sub_title "Mods"
        _mods_render_server_box "$srv_name" "$loader" "$mc_version" "$srv_dir" "$srv_port"
        printf '  %sSearch:%s %s  (%d results)\n\n' "$C_KEY" "$C_OFF" "$query" "$count"

        cols=$(tput cols 2>/dev/null)
        (( cols == 0 )) && cols=80

        if (( idx < top )); then
            top=$idx
        elif (( idx >= top + visible )); then
            top=$((idx - visible + 1))
        fi
        local end=$((top + visible))
        (( end > count )) && end=$count

        local i marker line_title line_desc max_desc
        for (( i = top; i < end; i++ )); do
            max_desc=$((cols - 14 - ${#titles[i]}))
            (( max_desc < 10 )) && max_desc=10
            line_desc="${descs[i]:0:max_desc}"
            if (( i == idx )); then
                printf '  %s> %2d. %s%s  %s\n' "$C_OK" "$((i + 1))" "${titles[i]}" "$C_OFF" "$line_desc"
            else
                printf '    %s%2d.%s %s  %s\n' "$C_KEY" "$((i + 1))" "$C_OFF" "${titles[i]}" "$line_desc"
            fi
        done

        printf '\n  %s[↑/↓ or W/S]%s move   %s[Enter]%s inspect & dependencies   %s[Esc/Q]%s new search\n' \
            "$C_KEY" "$C_OFF" "$C_KEY" "$C_OFF" "$C_KEY" "$C_OFF"

        key=$(nav_read_key)
        case "$key" in
            UP)
                if (( idx > 0 )); then ((idx--)); else idx=$((count - 1)); fi
                ;;
            DOWN)
                if (( idx < count - 1 )); then ((idx++)); else idx=0; fi
                ;;
            ENTER)
                MOD_PICK_ID="${ids[idx]}"
                MOD_PICK_TITLE="${titles[idx]}"
                MOD_PICK_SLUG="${slugs[idx]}"
                return 0
                ;;
            ESC)
                return 1
                ;;
        esac
    done
}

# Yes/No selector using arrow keys or WASD + Enter (also supports y/n).
# Returns 0 for Yes, 1 for No.
_mods_confirm_yn() {
    local -i choice=0 # 0 = Yes, 1 = No
    local key

    while true; do
        if (( choice == 0 )); then
            printf '\r  Install mod & dependencies?   %s[ Yes ]%s    No     (↑/↓ or W/S + Enter, y/n)' "$C_OK" "$C_OFF"
        else
            printf '\r  Install mod & dependencies?     Yes     %s[ No ]%s   (↑/↓ or W/S + Enter, y/n)' "$C_ERR" "$C_OFF"
        fi

        key=$(_mods_read_key)
        case "$key" in
            UP|DOWN)
                choice=$((!choice))
                ;;
            ENTER)
                echo ""
                return $choice
                ;;
            'y'|'Y')
                echo ""
                return 0
                ;;
            'n'|'N'|ESC)
                echo ""
                return 1
                ;;
        esac
    done
}

# Runs in a subshell so that the trap always removes the partial downloads.
modrinth_install() (
    server_dir="$1" loader="$2" mc_version="$3" project="$4"
    srv_name="${5:-${server_dir##*/}}"
    srv_port="${6:-}"
    mods_dir="$server_dir/mods"

    clear
    display_sub_title "Review Mod"
    _mods_render_server_box "$srv_name" "$loader" "$mc_version" "$server_dir" "$srv_port"
    echo "  Resolving mod and required dependencies..."

    resolved=$(modrinth_resolve "$loader" "$mc_version" "$project") || return 1
    mapfile -t versions <<< "$resolved"

    mkdir -p "$mods_dir" || return 1
    tmp_dir=$(mktemp -d "$mods_dir/.msm.XXXXXX") || return 1
    trap 'rm -rf "$tmp_dir"' EXIT

    # Identify installed jars by SHA-512 hash.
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
            IFS=$'\t' read -r id date ok < <(jq -r --arg h "${jar_hash[$jar]}" --arg l "$loader" --arg v "$mc_version" '.[$h] // empty
                | [.project_id, .date_published, ((.loaders | index($l)) != null and (.game_versions | index($v)) != null)] | @tsv' <<< "$known") || continue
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

    clear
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

    # Download and verify SHA-512 before mutating mods/.
    for i in "${!names[@]}"; do
        echo "Downloading ${names[i]}..."
        if ! modrinth_download "${urls[i]}" "$tmp_dir/${names[i]}" ||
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
    echo "${C_OK}Installed ${#names[@]} file(s) in $mods_dir. Restart the server to load them.${C_OFF}"
)

# Formats a mod jar filename into a readable display name and state.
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

    # Split trailing version segment when present (e.g. fabric-api-0.115.0+1.21.4 -> fabric-api (0.115.0+1.21.4))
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

mods_list_formatted() {
    local server_dir="$1"
    local mods_dir="$server_dir/mods"
    local -a jars=()
    local f label

    echo "  ${C_KEY}Installed mods:${C_OFF}"
    if [ ! -d "$mods_dir" ]; then
        echo "    (no mods folder)"
        return 0
    fi

    shopt -s nullglob
    jars=("$mods_dir"/*.jar "$mods_dir"/*.jar.disabled)
    shopt -u nullglob

    if (( ${#jars[@]} == 0 )); then
        echo "    (none)"
        return 0
    fi

    for f in "${jars[@]}"; do
        [ -f "$f" ] || continue
        label=$(mods_format_jar_label "${f##*/}")
        if [[ "$f" == *.disabled ]]; then
            printf '    - %s%s%s\n' "$C_ERR" "$label" "$C_OFF"
        else
            printf '    - %s%s%s\n' "$C_OK" "$label" "$C_OFF"
        fi
    done
}

# Interactive browser with Tab switching between Discovery (paged) and Installed mods.
mods_browser_menu() {
    local results_json="$1" srv_name="$2" loader="$3" mc_version="$4" server_dir="$5" query="$6" srv_port="$7"
    local -a ids=() slugs=() titles=() descs=() installed_files=()
    local -i total_hits=0 page=0 per_page=8 total_pages=1 idx=0
    local tab="discovery" key

    mapfile -t ids    < <(jq -r '.hits[].project_id' <<< "$results_json")
    mapfile -t slugs  < <(jq -r '.hits[].slug // ""' <<< "$results_json")
    mapfile -t titles < <(jq -r '.hits[].title | gsub("[[:cntrl:]]"; " ")' <<< "$results_json")
    mapfile -t descs  < <(jq -r '.hits[].description | gsub("[[:cntrl:]]"; " ")' <<< "$results_json")
    total_hits=${#ids[@]}
    (( total_hits > 0 )) && total_pages=$(( (total_hits + per_page - 1) / per_page ))

    while true; do
        clear
        display_sub_title "Mods"
        _mods_render_server_box "$srv_name" "$loader" "$mc_version" "$server_dir" "$srv_port"

        if [ "$tab" = "discovery" ]; then
            printf '  %sTab:%s [Discovery]  Installed   |  %sSearch:%s %s  (Page %d/%d)\n\n' \
                "$C_KEY" "$C_OFF" "$C_KEY" "$C_OFF" "$query" "$((page + 1))" "$total_pages"

            local start=$((page * per_page))
            local end=$((start + per_page))
            (( end > total_hits )) && end=$total_hits
            local page_len=$((end - start))
            if (( page_len <= 0 )); then
                page=0
                start=0
                end=$(( per_page < total_hits ? per_page : total_hits ))
                page_len=$((end - start))
            fi
            if (( idx < start || idx >= end )); then
                idx=$start
            fi

            local i cols="${COLUMNS:-0}" max_desc
            if (( cols <= 0 )); then
                cols=$(tput cols 2>/dev/null || echo 80)
            fi
            (( cols <= 0 )) && cols=80
            for (( i = start; i < end; i++ )); do
                max_desc=$((cols - 18 - ${#titles[i]}))
                (( max_desc < 10 )) && max_desc=10
                if (( i == idx )); then
                    printf '  %s> %2d. %s%s  %s\n' "$C_OK" "$((i + 1))" "${titles[i]}" "$C_OFF" "${descs[i]:0:max_desc}"
                else
                    printf '    %s%2d.%s %s  %s\n' "$C_KEY" "$((i + 1))" "$C_OFF" "${titles[i]}" "${descs[i]:0:max_desc}"
                fi
            done

            printf '\n  %s[↑/↓]%s move  %s[←/→ or n/p]%s page  %s[Tab]%s installed  %s[Enter]%s install  %s[Esc/Q]%s back\n' \
                "$C_KEY" "$C_OFF" "$C_KEY" "$C_OFF" "$C_KEY" "$C_OFF" "$C_KEY" "$C_OFF" "$C_KEY" "$C_OFF"

            key=$(nav_read_key 0.05)
            case "$key" in
                UP)
                    if (( idx > start )); then
                        idx=$((idx - 1))
                    else
                        idx=$((end - 1))
                    fi
                    ;;
                DOWN)
                    if (( idx + 1 < end )); then
                        idx=$((idx + 1))
                    else
                        idx=$start
                    fi
                    ;;
                'n'|'N'|']')
                    page=$(( (page + 1) % total_pages ))
                    idx=$((page * per_page))
                    ;;
                'p'|'P'|'[')
                    page=$(( (page - 1 + total_pages) % total_pages ))
                    idx=$((page * per_page))
                    ;;
                TAB)
                    tab="installed"
                    idx=0
                    ;;
                ENTER)
                    MOD_PICK_ID="${ids[idx]}"
                    MOD_PICK_TITLE="${titles[idx]}"
                    MOD_PICK_SLUG="${slugs[idx]}"
                    modrinth_install "$server_dir" "$loader" "$mc_version" "$MOD_PICK_ID" "$srv_name" "$srv_port"
                    read -r -p "Press Enter to continue..." _ || return 0
                    ;;
                ESC)
                    return 0
                    ;;
            esac
        else
            printf '  %sTab:%s  Discovery  [Installed]\n\n' "$C_KEY" "$C_OFF"
            installed_files=()
            if [ -d "$server_dir/mods" ]; then
                shopt -s nullglob
                installed_files=("$server_dir/mods"/*.jar "$server_dir/mods"/*.jar.disabled)
                shopt -u nullglob
            fi

            local inst_count=${#installed_files[@]}
            local inst_pages=$(( inst_count > 0 ? (inst_count + per_page - 1) / per_page : 1 ))
            local start=$((page * per_page))
            local end=$((start + per_page))
            (( end > inst_count )) && end=$inst_count

            if (( inst_count == 0 )); then
                echo "  (no mods installed yet)"
            else
                local i label
                for (( i = start; i < end; i++ )); do
                    label=$(declare -F mods_format_jar_label >/dev/null 2>&1 && mods_format_jar_label "${installed_files[i]##*/}" || printf '%s' "${installed_files[i]##*/}")
                    if [[ "${installed_files[i]}" == *.disabled ]]; then
                        printf '  %s- %s%s\n' "$C_ERR" "$label" "$C_OFF"
                    else
                        printf '  %s- %s%s\n' "$C_OK" "$label" "$C_OFF"
                    fi
                done
                printf '\n  Page %d/%d\n' "$((page + 1))" "$inst_pages"
            fi

            printf '\n  %s[Tab]%s discovery  %s[n/p]%s page  %s[Esc/Q]%s back\n' \
                "$C_KEY" "$C_OFF" "$C_KEY" "$C_OFF" "$C_KEY" "$C_OFF"

            key=$(nav_read_key)
            case "$key" in
                TAB)
                    tab="discovery"
                    page=0
                    idx=0
                    ;;
                'n'|'N'|']')
                    (( inst_count > 0 )) && page=$(( (page + 1) % inst_pages ))
                    ;;
                'p'|'P'|'[')
                    (( inst_count > 0 )) && page=$(( (page - 1 + inst_pages) % inst_pages ))
                    ;;
                ESC)
                    return 0
                    ;;
            esac
        fi
    done
}

# Usage: install_mods [server_dir] [loader] [mc_version] [server_name] [server_port]
install_mods() {
    local server_dir="${1:-}" loader="${2:-}" mc_version="${3:-}"
    local srv_name="${4:-}" srv_port="${5:-}"
    local default_version query results count sel_rc
    local config_file="lib/server/servers_config.json"

    display_sub_title "Mods"

    if [ -z "$server_dir" ]; then
        if declare -F servers_select >/dev/null 2>&1; then
            servers_select --allow-custom --require-mods
            sel_rc=$?
            case "$sel_rc" in
                0)
                    server_dir="$SRV_SEL_DIR"
                    loader="$SRV_SEL_TYPE"
                    mc_version="$SRV_SEL_VERSION"
                    srv_name="$SRV_SEL_NAME"
                    srv_port="$SRV_SEL_PORT"
                    ;;
                2)
                    read -e -r -p "Server folder (containing the server jar) : " server_dir || return 0
                    server_dir="${server_dir/#\~/$HOME}"
                    if [ -z "$server_dir" ] || [ ! -d "$server_dir" ]; then
                        echo "${C_ERR}This server folder doesn't exist.${C_OFF}"
                        return 0
                    fi
                    srv_name="${server_dir##*/}"
                    read -r -p "Mod loader (fabric/forge) [default: fabric] : " loader || return 0
                    loader="${loader:-fabric}"
                    loader="${loader,,}"
                    default_version=$(jq -r --arg l "$loader" '.[$l].latest_version' "$config_file")
                    read -r -p "Minecraft version [default: $default_version] : " mc_version || return 0
                    mc_version="${mc_version:-$default_version}"
                    ;;
                *)
                    clear
                    return 0
                    ;;
            esac
        else
            echo "${C_ERR}servers_select is not loaded.${C_OFF}"
            return 1
        fi
    fi

    [ -z "$srv_name" ] && srv_name="${server_dir##*/}"

    while true; do
        clear
        display_sub_title "Mods"
        _mods_render_server_box "$srv_name" "$loader" "$mc_version" "$server_dir" "$srv_port"

        read -r -p "Search mod [blank to go back] : " query || return 0
        if [ -z "$query" ]; then
            clear
            return 0
        fi

        if ! results=$(modrinth_search "$loader" "$mc_version" "$query" 20); then
            echo "${C_ERR}Could not reach Modrinth.${C_OFF}"
            read -r -p "Press Enter to retry..." _ || return 0
            continue
        fi

        count=$(jq '.hits | length' <<< "$results")
        if (( count == 0 )); then
            echo "${C_ERR}No $loader $mc_version server mods matched '$query'.${C_OFF}"
            read -r -p "Press Enter to search again..." _ || return 0
            continue
        fi

        mods_browser_menu "$results" "$srv_name" "$loader" "$mc_version" "$server_dir" "$query" "$srv_port"
    done
}