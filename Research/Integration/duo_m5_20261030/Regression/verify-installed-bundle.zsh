#!/bin/zsh
# Read-only comparison of a local build and its Launchpad installation.
set -euo pipefail
if (( $# != 2 || EUID == 0 )); then
    print -u2 "usage: zsh ${0:a:h}/${0:t} <built VPhone.bundle> <installed VPhone.bundle> (as an ordinary user)"
    exit 2
fi
built=${1:A}
installed=${2:A}
[[ -d "$built" && -d "$installed" && "$built" != "$installed" ]] || exit 2
manifest=Contents/Resources/Licenses/packages/manifest.tsv
metadata=$(stat -f '%Su %Lp' "$installed/$manifest")
print -r -- "$manifest $metadata"
[[ "$metadata" == 'root 644' ]] || exit 1
cmp "$built/$manifest" "$installed/$manifest"
codesign --verify --strict --deep "$installed"

# Include hidden files and compare symlink targets without following them.
cd "$built"
entries=( **/*(DN) )
cd "$installed"
copies=( **/*(DN) )
[[ $#entries == $#copies ]] || { print -u2 "bundle entry counts differ"; exit 1; }
zmodload -F zsh/stat b:zstat
typeset -A info
integer files=0 links=0
for entry in "$entries[@]"; do
    src="$built/$entry"
    dst="$installed/$entry"
    if [[ -L "$src" ]]; then
        [[ -L "$dst" && "$(readlink "$src")" == "$(readlink "$dst")" ]] || { print -u2 "link mismatch: $entry"; exit 1; }
        (( ++links ))
    elif [[ -d "$src" ]]; then
        [[ -d "$dst" && ! -L "$dst" ]] || { print -u2 "directory mismatch: $entry"; exit 1; }
    else
        [[ -f "$src" && -f "$dst" && ! -L "$dst" && -r "$dst" ]] || { print -u2 "unreadable file: $entry"; exit 1; }
        zstat -H info -- "$dst"
        (( info[uid] == 0 && (info[mode] & 4) != 0 )) || { print -u2 "owner or mode mismatch: $entry"; exit 1; }
        cmp "$src" "$dst"
        (( ++files ))
    fi
done
print "verified $files root-owned readable files and $links symlinks"
