#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# preparer-mac.sh (Fusion-2005) - prepare un Mac Intel a recevoir un clone, a cote de macOS.
# A lancer SOUS macOS, sur le Mac a preparer :   sudo bash ~/Downloads/preparer-mac.sh
#
# Il reduit macOS et cree, en une seule commande d'Apple, la partition FAT "LINUX" que le choix C
# du cloner attend. Il regarde d'abord, explique, et ne change rien avant le mot OUI.
# Deja une partition LINUX : il la controle, sans rien reduire. Rien a installer (bash 3.2).
# Le moindre doute arrete tout : un refus ne coute rien, une table de partitions fausse, si.

LC_ALL=C ; export LC_ALL
# $PREPARER_ESSAI : faux outils, pour les essais seulement (sudo ne laisse pas passer cette variable)
PATH=${PREPARER_ESSAI:+$PREPARER_ESSAI:}/usr/bin:/bin:/usr/sbin:/sbin:/usr/libexec ; export PATH
GO=1000000000 ; MINI=40                          # diskutil compte en milliards ; MINI : plancher pour LINUX
T=$(mktemp -d /tmp/preparer.XXXXXX) || exit 1 ; trap 'rm -rf "$T"' EXIT
NOTE=${PREPARER_NOTE:-/Users/Shared}/preparer-mac-$(date +%Y%m%d-%H%M%S).txt

titre() { echo ; echo "=== $1 ===" ; }
refus() {                      # rien n'a ete reduit : dire pourquoi, et que le Mac est comme avant
  echo ; echo "!!! ARRET : $1" ; shift
  while [ $# -gt 0 ] ; do echo "    $1" ; shift ; done
  echo "    La taille de macOS n'a pas ete changee. Vous pouvez continuer a utiliser ce Mac."
  exit 1
}
danger() {                     # apres la reduction, quelque chose ne va pas
  echo ; echo "*************************************************************"
  echo "***  NE REDEMARREZ PAS CE MAC, ne l'eteignez pas."
  echo "***  $1"
  echo "*************************************************************"
  echo "Laissez-le branche, capot ouvert : tant qu'il tourne, cela se repare."
  echo "Envoyez a Claude tout ce fichier : $NOTE"
  exit 2
}
p() { local v ; v=$(PlistBuddy -c "Print :$2" "$T/$1" 2>/dev/null) && echo "$v" ; }      # p FICHIER CLE -> valeur, ou rien
go() { echo "$(( ($1 + GO / 2) / GO )) Go" ; }
nombre() { case "$1" in ''|*[!0-9]*) return 1 ;; esac ; }

