#!/bin/bash
source "$(dirname "$0")/common.sh"
_install_fetch() {
    [ "$1" = -o ] || case "$*" in
        *neoforged/neoforge) echo '{"versions":["0.25w14craftmine.1","20.2.9","21.0.5","21.1.9","21.1.10","21.1.11-beta","21.10.3","26.1.0.0-alpha.1+snapshot-1","26.4.0.2-beta","26.4.1.8-beta","26.4.1.10-beta"]}' ;;
        *neoforged/forge) echo '{"versions":["1.20.1-47.1.99","1.20.1-47.1.106","47.1.82"]}' ;;
        *quilt*loader*) echo '[{"loader":{"version":"0.20.0-beta.9"}},{"loader":{"version":"0.9.1"}},{"loader":{"version":"0.19.2"}}]' ;;
        *papermc*builds) echo "[{\"channel\":\"ALPHA\",\"downloads\":{\"server:default\":{\"url\":\"https://fill-data.papermc.io/new\",\"checksums\":{\"sha256\":\"$(printf new | sha256sum | cut -d' ' -f1)\"}}}},{\"channel\":\"STABLE\",\"downloads\":{\"server:default\":{\"url\":\"https://fill-data.papermc.io/good\",\"checksums\":{\"sha256\":\"$(printf good | sha256sum | cut -d' ' -f1)\"}}}}]" ;;
        *papermc*) echo '{"versions":{"26.4":["26.4.1","26.4","26.4-rc-1"],"1.21":["1.21.1"]}}' ;;
        *spigotmc*) printf '<a href="1.8.json">\n<a href="1.21.1.json">\n<a href="26.4.json">\n<a href="4344.json">\n<a href="1.14-pre5.json">\n' ;;
    esac
    [ "$1" = -o ] && printf "%s" "${3##*/}" > "$2"
    return 0
}
is() { [ "$1" = "$2" ] || fail "$3: $1"; }
is "$(install_list_versions neoforge | paste -sd' ')" "26.4.1 26.4 1.21.10 1.21.1 1.21 1.20.2 1.20.1" "NeoForge versions"
is "$(install_list_versions paper | paste -sd' ')" "26.4.1 26.4 1.21.1" "Paper versions"
is "$(install_list_versions spigot | paste -sd' ')" "26.4 1.21.1" "Spigot versions"
for pair in 1.21.1=21.1.10 1.21=21.0.5 1.21.10=21.10.3 1.20.1=47.1.106 26.4=26.4.0.2-beta 26.4.1=26.4.1.10-beta 1.19=; do
    is "$(install_latest_loader neoforge "${pair%%=*}")" "${pair#*=}" "NeoForge for ${pair%%=*}"
done
is "$(install_latest_loader quilt 1.21.1)" 0.19.2 "Quilt loader"

make pap paper 41095
pap="$root/paper/pap"
[ -d "$pap/plugins" ] && [ ! -e "$pap/mods" ] || fail "the plugins folder"
install_server_files "$pap" paper 1.21.1 && is "$(< "$pap/server.jar")" good "Paper build"
make qui quilt 41096
touch "$root/quilt/qui/quilt-server-launch.jar"
is "$(_open_srv_find_jar "$root/quilt/qui")" quilt-server-launch.jar "Quilt launcher"
mkdir -p "$root/quilt/qui/libraries/org/quiltmc/quilt-loader/0.19.2"
is "$(_modpack_loader "$root/quilt/qui" quilt 1.21.1)" 0.19.2 "loader of an installed Quilt server"

modrinth_request() { printf '%s\n' "$*"; }
[[ "$(modrinth_search paper 1.21.1 x)" == *'"project_type:plugin"'*'"categories:paper","categories:spigot","categories:bukkit"'* ]] || fail "plugin search"
[[ "$(modrinth_search quilt 1.21.1 x)" == *'"project_type:mod"'*'"categories:quilt","categories:fabric"'* ]] || fail "Quilt search"

accounts_set_password bob password1
accounts_toggle_perm bob "$pap" mods
DASH_USER=bob
dash_allows Plugins "$pap" || fail "the mods permission does not cover plugins"
DASH_USER=""
echo "OK"
