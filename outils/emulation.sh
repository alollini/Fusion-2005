#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# emulation.sh - range tout ce qui sert aux emulateurs dans /EMULATION (ORCHESTRE 008, 5)
# Usage :   sudo bash emulation.sh
# Il montre ce qu'il va copier, puis attend votre mot. Il COPIE : rien n'est deplace, efface
# ni remplace. Un dossier deja rempli est laisse tel quel. Sur btrfs, une copie ne prend
# presque pas de place : elle partage les blocs de l'original tant qu'aucun des deux ne change.
set -u ; export LC_ALL=C ; umask 022
stop() { echo "!!! ARRET : $*" ; exit 1 ; }
RACINE=${EMULATION_ESSAI:-}/EMULATION
Q=${SUDO_USER:-} ; [ "$(id -u)" = 0 ] && [ -n "$Q" ] && [ "$Q" != root ] || stop "a lancer par votre compte : sudo bash emulation.sh"
H=${EMULATION_HOME:-$(getent passwd "$Q" | cut -d: -f6)} ; [ -d "$H" ] || stop "dossier de $Q introuvable"
[ -z "${EMULATION_ESSAI:-}" ] && pgrep -f '/(Ptolemy-Ports/ptolemy-ports|ShapeShiftShaver|BasiliskII)' >/dev/null &&
  stop "un emulateur tourne : eteindre le Mac d'abord"
premier() { local f ; for f ; do [ -f "$f" ] && { echo "$f" ; return ; } ; done ; }

SRC=() ; DST=() ; REG=() ; VUS=""
prevoir() { # source, dossier
  [ -e "$1" ] || { echo "    ABSENT, pas copie : $1" ; return ; }
  case "$1" in /dev/*) echo "    un disque physique, pas copie : $1" ; return ;; esac
  local but="$2/${1##*/}"
  case "$VUS" in *"|$but|"*) stop "deux fichiers du meme nom pour $but" ;; esac
  VUS="$VUS|$but|" ; SRC+=("$1") ; DST+=("$but")
  echo "    $(du -sh "$1" 2>/dev/null | cut -f1)  $1"
}
un() { # nom, programme, prefs possibles...
  local d="$RACINE/$1" prog=$2 p l v ; shift 2 ; p=$(premier "$@")
  echo ; echo "  $d"
  [ -n "$(ls -A "$d" 2>/dev/null)" ] && { echo "    deja rempli : laisse tel quel" ; return ; }
  [ -d "$prog" ] || [ -n "$p" ] || { echo "    pas installe chez $Q" ; return ; }
  if [ -d "$prog" ] ; then
    while IFS= read -r l ; do prevoir "$l" "$d" ; done < <(find "$prog" -mindepth 1 -maxdepth 1 | sort)
  else echo "    programme ABSENT : $prog" ; fi
  [ -n "$p" ] || { echo "    pas de reglages" ; return ; }
  echo "    reglages : $p" ; REG+=("$p|$d")
  while IFS= read -r l ; do
    v=${l#* } ; v=${v#\*} ; [ -n "$v" ] && prevoir "$v" "$d"
  done < <(tr -d '\r' < "$p" | grep -E '^(disk[2-8]?|rom) .' | sort -u -k2)
}
echo "Pour $Q, a copier dans $RACINE :"
L=$H/.local/share ; C=$H/.config
un Basilisk         "$L/BasiliskII-SSS"   "$H/.basilisk_ii_prefs"      "$C/BasiliskII/prefs" "${C}tde/BasiliskII/prefs"
un ShapeShiftShaver "$L/ShapeShiftShaver" "$H/.shapeshiftshaver_prefs" "$C/ShapeShiftShaver/prefs" "${C}tde/ShapeShiftShaver/prefs"
un Ptolemy-Ports    "$L/Ptolemy-Ports"    "$C/Ptolemy-Ports/prefs"
echo ; [ ${#SRC[@]} -gt 0 ] || { echo "Rien a copier." ; exit 0 ; }
echo "L'historique de Ptolemy-Ports et les dossiers partages restent ou ils sont."
haut=${EMULATION_ESSAI:-/} ; besoin=$(du -scB1 "${SRC[@]}" | tail -1 | cut -f1) ; libre=$(df -B1 --output=avail "$haut" | tail -1)
partage=oui ; for s in "${SRC[@]}" ; do
  [ "$(stat -fc %T "$s")" = btrfs ] && [ "$(findmnt -no UUID -T "$s")" = "$(findmnt -no UUID -T "$haut")" ] || partage=non ; done
[ $partage = oui ] || [ "$besoin" -lt "$libre" ] || stop "pas assez de place : $((besoin/1000000)) Mo a copier, $((libre/1000000)) Mo libres"
read -r -p "Taper o pour copier : " r ; [ "$r" = o ] || stop "abandon, rien n'est change"

for i in "${!SRC[@]}" ; do
  mkdir -p "${DST[$i]%/*}" || stop "creation de ${DST[$i]%/*}"
  cp -a --reflink=auto "${SRC[$i]}" "${DST[$i]}" && diff -rq --no-dereference "${SRC[$i]}" "${DST[$i]}" >/dev/null ||
    stop "copie non conforme : ${DST[$i]} (l'original est intact)"
done
for x in "${REG[@]}" ; do           # "prefs" a cote du programme : les chemins copies deviennent des noms
  p=${x%|*} ; d=${x##*|} ; mkdir -p "$d"
  while IFS= read -r l || [ -n "$l" ] ; do
    l=${l%$'\r'} ; k=${l%% *} ; v=${l#* } ; e=""
    case "$k" in disk|disk[2-8]|rom) case "$v" in \**) e="*" ; v=${v#\*} ;; esac
      for i in "${!SRC[@]}" ; do [ "${SRC[$i]}" = "$v" ] && [ "${DST[$i]%/*}" = "$d" ] && l="$k $e${v##*/}" ; done ;; esac
    printf '%s\n' "$l"
  done < "$p" > "$d/prefs"
done
chown -R "$Q": "$RACINE" || stop "proprietaire"
echo ; echo "FAIT. Vos anciens fichiers sont en place et servent toujours."
echo "Les emulateurs ne liront $RACINE qu'avec une version qui connait la regle \"prefs\"."
echo "D'ici la, travaillez dans les anciens : ce que vous y changerez ne sera PAS dans la copie."