lire() {                       # la table du disque -> $T/parts : identifiant|type|taille|nom
  local i=0 id
  diskutil list -plist "$DISQUE" > "$T/liste" 2>/dev/null || return 1
  : > "$T/parts"
  while id=$(p liste "AllDisksAndPartitions:0:Partitions:$i:DeviceIdentifier") && [ -n "$id" ] ; do
    echo "$id|$(p liste "AllDisksAndPartitions:0:Partitions:$i:Content")|$(
      p liste "AllDisksAndPartitions:0:Partitions:$i:Size")|$(
      p liste "AllDisksAndPartitions:0:Partitions:$i:VolumeName")" >> "$T/parts"
    i=$((i + 1))
  done
  [ "$i" -gt 0 ]
}
champ() { awk -F'|' -v i="$1" -v n="$2" '$1 == i { print $n }' "$T/parts" ; }      # champ PARTITION 2|3|4
conteneur() {                  # le conteneur APFS du macOS demarre : ETAGE (sa partition), CAP, LIBRE
  local i=0 r ; ETAGE="" ; ETAGE2="" ; FUSION=""
  diskutil apfs list -plist > "$T/apfs" 2>/dev/null || return 1
  while r=$(p apfs "Containers:$i:ContainerReference") && [ -n "$r" ] ; do
    if [ "$r" = "$CONT" ] ; then
      ETAGE=$(p apfs "Containers:$i:PhysicalStores:0:DeviceIdentifier")
      ETAGE2=$(p apfs "Containers:$i:PhysicalStores:1:DeviceIdentifier")
      FUSION=$(p apfs "Containers:$i:Fusion")
      CAP=$(p apfs "Containers:$i:CapacityCeiling") ; LIBRE=$(p apfs "Containers:$i:CapacityFree")
    fi
    i=$((i + 1))
  done
  [ -n "$ETAGE" ] && nombre "$CAP" && nombre "$LIBRE"
}
noter() {                      # noter AVANT|APRES : l'etat du disque, dans le fichier
  { echo "##### $1 - $(date)" ; sw_vers ; diskutil list "$DISQUE" ; diskutil apfs list "$CONT"
    echo "--- gpt (secteurs : debut, taille, type)"
    gpt -r show "/dev/$DISQUE" || echo "(gpt refuse par macOS : les tailles ci-dessus suffisent en general)"
  } >> "$NOTE" 2>&1
}
controle_linux() {             # controle_linux PARTITION -> 0 : bonne ; 1 : non, POURQUOI le dit
  local m f ; POURQUOI=""
  diskutil info -plist "$1" > "$T/l" 2>/dev/null || { POURQUOI="illisible" ; return 1 ; }
  [ "$(p l FilesystemType)" = msdos ] || { POURQUOI="elle n'est pas en FAT" ; return 1 ; }
  [ "$(p l VolumeName)" = LINUX ] || { POURQUOI="elle s'appelle \"$(p l VolumeName)\", pas LINUX" ; return 1 ; }
  if [ -z "$(p l MountPoint)" ] ; then diskutil mount "$1" >/dev/null 2>&1 ; diskutil info -plist "$1" > "$T/l" ; fi
  m=$(p l MountPoint) ; [ -d "$m" ] || { POURQUOI="elle ne se monte pas" ; return 1 ; }
  f="$m/preparer-mac.tst"
  { echo "essai $$" > "$f" && sync && [ "$(cat "$f")" = "essai $$" ] && rm "$f" ; } 2>/dev/null ||
    { POURQUOI="un petit fichier ne s'y ecrit pas" ; return 1 ; }
}

# --- 1. Ce Mac, ce disque ----------------------------------------------------
titre "preparer-mac : une place pour Linux, a cote de macOS"
echo "Je regarde d'abord. Rien ne change avant que vous tapiez OUI."
[ "$(uname -s)" = Darwin ] || refus "ce script se lance sous macOS, sur le Mac a preparer."
[ "$(id -u)" = 0 ] || [ -n "$PREPARER_ESSAI" ] || refus "a lancer ainsi :  sudo bash $0"
[ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = 1 ] &&
  refus "ce Mac a une puce Apple (M1 ou plus)." "Le clone est fait pour les Mac Intel : il n'y demarrerait pas."
system_profiler SPiBridgeDataType 2>/dev/null | grep -q T2 &&
  refus "ce Mac Intel a une puce T2 (2018 a 2020)." "Elle refuse Linux sans un reglage de securite, et le clone n'y a jamais ete essaye."
pmset -g batt > "$T/batt" 2>/dev/null
if grep -q InternalBattery "$T/batt" && ! grep -q "AC Power" "$T/batt" ; then
  refus "ce portable est sur sa batterie." "Une coupure pendant l'operation abimerait le disque : branchez le secteur, puis relancez." ; fi
fdesetup status 2>/dev/null | grep -qi "in progress" &&
  refus "FileVault est en train de chiffrer ou de dechiffrer ce disque." "Attendez qu'il ait fini (Preferences Systeme, Securite), puis relancez."

diskutil info -plist / > "$T/racine" 2>/dev/null || refus "diskutil ne repond pas."
[ "$(p racine FilesystemType)" = apfs ] ||
  refus "macOS n'est pas sur un disque APFS ici (mais : $(p racine FilesystemType))." "Ce script ne sait reduire qu'un conteneur APFS."
CONT=$(p racine ParentWholeDisk)
conteneur || refus "je ne trouve pas la partition APFS du macOS demarre."
{ [ -n "$ETAGE2" ] || [ "$FUSION" = true ] ; } &&
  refus "ce Mac a un Fusion Drive (un SSD et un disque dur reunis)." "Le reduire toucherait deux disques a la fois : non prevu."
