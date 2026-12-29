#!/bin/bash
# Offline check of the mod installer, run with : bash tests/mods_test.sh
cd "$(dirname "$0")/../src" || exit 1
source lib/mods.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fail() { echo "FAIL : $1"; exit 1; }
sha() { printf '%s' "$1" | sha512sum | cut -d' ' -f1; }

# Usage: version <project> <date> <file content> <dependencies>
version() {
    printf '{"project_id":"%s","date_published":"%s","version_type":"release","loaders":["fabric"],"game_versions":["1.21.1"],"dependencies":%s,"files":[{"primary":true,"filename":"%s-%s.jar","url":"https://cdn.modrinth.com/%s","hashes":{"sha512":"%s"}}]}' \
        "$1" "$2" "$4" "$1" "$2" "$3" "$(sha "$3")"
}
# A requires B, and B requires A back.
A=$(version A 2025 a-new '[{"project_id":"B","dependency_type":"required"},{"project_id":"C","dependency_type":"optional"}]')
B=$(version B 2025 b-new '[{"project_id":"A","dependency_type":"required"}]')
modrinth_request() {
    case "$1" in
        project/A/version) echo "[$A]" ;;
        project/B/version) echo "[$B]" ;;
        version_files) echo "{\"$(sha b-old)\":$(version B 2024 b-old '[]'),\"$(sha a-new)\":$A,\"$(sha b-new)\":$B}" ;;
        *) return 22 ;;
    esac
}
modrinth_download() { printf '%s' "${corrupt:-${1##*/}}" > "$2"; }

mkdir -p "$work/my server/mods"
mods="$work/my server/mods"
printf b-old > "$mods/B-2024.jar"
printf other > "$mods/unknown.jar"

corrupt=bad
modrinth_install "$work/my server" fabric 1.21.1 A <<< y > /dev/null && fail "a corrupt download was accepted"
[ "$(ls -A "$mods" | tr '\n' ' ')" = "B-2024.jar unknown.jar " ] || fail "a failed install changed the mods folder"

corrupt=
modrinth_install "$work/my server" fabric 1.21.1 A <<< y > /dev/null || fail "install"
[ "$(ls -A "$mods" | tr '\n' ' ')" = "A-2025.jar B-2024.jar.disabled B-2025.jar unknown.jar " ] || fail "wrong files : $(ls -A "$mods")"

[[ "$(modrinth_install "$work/my server" fabric 1.21.1 A < /dev/null)" == *"already up to date"* ]] || fail "reinstall is not a no-op"
modrinth_install "$work/my server" fabric 1.21.1 missing <<< y > /dev/null 2>&1 && fail "a missing project was accepted"
echo "OK"
