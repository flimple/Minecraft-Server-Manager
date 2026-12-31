#!/bin/bash
source "$(dirname "$0")/common.sh"
for tool in zip unzip; do command -v $tool > /dev/null || fail "$tool is needed"; done
sha() { printf '%s' "$1" | sha512sum | cut -d' ' -f1; }
modpack_fetch_all() {
    local key eq value url
    while read -r key eq value; do
        value="${value//\"/}"
        if [ "$key" = url ]; then url="$value"; else mkdir -p "$(dirname "$value")"; printf '%s' "${corrupt:-${url##*/}}" > "$value"; fi
    done < "$1"
}
install_server_files() { [ -z "$no_loader" ] && echo "$(_open_srv_meta "$1" loader)" >> "$work/loaders"; }
file() { printf '{"path":"%s","hashes":{"sha512":"%s"},"downloads":["https://cdn.modrinth.com/%s"],"env":{"client":"required","server":"%s"}}' "$1" "$(sha "$2")" "$2" "${3:-required}"; }
pack() {
    local new
    new=$(mktemp -d "$work/pack.XXXXXX")
    mkdir -p "$new/overrides/config" "$new/overrides/world" "$new/server-overrides/config"
    echo pack > "$new/overrides/config/a.txt"; echo server > "$new/server-overrides/config/a.txt"
    echo hacked | tee "$new/overrides/server.properties" "$new/overrides/ops.json" > "$new/overrides/world/level.dat"
    printf '{"formatVersion":1,"game":"minecraft","name":"Pack","versionId":"%s","files":[%s],"dependencies":{"minecraft":"1.21.1","%s":"0.16.5"}}' \
        "$1" "$2" "${3:-fabric-loader}" > "$new/modrinth.index.json"
    (cd "$new" && zip -qr new.zip . && mv new.zip "$work/$1.mrpack")
}
use() { modpack_forget; modpack_open "$work/$1.mrpack" > /dev/null 2>&1; }
mods() { ls "$srv/mods" | tr '\n' ' '; }

make sur fabric 41076
srv="$root/fabric/sur"
mkdir "$srv/world"; echo mine | tee "$srv/world/level.dat" > "$srv/ops.json"
echo own > "$srv/mods/own.jar"
props=$(< "$srv/server.properties")

pack 1 "$(file mods/a-1.jar a1),$(file mods/b.jar b),$(file mods/client.jar c unsupported)"
use 1 && [ "$PACK_TYPE $PACK_MC $PACK_LOADER $PACK_NAME $PACK_VERSION" = "fabric 1.21.1 0.16.5 Pack 1" ] || fail "open"
corrupt=bad
modpack_install "$srv" <<< y > /dev/null 2>&1 && fail "a corrupt mod was accepted"
corrupt=""; no_loader=1
modpack_install "$srv" <<< y > /dev/null 2>&1 && fail "a failed loader was ignored"
no_loader=""
[ "$(mods)$(_open_srv_meta "$srv" loader)" = "own.jar latest" ] || fail "a failed install changed the server: $(mods)"
modpack_install "$srv" <<< y > /dev/null || fail "install"
[ "$(mods)" = "a-1.jar b.jar own.jar.disabled " ] || fail "mods: $(mods)"
[ "$(< "$srv/config/a.txt")$(< "$srv/world/level.dat")$(< "$srv/ops.json")" = serverminemine ] || fail "overrides"
[ "$(< "$srv/server.properties")" = "$props" ] || fail "server.properties was replaced"
[ "$(_open_srv_meta "$srv" loader) $(< "$work/loaders")" = "0.16.5 0.16.5" ] || fail "loader"

mv "$srv/mods/b.jar" "$srv/mods/b.jar.disabled"; echo extra > "$srv/mods/extra.jar"
pack 2 "$(file mods/a-2.jar a2),$(file mods/b.jar b)"
use 2 && modpack_install "$srv" <<< n > /dev/null || fail "update"
[ "$(mods)" = "a-2.jar b.jar.disabled extra.jar own.jar.disabled " ] || fail "mods after an update: $(mods)"
[ -z "$(find "$srv" -maxdepth 1 -name '.msm.??????')" ] || fail "temporary files were left"

for path in ../../evil.jar /tmp/evil.jar mods/../../evil.jar 'mods\\evil.jar'; do
    pack bad "$(file "$path" x)"
    use bad && modpack_install "$srv" <<< n > /dev/null 2>&1 && fail "accepted $path"
done
pack host "$(file mods/x.jar x | sed 's/cdn.modrinth.com/evil.example/')"
use host && modpack_install "$srv" <<< n > /dev/null 2>&1 && fail "accepted another host"
pack other "" other-loader
use other && fail "a pack for an unknown loader was accepted"
for pair in quilt-loader:quilt neoforge:neoforge forge:forge; do
    pack "${pair#*:}" "" "${pair%:*}"
    use "${pair#*:}" && [ "$PACK_TYPE $PACK_LOADER" = "${pair#*:} 0.16.5" ] || fail "a ${pair#*:} pack"
done
echo nonsense > "$work/no.mrpack"
use no && fail "a broken file was accepted"

for jar in need opt only; do printf '%s' "$jar" > "$srv/mods/$jar.jar"; done
modrinth_request() {
    case "$1" in
        version_files) for jar in need opt only; do printf '{"%s":{"project_id":"%s","files":[{"url":"https://cdn.modrinth.com/%s.jar","size":4,"hashes":{"sha1":"s1","sha512":"%s"}}]}}' "$(sha $jar)" $jar $jar "$(sha $jar)"; done | jq -s add ;;
        projects) echo '[{"id":"need","client_side":"required"},{"id":"opt","client_side":"optional"},{"id":"only","client_side":"unsupported"}]' ;;
    esac
}
modpack_export "$srv" "My Sur" fabric 1.21.1 > /dev/null || fail "export"
mkdir "$work/out" && unzip -q "$srv/My-Sur-players.mrpack" -d "$work/out" || fail "the player pack is not a zip"
[ "$(jq -r '[.files[].path] | join(" ")' "$work/out/modrinth.index.json")" = "mods/need.jar mods/opt.jar" ] || fail "the player pack: $(jq -c .files "$work/out/modrinth.index.json")"
[ "$(ls "$work/out/overrides/mods" | tr '\n' ' ')" = "a-2.jar extra.jar " ] || fail "mods that are not on Modrinth"
[ "$(jq -r '.dependencies["fabric-loader"]' "$work/out/modrinth.index.json")" = 0.16.5 ] || fail "loader of the player pack"

mkdir -p "$srv/logs"
cat > "$srv/logs/msm.log" <<'LOG'
[12:00:00] [Server thread/INFO]: Steve (/1.2.3.4:5) lost connection: This server requires Fabric Loader and Fabric API installed on your client!
[12:00:01] [Server thread/INFO]: Alex (/1.2.3.4:5) lost connection: Disconnected
[12:00:02] [Server thread/INFO]: <Eve> Bob lost connection: mods
LOG
[ "$(modpack_turned_away "$srv")" = "12:00:00 Steve: This server requires Fabric Loader and Fabric API installed on your client!" ] || fail "turned away: $(modpack_turned_away "$srv")"
echo "OK"