DISQUE=$(echo "$ETAGE" | sed -E 's/s[0-9]+$//')
diskutil info -plist "$DISQUE" > "$T/d" 2>/dev/null ; lire || refus "la table de partitions de $DISQUE est illisible."
[ "$(p d Internal)" = true ] || refus "macOS a demarre d'un disque externe ($DISQUE)." "Redemarrez sur le disque interne, puis relancez."
[ "$(p liste AllDisksAndPartitions:0:Content)" = GUID_partition_scheme ] || refus "ce disque n'a pas une table de partitions GUID."
echo ; sed 's/^/  /' < <(diskutil list "$DISQUE")

LINUX="" ; while IFS='|' read -r id type taille nom ; do
  case "$type" in FFFFFFFF-*)
    refus "la partition $id a le type FFFFFFFF, laisse par une operation interrompue." \
      "Ce Mac risque de ne plus demarrer : NE LE REDEMARREZ PAS, et envoyez a Claude" \
      "ce que dit :  diskutil list ; sudo gpt -r show $DISQUE" ;; esac
  [ "$id" = "$ETAGE" ] || [ "$type" = EFI ] && continue
  if [ "$nom" = LINUX ] && [ -z "$LINUX" ] && [ "$type" != Apple_APFS ] ; then LINUX=$id ; continue ; fi
  case "$type" in Microsoft*|Windows*) quoi="Windows (Boot Camp), ou une partition de donnees" ;;
    Linux*|0FC63DAF*) quoi="un Linux deja installe" ;; *) quoi="une partition que je ne connais pas" ;; esac
  refus "il y a deja autre chose sur ce disque : $id, \"$nom\", $(go "${taille:-0}") ($type)." \
    "C'est $quoi. Je ne sais pas si elle compte pour vous : je n'y touche pas."
done < "$T/parts"
[ "$(champ "$ETAGE" 2)" = Apple_APFS ] || refus "la partition de macOS ($ETAGE) a un type inattendu : $(champ "$ETAGE" 2)."

if [ -n "$LINUX" ] ; then
  titre "Une partition LINUX existe deja : $LINUX, $(go "$(champ "$LINUX" 3)")"
  if controle_linux "$LINUX" ; then
    echo "Elle est bonne : FAT, le bon nom, un fichier ecrit et relu. macOS n'est pas reduit."
    echo "Vous pouvez redemarrer sur la cle : Cloner, choix C." ; exit 0
  fi
  refus "la partition LINUX ($LINUX) n'est pas prete : $POURQUOI." "Envoyez cet ecran a Claude."
fi

# --- 2. Le conteneur est-il sain ? -------------------------------------------
titre "Verification de macOS (une a cinq minutes, le Mac peut se figer un peu)"
diskutil verifyVolume "$ETAGE" > "$T/verif" 2>&1 ; rc=$?
if [ $rc != 0 ] || grep -E 'exit code is [1-9]|corrupt|needs to be repaired' "$T/verif" ; then
  tail -5 "$T/verif"
  refus "macOS trouve une erreur sur ce disque (code $rc)." "Demarrez en recuperation (Cmd+R), Utilitaire de disque, S.O.S., puis relancez."
fi
echo "Aucune erreur."

# --- 3. Les instantanes de Time Machine --------------------------------------
# Ceux de macOS (com.apple.os.update) ne sont jamais touches.
tmutil listlocalsnapshots / 2>/dev/null | grep 'com\.apple\.TimeMachine\.' > "$T/inst"
if [ -s "$T/inst" ] ; then
  titre "Instantanes locaux de Time Machine"
  sed 's/^/  /' "$T/inst"
  echo "Ce sont des copies de passage, sur ce meme disque ; elles peuvent empecher de le reduire."
  echo "Vos sauvegardes sur un disque externe ne sont pas concernees."
  read -r -p "Taper OUI pour les supprimer, Entree pour les garder : " r
  if [ "$r" = OUI ] ; then
    sed -nE 's/.*TimeMachine\.([0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{6}).*/\1/p' "$T/inst" | while read -r d ; do
      tmutil deletelocalsnapshots "$d" < /dev/null || echo "(non supprime : $d)" ; done
  fi
fi

