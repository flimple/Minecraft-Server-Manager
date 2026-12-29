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
    local loader="$1" mc_version="$2" query="$3"
    modrinth_request search -G \
        --data-urlencode "query=$query" \
        --data-urlencode "facets=[[\"project_type:mod\"],[\"categories:$loader\"],[\"versions:$mc_version\"],[\"server_side:required\",\"server_side:optional\"]]" \
        --data-urlencode "limit=10"
}

# Prints the newest compatible version, preferring stable releases over betas.
modrinth_best_version() {
    local loader="$1" mc_version="$2" project="$3"
    modrinth_request "project/$project/version" -G \
        --data-urlencode "loaders=[\"$loader\"]" \
        --data-urlencode "game_versions=[\"$mc_version\"]" |
        jq -ce '(map(select(.version_type == "release")) + .)[0] // empty'
}

# Prints one version per line : the mod itself, then every required dependency.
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
                'select((.loaders | index($l)) and (.game_versions | index($v)))')
        fi
        # Authors often pin a build made for another game version.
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

# Runs in a subshell so that the trap always removes the partial downloads.
modrinth_install() (
    server_dir="$1" loader="$2" mc_version="$3" project="$4"
    mods_dir="$server_dir/mods"

    echo "Resolving the mod and its dependencies.."
    resolved=$(modrinth_resolve "$loader" "$mc_version" "$project") || return 1
    mapfile -t versions <<< "$resolved"

    mkdir -p "$mods_dir" || return 1
    tmp_dir=$(mktemp -d "$mods_dir/.msm.XXXXXX") || return 1
    trap 'rm -rf "$tmp_dir"' EXIT

    # Identify the installed jars by hash, two versions of one mod can stop the server from starting.
    declare -A installed_jar=() installed_date=() installed_ok=() jar_hash=()
    for jar in "$mods_dir"/*.jar; do
        [ -f "$jar" ] || continue
        read -r hash _ < <(sha512sum < "$jar")
        jar_hash["$jar"]="$hash"
    done
    if (( ${#jar_hash[@]} )); then
        printf '%s\n' "${jar_hash[@]}" | jq -Rn '{algorithm: "sha512", hashes: [inputs]}' > "$tmp_dir/hashes.json"
        known=$(modrinth_request version_files -H 'Content-Type: application/json' --data-binary "@$tmp_dir/hashes.json") || return 1
        for jar in "${!jar_hash[@]}"; do
            IFS=$'\t' read -r id date ok < <(jq -r --arg h "${jar_hash[$jar]}" --arg l "$loader" --arg v "$mc_version" '.[$h] // empty
                | [.project_id, .date_published, ((.loaders | index($l)) != null and (.game_versions | index($v)) != null)] | @tsv' <<< "$known") || continue
            installed_jar["$id"]="$jar"
            installed_date["$id"]="$date"
            installed_ok["$id"]="$ok"
        done
    fi

    names=() urls=() hashes=() old_jars=()
    for version in "${versions[@]}"; do
        IFS=$'\t' read -r id date name url hash < <(jq -r '((.files | map(select(.primary)) + .)[0]) as $f
            | [.project_id, .date_published, $f.filename, $f.url, $f.hashes.sha512] | @tsv' <<< "$version")
        if [[ "$name" != *.jar || "$name" == */* || "$name" == .* || "$url" != https://cdn.modrinth.com/* || -z "$hash" ]]; then
            echo "${C_ERR}Modrinth returned an unexpected file ($name). Nothing was installed.${C_OFF}"
            return 1
        fi
        old="${installed_jar[$id]}"
        if [ -n "$old" ] && [ "${installed_ok[$id]}" = "true" ] && [[ ! "${installed_date[$id]}" < "$date" ]]; then
            echo "  = ${old##*/} (already installed)"
            continue
        fi
        # Same file name, but not a file that Modrinth knows.
        [ -z "$old" ] && [ -e "$mods_dir/$name" ] && old="$mods_dir/$name"
        echo "  ${C_OK}+${C_OFF} $name${old:+ (replaces ${old##*/})}"
        names+=("$name") urls+=("$url") hashes+=("$hash") old_jars+=("$old")
    done
    if (( ${#names[@]} == 0 )); then
        echo "${C_OK}Everything is already up to date.${C_OFF}"
        return 0
    fi

    read -r -p "Install the files marked with + ? (y/n) [default: no] : " confirmation
    if [ "${confirmation,,}" != "y" ]; then
        echo "Installation cancelled."
        return 0
    fi

    # Everything is downloaded and verified before the mods folder is touched.
    for i in "${!names[@]}"; do
        echo "Downloading ${names[i]}.."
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

install_mods() {
    local server_dir="" loader="" mc_version="" default_version query results count choice
    local -i cols sel_rc
    local config_file="lib/server/servers_config.json"

    display_sub_title "Mods"

    servers_select --allow-custom --require-mods
    sel_rc=$?
    case "$sel_rc" in
        0)
            server_dir="$SRV_SEL_DIR"
            loader="$SRV_SEL_TYPE"
            mc_version="$SRV_SEL_VERSION"
            echo "${C_OK}Selected:${C_OFF} $SRV_SEL_NAME ($loader $mc_version) at $server_dir"
            ;;
        2)
            read -e -r -p "Server folder (the one containing the server jar) : " server_dir || return 0
            server_dir="${server_dir/#\~/$HOME}"
            if [ -z "$server_dir" ] || [ ! -d "$server_dir" ]; then
                echo "${C_ERR}This server folder doesn't exist.${C_OFF}"
                return 0
            fi

            read -r -p "Mod loader (fabric/forge) [default: fabric] : " loader || return 0
            loader="${loader:-fabric}"
            loader="${loader,,}"
            if [ "$loader" != "fabric" ] && [ "$loader" != "forge" ]; then
                echo "${C_ERR}Only fabric and forge servers can load mods.${C_OFF}"
                return 0
            fi

            default_version=$(jq -r --arg l "$loader" '.[$l].latest_version' "$config_file")
            read -r -p "Minecraft version [default: $default_version] : " mc_version || return 0
            mc_version="${mc_version:-$default_version}"
            if [[ ! "$mc_version" =~ ^[A-Za-z0-9._-]+$ ]]; then
                echo "${C_ERR}This is not a valid minecraft version.${C_OFF}"
                return 0
            fi
            ;;
        *)
            clear
            return 0
            ;;
    esac

    while true; do
        read -r -p "Search a mod on Modrinth [default: go back] : " query || return 0
        if [ -z "$query" ]; then
            clear
            return 0
        fi
        if ! results=$(modrinth_search "$loader" "$mc_version" "$query"); then
            echo "${C_ERR}Could not reach Modrinth.${C_OFF}"
            continue
        fi
        count=$(jq '.hits | length' <<< "$results")
        if (( count == 0 )); then
            echo "No $loader $mc_version server mod matches this search."
            continue
        fi
        cols=$(tput cols 2>/dev/null)
        (( cols == 0 )) && cols=80
        jq -r --arg key "$C_KEY" --arg off "$C_OFF" --argjson cols "$cols" '.hits | to_entries[]
            | (.value.title | gsub("[[:cntrl:]]"; " ")) as $title
            | (.value.description | gsub("[[:cntrl:]]"; " ")) as $text
            | (if (.key + 1) < 10 then "  \(.key + 1). " elif (.key + 1) < 100 then " \(.key + 1). " else "\(.key + 1). " end) as $number
            | "\($key)\($number)\($title)\($off)  \($text[0:([$cols - 7 - ($title | length), 0] | max)])"' <<< "$results"

        read -r -p "Mod number to install [default: search again] : " choice || return 0
        [ -z "$choice" ] && continue
        if [[ ! "$choice" =~ ^[1-9][0-9]?$ ]] || (( choice > count )); then
            echo "${C_ERR}This is not one of the listed numbers.${C_OFF}"
            continue
        fi
        modrinth_install "$server_dir" "$loader" "$mc_version" "$(jq -r --argjson i "$choice" '.hits[$i - 1].project_id' <<< "$results")"
    done
}