# --- 4. La taille ------------------------------------------------------------
limite() { sed -nE "s/^ *$1.*\(([0-9]+) Bytes\).*/\1/p" "$T/limites" | head -1 ; }
diskutil apfs resizeContainer "$ETAGE" limits > "$T/limites" 2>&1
ACTUEL=$(limite Current) ; BAS=$(limite Recommended) ; HAUT=$(limite Maximum)
nombre "$ACTUEL" && nombre "$BAS" && nombre "$HAUT" || { cat "$T/limites" ; refus "macOS ne dit pas jusqu'ou il peut etre reduit." ; }
[ $((HAUT - ACTUEL)) -gt $GO ] && refus "il y a deja $(go $((HAUT - ACTUEL))) de libre apres macOS, hors de toute partition." \
  "C'est peut-etre le reste d'un essai d'avant : envoyez cet ecran a Claude."
conteneur || refus "le conteneur de macOS ne se relit pas."
PRIS=$((CAP - LIBRE)) ; GA=$((ACTUEL / GO)) ; GB=$(( (BAS + GO - 1) / GO )) ; GH=$((GA - MINI))
titre "La place"
echo "  Disque de macOS aujourd'hui : $GA Go, dont $(go $PRIS) occupes"
echo "  Minimum conseille par macOS : $GB Go"
echo "  LINUX : $MINI Go au moins ; 60 ou plus, c'est mieux"
if [ "$GH" -lt "$GB" ] ; then
  [ "$BAS" -ge $((ACTUEL - GO)) ] && refus "macOS dit ne pas pouvoir etre reduit du tout." \
    "Un instantane le retient : ceux de Time Machine (les supprimer, puis relancer), ou celui d'une" \
    "mise a jour de macOS. Dans ce cas : finir cette mise a jour, redemarrer, puis relancer."
  refus "il ne resterait pas $MINI Go pour LINUX." "Liberez au moins $((GB - GH)) Go dans macOS, videz la corbeille, puis relancez."
fi
PROP=$((PRIS / GO + 30)) ; [ $PROP -lt 60 ] && PROP=60       # de quoi vivre et se mettre a jour
[ $PROP -lt "$GB" ] && PROP=$GB ; [ $PROP -gt $GH ] && PROP=$GH
while : ; do
  read -r -p "Taille a laisser a macOS, en Go, de $GB a $GH [$PROP] : " G || refus "pas de reponse." ; G=${G:-$PROP}
  nombre "$G" && [ ${#G} -lt 6 ] && G=$((10#$G)) && [ "$G" -ge "$GB" ] && [ "$G" -le "$GH" ] && break
  echo "  Un nombre entier, de $GB a $GH."
done

# --- 5. Noter l'etat d'avant, puis demander ----------------------------------
noter AVANT || refus "je ne peux pas ecrire $NOTE"
[ -s "$NOTE" ] || refus "je ne peux pas ecrire $NOTE"
chmod 644 "$NOTE" ; [ -n "$SUDO_USER" ] && { chown "$SUDO_USER" "$NOTE" ; sudo -u "$SUDO_USER" open -R "$NOTE" ; } 2>/dev/null
titre "L'etat de ce disque est note"
echo "  $NOTE"
echo "Copiez ce fichier HORS de ce Mac (une cle, un courriel), ou photographiez ceci :"
sed -n '/^--- gpt/,$p' "$NOTE" | sed 's/^/  /'
read -r -p "C'est fait ? Entree pour continuer : " r || refus "pas de reponse."

titre "Recapitulatif"
echo "  Disque : $DISQUE (interne)     partition de macOS : $ETAGE"
echo "  macOS  : de $GA Go a $G Go, avec tout ce qu'il contient"
echo "  LINUX  : environ $((GA - G)) Go, nouvelle, vide, en FAT"
echo "  Commande : diskutil apfs resizeContainer $ETAGE ${G}g FAT32 LINUX 0"
echo "Avant : sauvegardez ce qui n'existe pas ailleurs que sur ce Mac. Une reduction"
echo "interrompue (courant, bouton) peut tout perdre. Fermez les autres programmes."
echo "Cela prend de une a trente minutes ; ne fermez ni le capot, ni cette fenetre."
read -r -p "Taper OUI pour lancer : " r ; [ "$r" = OUI ] || refus "abandon."

# --- 6. La seule commande qui change le disque -------------------------------
cut -d'|' -f1 "$T/parts" > "$T/avant"
titre "Reduction"
trap '' INT HUP TERM                             # ni Ctrl-C ni la fenetre fermee ne la coupent
caffeinate -ims diskutil apfs resizeContainer "$ETAGE" "${G}g" FAT32 LINUX 0 2>&1 | tee -a "$NOTE"
RC=${PIPESTATUS[0]} ; echo "code $RC" >> "$NOTE"

# --- 7. Controler macOS, puis LINUX ------------------------------------------
titre "Controle"
noter APRES
lire || danger "La table de partitions ne se lit plus."
grep -q '|FFFFFFFF-' "$T/parts" && danger "Une partition a garde le type FFFFFFFF (operation interrompue)."
[ "$(champ "$ETAGE" 2)" = Apple_APFS ] || danger "La partition de macOS n'est plus de type Apple_APFS."
grep -q '|EFI|' "$T/parts" || danger "La partition EFI a disparu."
conteneur || danger "Le conteneur de macOS ne se lit plus."
S=$(champ "$ETAGE" 3) ; nombre "$S" || danger "La taille de la partition de macOS ne se lit plus."
[ "$CAP" -le "$S" ] || danger "Le conteneur de macOS depasse sa partition."
D=$((S - G * GO)) ; [ $D -lt 0 ] && D=$((-D))
if [ $D -gt $GO ] ; then
  if [ "$S" = "$ACTUEL" ] ; then
    echo ; echo "macOS n'a PAS ete reduit : tout est comme avant. Vous pouvez redemarrer."
    echo "Envoyez a Claude ce fichier : $NOTE" ; exit 1
  fi
  danger "macOS fait $(go "$S"), et non $G Go."
fi
echo "macOS : $ETAGE, Apple_APFS, $(go "$S"). Bon."

# La nouvelle partition : absente avant, et surement pas celle de macOS.
NEUVES=$(cut -d'|' -f1 "$T/parts" | grep -vxF -f "$T/avant") ; N=$NEUVES
suite() {                      # macOS est bon, LINUX non
  echo ; echo "macOS est bon : vous pouvez redemarrer. Mais LINUX n'est pas prete : $1."
  echo "Envoyez a Claude ce fichier : $NOTE" ; exit 1
}
[ "$(echo "$NEUVES" | grep -c .)" = 1 ] || suite "je ne trouve pas une nouvelle partition, et une seule"
for essai in 1 2 ; do
  if controle_linux "$N" ; then
    echo "LINUX : $N, FAT, $(go "$(champ "$N" 3)"), un fichier ecrit et relu. Bon."
    echo ; echo "C'EST FAIT. Vous pouvez redemarrer."
    echo "D'abord sur macOS, pour voir qu'il va bien ; puis sur la cle (touche alt) :"
    echo "Cloner, choix C." ; exit 0
  fi
  echo "LINUX ($N) n'est pas prete : $POURQUOI." ; echo "LINUX : $POURQUOI" >> "$NOTE"
  [ $essai = 1 ] || break
  # Reformater : seulement la neuve, de la taille liberee, et qui n'est pas un morceau de macOS.
  S=$(champ "$N" 3) ; t=$(champ "$N" 2)
  { [ "$N" != "$ETAGE" ] && [ "$t" != EFI ] && nombre "$S" && [ "$S" -le $((ACTUEL - G * GO + GO)) ] ; } || break
  diskutil info -plist / > "$T/racine" ; conteneur && [ "$N" != "$ETAGE" ] && [ "$N" != "$ETAGE2" ] || break
  echo "Je peux reformater $N seule ($(go "$S"), creee a l'instant, vide). macOS est $ETAGE : pas touche."
  read -r -p "Taper OUI pour reformater $N : " r ; [ "$r" = OUI ] || break
  { diskutil unmount force "$N" ; diskutil eraseVolume FAT32 LINUX "$N" ; } 2>&1 | tee -a "$NOTE"
  lire ; grep -q '|FFFFFFFF-' "$T/parts" && danger "Une partition a garde le type FFFFFFFF (operation interrompue)."
  [ "$(champ "$ETAGE" 2)" = Apple_APFS ] || danger "La partition de macOS n'est plus de type Apple_APFS."
done
suite "$POURQUOI"
