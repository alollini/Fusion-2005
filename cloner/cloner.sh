#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# cloner.sh (Fusion-2005 ; sa version : la ligne VERSION=, plus bas) - clone ce systeme Q4OS vers une cle USB ou un disque.
# Issu du VQ9 revision 2 de "linux save old macs". https://github.com/alollini/Fusion-2005
#   Premiere fois :  sudo bash cloner.sh     Ensuite :  sudo cloner
# Au premier lancement il s'installe lui-meme (commande, icone, personnaliser.sh),
# donc il est toujours present dans les clones.
# Ce qui est propre a une installation (nom du serveur, dossier du site, fichiers
# a ne pas copier) n'est pas ici : c'est dans /etc/cloner.conf, que le script lit
# sans rien y executer. Un cloner.conf plus recent pose a cote de cloner.sh est
# installe a la place de l'ancien. Voir LISEZMOI.txt et cloner.conf.exemple.
# Fait tout : partitions, formatage, copie, verification, demarrage, ejection.
# Depuis le poste ou le serveur : fabrique ou met a jour la cle.
# Demarre sur la cle : installe sur le disque interne (seul, ou a cote de macOS).
# Ne propose jamais le disque sur lequel le systeme tourne.
set -u
export LC_ALL=C
umask 022                      # ce que le script cree se lit par tous, quel que soit le reglage
                               # de qui le lance ; ce qui est prive le dit lui-meme (600, 700)
VERSION=f15
SRC=${CLONER_SOURCE:-/}        # autre valeur : essais seulement
ESSAI=${CLONER_ESSAI:-}        # non vide : essais (ni GRUB ni ejection)
DEST=/mnt/cloner.$$ ; EXC=$(mktemp) ; EXC2=$(mktemp) ; TIG=$(mktemp) ; LST=$(mktemp) ; EMU=$(mktemp) ; RESTE=$(mktemp) ; VIDE="" ; PHOTO=
T_EFI=c12a7328-f81f-11d2-ba4b-00a0c93ec93b      # types de partition GPT
T_BIOS=21686148-6449-6e6f-744e-656564454649
T_LINUX=0fc63daf-8483-4772-8e79-3d69d8477de4
# Valeurs generales ; /etc/cloner.conf les remplace (lire_conf)
SERVEUR=""                     # nom de la machine dont le clone est "serveur" par defaut
WEB=/var/www/html              # dossier du site web
FUSION=non                     # oui : ajoute la session sans bureau "Fusion-2005" (essai)
EXCLUS=() ; EXCLUS_S=() ; EXCLUS_P=()     # a ne pas copier : toujours, serveur, poste
GARDER=()                      # dossiers a copier quand meme, dans un dossier exclu (cloner.conf)
CONF="" ; CONF_NEUF="" ; FICHE_NEUVE="" ; ICONES="" ; EMUL=""

menage() {                     # demonte la cible, supprime la photo
  trap - EXIT INT TERM
  mountpoint -q "$DEST" && umount -R "$DEST"
  [ -n "$PHOTO" ] && [ -d "$PHOTO" ] && btrfs subvolume delete "$PHOTO" >/dev/null
  rmdir "$DEST" 2>/dev/null ; rm -f "$EXC" "$EXC2" "$EMU" "$EMU.noms" "$RESTE" "$TIG" "$LST"
  [ -n "$VIDE" ] && rmdir "$VIDE" 2>/dev/null
}
fin()   { menage ; echo ; read -r -p "Appuyez sur Entree pour fermer. " _ ; exit "$1" ; }
stop()  { echo ; echo "!!! ARRET : $*" ; echo "Rien d'autre n'a ete modifie." ; fin 1 ; }
titre() { echo ; echo "=== $* ===" ; }
val()   { blkid -p -o value -s "$2" "$1" 2>/dev/null ; }          # val PARTITION CHAMP
parts() { lsblk -lnpo NAME,TYPE "$1" | awk '$2=="part"{print $1}' ; }
trouve() {                     # trouve DISQUE CHAMP VALEUR -> 1re partition qui convient
  local p ; for p in $(parts "$1") ; do
    [ "$(val "$p" "$2")" = "$3" ] && { echo "$p" ; return ; } ; done
}
etat() {                       # ce qu'un disque contient, en clair
  local t e="" ; t=$(for p in $(parts "$1") ; do val "$p" TYPE ; done)
  [ -n "$(trouve "$1" LABEL MASTER_ROOT)" ] && e="clone Q4OS, "
  case "$t" in *apfs*|*hfsplus*) e="${e}macOS, " ;; esac
  case "$t" in *ntfs*) e="${e}Windows, " ;; esac
  [ -n "$(trouve "$1" LABEL LINUX)" ] && e="${e}partition LINUX, "
  [ -z "$e" ] && { [ -z "$t" ] && e="vide, " || e="autres donnees, " ; }
  echo "${e%, }"
}
lire_conf() {                  # lire_conf FICHIER : lignes cle=valeur, rien n'est execute
  local k v
  while IFS='=' read -r k v || [ -n "$k" ] ; do
    v=${v%$'\r'}
    case "$k" in
      ''|'#'*) continue ;;
      serveur) SERVEUR=$v ;;
      fusion) FUSION=$v ;;
      emulation) EMUL=$v ;;
      utilisateur) [[ $v =~ ^[a-z][a-z0-9_-]{0,30}$ ]] || stop "cloner.conf : utilisateur=$v refuse" ;;
      site) [[ $v == /?*/?* ]] ||                # "/srv" exclurait "/*" : un clone poste vide
              stop "cloner.conf : site=$v : il faut deux niveaux au moins, comme /var/www/html"
            WEB=${v%/} ;;
      garder) [[ $v == /?*/?* ]] || stop "cloner.conf : garder=$v : un dossier, chemin complet"
              case "$v" in *[\*\?\[\\]*) stop "cloner.conf : garder=$v : ni * ni ? ni [ ni \\" ;; esac
              GARDER+=("${v%/}") ;;
      exclure|exclure-serveur|exclure-poste)
        [[ $v == /?* ]] || stop "cloner.conf : $k=$v doit commencer par /"
        [[ $v =~ ^/[*?/]*$ ]] && stop "cloner.conf : $k=$v viderait le clone"
        case "$k" in exclure) EXCLUS+=("$v") ;; exclure-serveur) EXCLUS_S+=("$v") ;;
          *) EXCLUS_P+=("$v") ;; esac ;;
      *) stop "cloner.conf : ligne inconnue : $k" ;;
    esac
  done < "$1"
}
go() {                         # go OCTETS -> "12 Go" ou "340 Mo"
  local n=${1:-0}
  if [ "$n" -ge 1000000000 ] ; then echo "$((n/1000000000)) Go" ; else echo "$((n/1000000)) Mo" ; fi
}
motif() {                      # motif CHEMIN -> le meme, que rsync lira comme un nom exact
  local p=$1
  case "$p" in *[\*\?\[]*) p=${p//\\/\\\\} ; p=${p//\*/\\*} ; p=${p//\?/\\?} ; p=${p//\[/\\[} ;; esac
  printf '%s\n' "$p"
}
disques_pp() {                 # les disques Mac des reglages de Ptolemy-Ports, un par ligne
  local f d
  for f in "${SRC%/}"/home/*/.config/Ptolemy-Ports/prefs "${SRC%/}/EMULATION/Ptolemy-Ports/prefs" ; do
    [ -f "$f" ] || continue
    # la derniere ligne "disk" compte ; disk2 a disk8 ; "*" devant : lecture seule
    { sed -n 's/^disk //p' "$f" | tail -1 ; sed -n 's/^disk[2-8] //p' "$f" ; } | tr -d '\r' |
      while IFS= read -r d ; do d=${d#\*}
        case "$d" in ""|/dev/*) ;; /?*) printf '%s\n' "$d" ;;
          *) case "$f" in */EMULATION/*) printf '%s\n' "/EMULATION/Ptolemy-Ports/$d" ;; esac ;; esac   # depuis ce dossier
      done
  done
}
disques_9() {                  # "emulateur|fichier" : disques Mac et ROM que nomment les reglages de SSS et Basilisk II
  local f d e
  for f in "${SRC%/}"/home/*/.config{,tde}/{ShapeShiftShaver,BasiliskII}/prefs \
           "${SRC%/}"/home/*/.{shapeshiftshaver,basilisk_ii}_prefs \
           "${SRC%/}"/home/*/.local/share/{ShapeShiftShaver,BasiliskII-SSS}/prefs \
           "${SRC%/}"/EMULATION/{ShapeShiftShaver,Basilisk}/prefs ; do
    [ -f "$f" ] || continue
    case "$f" in *[Bb]asilisk*) e="Basilisk II" ;; *) e=ShapeShiftShaver ;; esac
    # le premier "disk" est celui du demarrage ; "*" devant : lecture seule
    tr -d '\r' < "$f" | awk '/^disk /{ print ($0 ~ /^disk [*]?\/dev\// || n++) ? $0 : "D" $0 } /^rom /' |
      sed -E 's/^(D?)(disk|rom) [*]?/\1|/' | while IFS='|' read -r n d ; do
      case "$d" in ""|/dev/*) continue ;; /*) ;;
        *) case "$f" in */.local/share/*|*/EMULATION/*) d=${f%/prefs}/$d ; d=${d#"${SRC%/}"} ;; *) continue ;; esac ;; esac
      printf '%s|%s\n' "$e${n:+, demarrage}" "$d"
    done
  done | sort -u
}
# /EMULATION (ORCHESTRE 014) : des references et des disques personnels, des dizaines de Go. Voyagent les
# programmes, les reglages, la liste "Applications Unix" et ce que nomment les reglages ; le reste
# reste ici, et s'efface d'un clone d'avant ("H" : cache a la copie, mais pas protege sur la cible).
tri_emulation() {              # ecrit les regles de rsync dans $EMU, et "octets|chemin" de ce qui reste ici dans $RESTE
  local s=${SRC%/} d a x n dedans ; : > "$EMU" ; : > "$RESTE"
  [ "$EMUL" != tout ] && [ -d "$s/EMULATION" ] || return 0
  { disques_pp ; disques_9 ; partages ; } | sed 's/^[^/]*|//' | while IFS= read -r d ; do
    printf '%s\n' "$d" ; x=$(realpath -e -- "$s$d" 2>/dev/null) && printf '%s\n' "${x#"$s"}" ; done |
    grep '^/EMULATION/.' | sort -u > "$EMU.noms"
  while IFS= read -r d ; do a=""
    while IFS= read -r x ; do [ -n "$x" ] && { a="$a/$x" ; echo "+ $(motif "$a")" ; } ; done <<< "${d//\//$'\n'}"
    echo "+ $(motif "$d")/**"
  done < "$EMU.noms" > "$EMU"
  { find "$s/EMULATION" -mindepth 1 -maxdepth 1 ! -name "Applications Unix" ! -name 'Basilisk*' \
      ! -name ShapeShiftShaver ! -name Ptolemy-Ports
    find "$s"/EMULATION/{Basilisk*,ShapeShiftShaver,Ptolemy-Ports} -mindepth 1 \( -type f -size +200M -o -iregex \
      '.*\.\(dsk\|img\|image\|iso\|toast\|cdr\|dmg\|smi.*\|sitx?\|zip\|7z\|tgz\|tar.*\|hfv\|hda\|hdf\|sparsebundle\|sparseimage\)' \) -prune -print
  } 2>/dev/null | while IFS= read -r x ; do d=${x#"$s"}
    grep -qxF -- "$d" "$EMU.noms" && continue
    n=$(du -sxb "$x" | cut -f1) ; dedans=""
    while IFS= read -r a ; do case "$a" in "$d"/*) dedans=oui ; n=$((n - $(du -sxb "$s$a" 2>/dev/null | cut -f1 || echo 0))) ;; esac ; done < "$EMU.noms"
    if [ -n "$dedans" ] ; then echo "H $(motif "$d")/**" ; else echo "H $(motif "$d")" ; fi >> "$EMU"
    echo "$n|$d" >> "$RESTE"
  done
}
historique_de() {              # /x/Tiger.sparsebundle -> /x/Tiger history (ports/history.c de PP)
  case "${1##*/}" in *.*) echo "${1%.*} history" ;; *) echo "$1 history" ;; esac
}
arrete() {                     # arrete CHEMIN -> le rang du premier dossier du chemin qu'une exclusion arrete, ou rien
  local a="" i pat s n
  IFS=/ read -r -a n <<< "${1#/}"
  for ((i=0 ; i<${#n[@]} ; i++)) ; do
    a="$a/${n[i]}"
    for pat in "${TOUS[@]}" ; do
      pat=${pat%/} ; s=${pat//[!\/]/}
      [ ${#s} = $((i+1)) ] || continue         # meme profondeur : "*" ne traverse pas "/"
      # shellcheck disable=SC2053
      [[ $a == $pat ]] && { echo "$i" ; return ; }
    done
  done
}
garder_regles() {              # regles rsync qui ouvrent, dans un dossier exclu, le chemin de chaque dossier garde
  local p a i ou n m=""          # tous les "+" d'abord : sinon le "-" d'un dossier ferme son voisin garde (f11)
  for p ; do
    ou=$(arrete "$p") ; [ -n "$ou" ] || continue
    IFS=/ read -r -a n <<< "${p#/}"
    a="" ; for ((i=0 ; i<${#n[@]} ; i++)) ; do # + chaque dossier, de l'exclu jusqu'au garde
      a="$a/${n[i]}" ; [ "$i" -ge "$ou" ] && echo "+ $a/" ; done
    echo "+ $p/**"
    a=$p ; for ((i=${#n[@]}-1 ; i>ou ; i--)) ; do  # - leurs voisins
      a=${a%/*} ; m="$m- $a/*"$'\n' ; done
  done
  printf '%s' "$m"
}
partages() {                   # "emulateur|dossier" : les dossiers partages (lignes "extfs" de leurs reglages)
  local f d e
  for f in "${SRC%/}"/home/*/.config{,tde}/{Ptolemy-Ports,ShapeShiftShaver,BasiliskII}/prefs \
           "${SRC%/}"/home/*/.{shapeshiftshaver,basilisk_ii}_prefs "${SRC%/}"/EMULATION/*/prefs ; do
    [ -f "$f" ] || continue
    case "$f" in *tolemy*) e=Ptolemy-Ports ;; *[Bb]asilisk*) e="Basilisk II" ;; *) e=ShapeShiftShaver ;; esac
    sed -n 's/^extfs[2-8]\{0,1\} //p' "$f" | tr -d '\r' | while IFS= read -r d ; do
      case "$d" in /?*) ;;
        ?*) case "$f" in */EMULATION/*) d=${f%/prefs}/$d ; d=${d#"${SRC%/}"} ;; *) continue ;; esac ;;   # depuis ce dossier
        *) continue ;; esac
      printf '%s|%s\n' "$e" "${d%/}"
    done
  done
}
vrai() {                       # vrai DOSSIER -> son vrai chemin sur la source (liens suivis) ; rien s'il n'existe pas
  local r p=${SRC%/}             # p : bash ne reconnait pas "${SRC%/}"/?* quand la source est "/" (f8, f9 :
  r=$(realpath -e -- "$p$1" 2>/dev/null) && [ -d "$r" ] || return 1     # aucun dossier garde sur un vrai systeme)
  case "$r" in "$p"/?*) printf '%s\n' "${r#"$p"}" ;; *) return 1 ;; esac
}
CAND=() ; QUI=()               # les dossiers a faire voyager, et qui le demande
ajoute() {                     # ajoute DOSSIER QUI
  local v x
  v=$(vrai "$1") || { echo "($2 : $1 n'existe pas ici)" ; return ; }
  for x in "${!CAND[@]}" ; do                    # deja demande : les deux le disent
    [ "${CAND[x]}" = "$v" ] && { case "${QUI[x]}" in *"$2"*) ;; *) QUI[x]="${QUI[x]}, $2" ;; esac ; return ; }
  done
  CAND+=("$v") ; QUI+=("$2")
}
sous_garde() { local g ; for g in "${GARDES[@]}" ; do case "$1" in "$g"/*) return 0 ;; esac ; done ; return 1 ; }

installe() {                   # s'installe dans la source, AVANT la photo
  local moi b ; moi=$(readlink -f "$0") ; b=${SRC%/}
  mkdir -p "$b/usr/local/sbin" "$b/usr/share/applications" "$b/root"
  [ "$moi" = "$b/usr/local/sbin/cloner" ] ||
    install -m 755 "$moi" "$b/usr/local/sbin/cloner" || stop "installation de cloner"
  ln -sf cloner "$b/usr/local/sbin/clone"        # "sudo clone" marche aussi
  if [ -n "$CONF_NEUF" ] ; then                  # les valeurs voyagent avec chaque clone
    install -m 600 -o 0 -g 0 "$CONF_NEUF" "$b/etc/cloner.conf" || stop "installation de cloner.conf"
  fi
  if [ -n "$FICHE_NEUVE" ] ; then                # la commande "fiche" : mesurer une machine
    mkdir -p "$b/usr/local/bin" ; install -m 755 "$FICHE_NEUVE" "$b/usr/local/bin/fiche" || stop "installation de fiche"
  fi
  if [ -n "$ICONES" ] ; then                     # les icones de l'utilisateur : elles voyagent aussi
    mkdir -p "$b$D_ICONES" && tar -xJf "$ICONES" -C "$b$D_ICONES" --no-same-owner --wildcards '*.icns' &&
      case "$ICONES" in */dessins.txz) ;; *) touch "$b$D_ICONES/pose" ;; esac || echo "(note : $ICONES illisible, icones non posees)"
  fi
  [ "$FUSION" = oui ] && session_fusion "$b"
  cat > "$b/usr/share/applications/cloner.desktop" <<'FIN'
[Desktop Entry]
Type=Application
Name=Cloner
Comment=Clone ce systeme vers une cle USB ou un disque
Exec=sudo /usr/local/sbin/cloner
Terminal=true
Icon=drive-removable-media-usb
Categories=System;
FIN
  chmod 644 "$b/usr/share/applications/cloner.desktop"     # recrit, il gardait ses anciens droits
  for d in "$b"/home/*/Bureau "$b"/home/*/Desktop ; do
    [ -d "$d" ] && install -m 755 -o "$(stat -c %u "$d")" -g "$(stat -c %g "$d")" \
      "$b/usr/share/applications/cloner.desktop" "$d/Cloner.desktop"
  done
  perso > "$b/root/personnaliser.sh" ; chmod 700 "$b/root/personnaliser.sh"
}
D_ICONES=/usr/local/share/fusion-2005
plus_recent() {                # le plus recent des fichiers $2..., s'il l'est plus que $1 (l'installe)
  local pose=$1 f neuf="" ; shift
  for f ; do [ -f "$f" ] || continue ; { [ -n "$neuf" ] && [ ! "$f" -nt "$neuf" ] ; } || neuf=$f ; done
  if [ -n "$neuf" ] && { [ ! -e "$pose" ] || [ "$neuf" -nt "$pose" ] ; } ; then printf '%s' "$neuf" ; fi
}
allege() {                     # mode "workstation" : sur la CLE ($1) seulement, apres la copie
  local d=$1 s u=$1/etc/systemd/system
  # Rien n'est retire : un service masque revient a la prochaine mise a jour "exacte".
  #   NetworkManager-wait-online  7 a 8,6 s avant la fin du demarrage (pour cups-browsed)
  #   ModemManager                cles 4G ; phpsessionclean, lynis : entretien d'un serveur
  #   smartmontools               pose plus bas pour "fiche" ; son service ne sert pas
  set -- NetworkManager-wait-online.service ModemManager.service phpsessionclean.timer \
    lynis.timer smartmontools.service smartd.service
  # fail2ban garde la porte de ssh : il ne part que si ssh est ferme.
  if compgen -G "$u/*.wants/ssh.*" >/dev/null || compgen -G "$u/*.wants/ssh@*" >/dev/null
  then echo "fail2ban garde : ssh est ouvert" ; else set -- "$@" fail2ban.service ; fi
  mkdir -p "$u"
  for s ; do
    [ -f "$u/$s" ] && [ ! -L "$u/$s" ] && { echo "$s : ecrit a la main, laisse" ; continue ; }
    ln -sfn /dev/null "$u/$s" || stop "service $s"
  done
  # Le ventilateur : le service reste, pour la cle demarree sur un Mac Pro 2013, et la seulement.
  if [ -e "$u/macpro-fan.service" ] ; then
    mkdir -p "$u/macpro-fan.service.d"
    printf '[Service]\nExecCondition=/bin/grep -qx MacPro6,1 /sys/class/dmi/id/product_name\n' \
      > "$u/macpro-fan.service.d/fusion.conf"
  fi
  # GRUB : pas de menu. Une seconde reste, pour Echap : a zero, plus de secours en EFI.
  mkdir -p "$d/etc/default/grub.d"
  cat > "$d/etc/default/grub.d/zz-fusion.cfg" <<'FIN'
# Pose par le cloner (mode workstation). Echap au demarrage : le menu.
GRUB_TIMEOUT=1
GRUB_TIMEOUT_STYLE=hidden
# "quiet" sans "systemd.show_status=1", qui fait defiler les lignes malgre lui :
# seuls les echecs se montrent encore.
L=quiet
for m in $GRUB_CMDLINE_LINUX_DEFAULT ; do
  case "$m" in quiet|systemd.show_status=*) ;; *) L="$L $m" ;; esac
done
GRUB_CMDLINE_LINUX_DEFAULT=$L
FIN
  echo workstation > "$d/etc/fusion-2005-mode"
  [ -n "$ESSAI" ] || [ -x "$d/usr/sbin/smartctl" ] && return
  # smartctl, pour l'usure des disques. Sans reseau : tant pis, la fiche le dira.
  printf '#!/bin/sh\nexit 101\n' > "$d/usr/sbin/policy-rc.d" ; chmod 755 "$d/usr/sbin/policy-rc.d"
  DEBIAN_FRONTEND=noninteractive chroot "$d" apt-get install -y --no-install-recommends smartmontools ||
    echo "(note : smartctl non pose, reseau ? Le clone est bon sans lui)"
  rm -f "$d/usr/sbin/policy-rc.d"
}
paquets_manquants() {          # openbox : plein ecran et fenetres ; wmctrl : un programme deja ouvert passe devant
  local p m="" ; for p in openbox wmctrl ; do [ -x "$1/usr/bin/$p" ] || m="$m $p" ; done
  echo "${m# }"
}
# poser.sh, son lanceur et l'icone du dossier : de classic-mac-tools, tels quels (emprunts/ORIGINE.txt,
# licence MIT). voile.sh est a nous : ces lanceurs sont pour Mac OS 9, Tiger ne les montre pas.
poser_lanceurs() {             # poser_lanceurs DOSSIER
  base64 -d <<'FIN_POSER' | tar -xJ -C "$1" --no-same-owner || stop "lanceurs de Mac OS 9"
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
FIN_POSER
  cat > "$1/voile.sh" <<'FIN_VOILE'
#!/bin/sh
# voile.sh DOSSIER_PARTAGE cacher|montrer : les lanceurs (createur HLan) de "Applications Unix",
# par le drapeau "invisible" du Finder (octet 58 de leur fichier "._", bit 0x40). Rien d'autre.
cd "$1/Applications Unix" 2>/dev/null || exit 0
for f in ._* ; do
  [ "$(dd if="./$f" bs=1 skip=54 count=4 2>/dev/null)" = HLan ] || continue
  a=$(od -An -tu1 -j58 -N1 "./$f" | tr -d ' ') ; b=$((a & ~64)) ; [ "$2" = cacher ] && b=$((b | 64))
  # shellcheck disable=SC2059
  [ "$a" = "$b" ] || printf "\\$(printf %03o $b)" | dd of="./$f" bs=1 seek=58 conv=notrunc 2>/dev/null
done
FIN_VOILE
  chmod 644 "$1"/poser.sh "$1"/voile.sh "$1"/lanceur.appledouble "$1"/applications-unix.tar.gz
}
session_fusion() {             # la session sans bureau (essai) : Ptolemy-Ports seul a l'ecran
  local d p
  cat > "$1/usr/local/bin/fusion-2005-session" <<'FIN_SESSION'
#!/bin/sh
# fusion-2005-session (f15, essai) - la session sans bureau de Fusion-2005.
# Ptolemy-Ports (PP) seul a l'ecran : personne pour lui prendre une touche ou un coin.
#   Eteindre dans Tiger    : l'ordinateur s'eteint.
#   Redemarrer dans Tiger  : Tiger seul redemarre (PP se relance dans le meme processus).
#   Firefox, le terminal   : des icones, dossier "Applications Unix" du dossier partage de PP.
#   Changer de session     : une icone aussi ; Tiger s'eteint, retour a l'ecran de connexion.
# Ce qui s'est passe : ~/.fusion-2005-session.log
exec > "$HOME/.fusion-2005-session.log" 2>&1
echo "fusion-2005-session f15 $(date '+%F %T'), $(cut -d. -f1 /proc/uptime) s apres le depart du noyau"
P="$HOME/.local/bin/ptolemy-ports" ; R="$HOME/.config/Ptolemy-Ports/prefs"
D=$(sed -n 's/^disk //p' "$R" 2>/dev/null | tail -1)
dit() {                        # le dire a l'ecran, puis rendre la main
  echo "$1"
  if command -v xmessage >/dev/null 2>&1 ; then
    xmessage -center -timeout 30 "$1  Retour a l'ecran de connexion (30 secondes, ou le bouton)."
  else sleep 5 ; fi
}
eteindre() {                   # le Mac est eteint : l'ordinateur aussi, sauf si l'on choisit une autre session
  echo "$(date +%T) eteindre, ou une autre session ?"
  if command -v xmessage >/dev/null 2>&1 ; then
    xmessage -center -timeout 10 -buttons "Une autre session:11,Eteindre l'ordinateur:10" \
      -default "Eteindre l'ordinateur" "
  $1 est eteint.  L'ordinateur s'eteindra dans dix secondes.
"
    [ $? = 11 ] && { echo "$(date +%T) une autre session" ; return ; }
  fi
  echo "$(date +%T) eteindre l'ordinateur"
  if systemctl --no-ask-password poweroff ; then sleep 60     # systemd ferme la session
  else dit "$1 est eteint, mais Linux a refuse d'eteindre l'ordinateur." ; fi
}
present() { for p ; do command -v "$p" && return ; done ; return 1 ; }     # le premier qui existe

# --- Les icones : Tiger ecrit un fichier "demande.NUMERO" dans l'icone, la boucle plus bas
# le voit et l'efface. Un nom neuf a chaque clic : Tiger garde un moment les noms d'avant.
# Rien n'est installe dans Tiger, et il ne choisit que dans cette liste : aucun texte venu
# de lui n'est execute. Recrites sur place a chaque session : un alias du Dock les garde.
icone() {                      # nom, et ce que Tiger fait ensuite
  a="$L/$1.app/Contents"
  mkdir -p "$a/MacOS" || return
  i="/usr/local/share/fusion-2005/$1.icns" ; k=""          # son dessin, s'il y en a un (icones.txz)
  if [ -f "$i" ] ; then
    k="<key>CFBundleIconFile</key><string>icone.icns</string>"
    cmp -s "$i" "$a/Resources/icone.icns" || { mkdir -p "$a/Resources" && cp "$i" "$a/Resources/icone.icns" && NEUVE=oui ; }
  fi
  cat > "$a/Info.plist" <<FIN
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple Computer//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>demander</string>
<key>CFBundleIdentifier</key><string>alollini.fusion-2005.$(echo "$1" | tr -d ' ')</string>
<key>CFBundleName</key><string>$1</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><string>1</string>
$k
</dict></plist>
FIN
  printf '%s\n' '#!/bin/sh' "# Fusion-2005 : demande \"$1\" a Linux, qui regarde ce fichier chaque seconde." \
    ': > "${0%/*}/../demande.$$"' "$2" > "$a/MacOS/demander"
  chmod 755 "$a/MacOS/demander" ; rm -f "$a"/demande.*    # une demande d'hier ne compte plus
  [ -n "$NEUVE" ] && touch "$L/$1.app" ; NEUVE=""          # le Finder relit alors l'application
}
demande() { set -- "$L/$1.app/Contents"/demande.* ; [ -e "$1" ] && rm -f "$@" ; }
# Sous Trinity, Q4OS range les reglages des programmes dans ~/.configtde, et non ~/.config : sans
# cette ligne, Firefox ouvre ici un profil neuf, et le terminal perd ses raccourcis (Alex, f10).
X="$HOME/.configtde" ; [ -d "$X" ] || X=${XDG_CONFIG_HOME:-$HOME/.config}
ouvre() {                      # comme le Dock : deja ouvert, il passe devant ; sinon il est lance
  wmctrl -xa "$1" 2>/dev/null && return
  echo "$(date +%T) $2 (reglages : $X)" ; XDG_CONFIG_HOME="$X" "$2" & DERNIER=$!
}

xsetroot -solid black 2>/dev/null
if [ ! -x "$P" ] ; then
  dit "Ptolemy-Ports n'est pas installe pour cet utilisateur : $P." ; exit
elif [ -z "$D" ] || [ ! -e "$D" ] ; then
  dit "Le disque Mac de Ptolemy-Ports manque : ${D:-aucun dans ses reglages}. A regler dans une session Trinity." ; exit
fi

# --- Un gestionnaire de fenetres : le plein ecran de PP se demande a lui (sans lui, une
# image reduite au milieu du noir : Alex, f3). openbox, avec nos regles a nous : PP prend tout
# l'ecran ; Firefox et le terminal sont des fenetres, Tiger se voit autour (Alex, 2 janv.). Un clic
# sur Tiger le ramene devant ; l'icone du programme ramene sa fenetre. Aucune touche pour lui.
G="" ; O=/usr/local/share/fusion-2005/openbox.xml
if command -v openbox >/dev/null 2>&1 && [ -f $O ] ; then openbox --config-file $O --sm-disable & G=$!
elif command -v matchbox-window-manager >/dev/null 2>&1 ; then       # avant f14 : tout en plein ecran
  case $(sed -n 's/^screen //p' "$R" | tail -1) in dga/*) B=yes ;; *) B=no ;; esac
  matchbox-window-manager -use_titlebar $B -kbdconfig /dev/null & G=$!
else echo "openbox absent : le plein ecran peut ne pas prendre tout l'ecran" ; fi

F=$(present firefox firefox-esr) ; T=$(present lxterminal x-terminal-emulator)
S=$(sed -n 's/^extfs[2-8]\{0,1\} //p' "$R" | while IFS= read -r d ; do    # le premier dossier partage
      [ -d "$d" ] && [ -w "$d" ] && { printf '%s\n' "$d" ; break ; } ; done)
NEUVE="" ; L="$S/Applications Unix"        # un seul nom partout (ORCHESTRE 009) ; l'ancien dossier est renomme
[ -n "$S" ] && [ -d "$S/Applications Linux" ] && [ ! -e "$L" ] && mv "$S/Applications Linux" "$L"
if [ -n "$S" ] ; then
  [ -n "$F" ] && icone Firefox
  [ -n "$T" ] && icone Terminal
  icone "Changer de session" "osascript -e 'tell application \"Finder\" to shut down'"
  O=/usr/local/share/fusion-2005 ; sh $O/poser.sh "/EMULATION/Applications Unix" "$S"      # l'icone du dossier
  sh $O/voile.sh "$S" cacher                               # et ses lanceurs, pour Mac OS 9 : Tiger ne les voit pas
  echo "icones : $L"
else L=/nulle-part ; echo "aucun dossier partage dans les reglages de Ptolemy-Ports : pas d'icones" ; fi

echo "disque : $D" ; DEBUT=$(date +%s) ; CHANGER="" ; TERM_OUVERT="" ; DERNIER=""
# --- La batterie : le menu de Tiger ne la montre pas encore (demande a Ptolemy-Ports).
# En attendant : sur batterie, a 10 % puis a 5 %, le dire par-dessus Tiger.
BAT=${FUSION_BATTERIE:-/sys/class/power_supply} ; SEUIL=100 ; TOUR=0
batterie() {
  for b in "$BAT"/* ; do
    [ "$(cat "$b/type" 2>/dev/null)" = Battery ] || continue
    [ "$(cat "$b/status" 2>/dev/null)" = Discharging ] || { SEUIL=100 ; return ; }
    c=$(cat "$b/capacity" 2>/dev/null) ; case "$c" in ''|*[!0-9]*) return ;; esac
    for s in 5 10 ; do
      if [ "$c" -le $s ] && [ "$SEUIL" -gt $s ] ; then
        SEUIL=$s ; echo "$(date +%T) batterie : $c %"
        xmessage -center "Batterie : $c %.  Branchez le secteur, ou eteignez le Mac (menu Pomme, Eteindre)." &
        return
      fi
    done
    return
  done
}
"$P" & PP=$!
while kill -0 $PP 2>/dev/null ; do
  demande Firefox && ouvre firefox "$F"
  if demande Terminal ; then
    DERNIER="" ; ouvre "${T##*/}" "$T"
    # Le premier terminal tient toutes ses fenetres : c'est lui qu'il faudra attendre.
    [ -n "$DERNIER" ] && ! kill -0 "$TERM_OUVERT" 2>/dev/null && TERM_OUVERT=$DERNIER
  fi
  demande "Changer de session" && CHANGER=oui
  TOUR=$((TOUR + 1)) ; [ $((TOUR % 30)) = 0 ] && batterie     # pas avant 30 s : la fenetre du Mac la couvrirait
  sleep 1
done
wait $PP ; C=$? ; DUREE=$(($(date +%s) - DEBUT))
echo "$(date +%T) ptolemy-ports a rendu $C apres $DUREE s"

# --- Un terminal encore ouvert (un clonage ?) : le laisser finir avant d'eteindre.
if [ -n "$TERM_OUVERT" ] && kill -0 "$TERM_OUVERT" 2>/dev/null ; then
  echo "$(date +%T) un terminal est ouvert : attendre qu'il soit ferme" ; wait "$TERM_OUVERT"
fi
# 0 : Tiger s'est eteint lui-meme. Avant 30 s Tiger n'est pas la : c'est la fenetre de
# reglages de PP qu'on a quittee (p10 rend 0 aussi). Tout autre nombre : une erreur.
if [ $C = 0 ] && [ $DUREE -ge 30 ] && [ -z "$CHANGER" ] ; then
  eteindre Tiger
fi
[ -n "$G" ] && kill "$G" 2>/dev/null
echo "fin $(date '+%F %T')"
FIN_SESSION
  mkdir -p "$1$D_ICONES"
  cat > "$1$D_ICONES/openbox.xml" <<'FIN_OPENBOX'
<?xml version="1.0" encoding="UTF-8"?>
<openbox_config xmlns="http://openbox.org/3.4/rc">
<focus><focusNew>yes</focusNew><followMouse>no</followMouse><focusLast>yes</focusLast><raiseOnFocus>no</raiseOnFocus></focus>
<placement><policy>Smart</policy><center>yes</center></placement>
<theme><name>Clearlooks</name><titleLayout>CIL</titleLayout><keepBorder>yes</keepBorder></theme>
<desktops><number>1</number><popupTime>0</popupTime></desktops>
<resize><drawContents>yes</drawContents><popupShow>Never</popupShow></resize>
<keyboard></keyboard>
<mouse><dragThreshold>3</dragThreshold><doubleClickTime>400</doubleClickTime><screenEdgeWarpTime>0</screenEdgeWarpTime><screenEdgeWarpMouse>false</screenEdgeWarpMouse>
<context name="Client"><mousebind button="Left" action="Press"><action name="Focus"/><action name="Raise"/></mousebind></context>
<context name="Titlebar"><mousebind button="Left" action="Press"><action name="Focus"/><action name="Raise"/></mousebind><mousebind button="Left" action="Drag"><action name="Move"/></mousebind></context>
<context name="Top"><mousebind button="Left" action="Drag"><action name="Resize"><edge>top</edge></action></mousebind></context>
<context name="Left"><mousebind button="Left" action="Drag"><action name="Resize"><edge>left</edge></action></mousebind></context>
<context name="Right"><mousebind button="Left" action="Drag"><action name="Resize"><edge>right</edge></action></mousebind></context>
<context name="Bottom"><mousebind button="Left" action="Drag"><action name="Resize"><edge>bottom</edge></action></mousebind></context>
<context name="BLCorner"><mousebind button="Left" action="Drag"><action name="Resize"/></mousebind></context>
<context name="BRCorner"><mousebind button="Left" action="Drag"><action name="Resize"/></mousebind></context>
<context name="Close"><mousebind button="Left" action="Click"><action name="Close"/></mousebind></context>
<context name="Iconify"><mousebind button="Left" action="Click"><action name="Iconify"/></mousebind></context>
</mouse>
<applications>
<application class="ptolemy*"><decor>no</decor><maximized>yes</maximized></application>
<application type="normal" class="firefox*"><maximized>no</maximized><fullscreen>no</fullscreen><size><width>85%</width><height>85%</height></size><position force="yes"><x>center</x><y>center</y></position></application>
<application type="normal" class="Lxterminal"><maximized>no</maximized></application>
</applications>
</openbox_config>
FIN_OPENBOX
  cat > "$1/usr/local/bin/fusion-1999-session" <<'FIN_SESSION'
#!/bin/sh
# fusion-1999-session (f15, essai) - la meme idee que Fusion-2005, pour une machine plus modeste :
# ShapeShiftShaver (SSS, r94 ou plus) et Mac OS 9 seuls a l'ecran, sans bureau ni gestionnaire de
# fenetres. Tout le clavier est au Mac ; les touches des lumieres sont au systeme (touches-mac).
#   Eteindre dans Mac OS   : l'ordinateur s'eteint (SSS rend 0, et seulement dans ce cas).
#   Changer de session     : dans "Applications Unix" ; ou Eteindre, puis le bouton (dix secondes).
#   Ctrl+Alt+Echap         : SSS s'arrete, retour a l'ecran de connexion. C'est une coupure de
#                            courant pour le Mac : enregistrer d'abord.
#   Ctrl+Alt+virgule       : les reglages de SSS.
# Ce qui s'est passe : ~/.fusion-1999-session.log
exec > "$HOME/.fusion-1999-session.log" 2>&1
echo "fusion-1999-session f15 $(date '+%F %T'), $(cut -d. -f1 /proc/uptime) s apres le depart du noyau"
dit() {                        # le dire a l'ecran, puis rendre la main
  echo "$1"
  if command -v xmessage >/dev/null 2>&1 ; then xmessage -center -timeout 30 "$1  Retour a l'ecran de connexion."
  else sleep 5 ; fi
}
eteindre() {                   # le Mac est eteint : l'ordinateur aussi, sauf si l'on choisit une autre session
  echo "$(date +%T) eteindre, ou une autre session ?"
  if command -v xmessage >/dev/null 2>&1 ; then
    xmessage -center -timeout 10 -buttons "Une autre session:11,Eteindre l'ordinateur:10" \
      -default "Eteindre l'ordinateur" "
  $1 est eteint.  L'ordinateur s'eteindra dans dix secondes.
"
    [ $? = 11 ] && { echo "$(date +%T) une autre session" ; return ; }
  fi
  echo "$(date +%T) eteindre l'ordinateur"
  if systemctl --no-ask-password poweroff ; then sleep 60     # systemd ferme la session
  else dit "$1 est eteint, mais Linux a refuse d'eteindre l'ordinateur." ; fi
}
S="$HOME/.local/bin/ShapeShiftShaver" ; X="$HOME/.configtde"
xsetroot -solid black 2>/dev/null
[ -x "$S" ] || { dit "ShapeShiftShaver n'est pas installe pour cet utilisateur : $S." ; exit ; }
# Les reglages de la session Trinity (Q4OS les met dans ~/.configtde), s'il y en a.
[ -f "$X/ShapeShiftShaver/prefs" ] && export XDG_CONFIG_HOME="$X"
# Le premier disque de ses reglages est celui du demarrage : absent, le dire plutot qu'un "?".
for R in "$HOME/.local/share/ShapeShiftShaver/prefs" "$HOME/.shapeshiftshaver_prefs" \
         "${XDG_CONFIG_HOME:-$HOME/.config}/ShapeShiftShaver/prefs" ; do [ -f "$R" ] && break ; done
D=$(sed -n 's/^disk \*\{0,1\}//p' "$R" 2>/dev/null | head -1) ; echo "reglages : $R ; disque : $D"
case "$D" in /*) [ -e "$D" ] || { dit "Le disque Mac OS 9 manque : $D. A regler dans une session Trinity." ; exit ; } ;; esac
# openbox, comme dans Fusion-2005 : Firefox et le terminal, ouverts depuis Mac OS, ont un cadre.
G="" ; O=/usr/local/share/fusion-2005
command -v openbox >/dev/null 2>&1 && [ -f $O/openbox.xml ] && { openbox --config-file $O/openbox.xml --sm-disable & G=$! ; }
# "Applications Unix" du dossier partage : un lanceur par programme de la liste (poser.sh, de
# classic-mac-tools). Il faut un SSS qui a la porte 'SSSl' ; sinon le lanceur le dit.
M="${XDG_RUNTIME_DIR:-$HOME/.cache}/fusion-changer" ; rm -f "$M"
sed -n 's/^extfs //p' "$R" 2>/dev/null | while IFS= read -r d ; do
  [ -d "$d" ] && [ -w "$d" ] || continue
  echo "lanceurs : $d" ; sh $O/poser.sh "/EMULATION/Applications Unix" "$d" ; sh $O/voile.sh "$d" montrer ; break ; done
"$S" --fusion ; C=$?
echo "$(date +%T) ShapeShiftShaver a rendu $C"
if [ $C = 0 ] && [ -e "$M" ] ; then echo "$(date +%T) Changer de session, demande dans Mac OS"
elif [ $C = 0 ] ; then eteindre "Mac OS"
elif [ $C != 97 ] ; then dit "ShapeShiftShaver s'est arrete sur une erreur ($C)."
fi
[ -n "$G" ] && kill "$G" 2>/dev/null
echo "fin $(date '+%F %T')"
FIN_SESSION
  chmod 755 "$1/usr/local/bin/fusion-2005-session" "$1/usr/local/bin/fusion-1999-session" || stop "session Fusion"
  # La liste de ce que Mac OS 9 peut faire lancer (ORCHESTRE 009, C ; "hote_lance") : des fichiers
  # .desktop, a root, hors de tout dossier partage. Le nom du fichier est celui que l'on voit.
  d="$1/EMULATION/Applications Unix" ; mkdir -p "$d" && chmod 755 "$1/EMULATION" "$d"
  for p in Firefox:firefox Firefox:firefox-esr Terminal:lxterminal ; do
    [ -f "$1/usr/share/applications/${p#*:}.desktop" ] && [ ! -e "$d/${p%:*}.desktop" ] &&
      install -m 644 "$1/usr/share/applications/${p#*:}.desktop" "$d/${p%:*}.desktop"
  done
  cmp -s "$d/LXTerminal.desktop" "$d/Terminal.desktop" && rm -f "$d/LXTerminal.desktop"        # son nom jusqu'a f14
  printf '%s\n' "[Desktop Entry]" Type=Application "Name=Changer de session" \
    Exec=/usr/local/bin/fusion-changer X-HoteLance-Mac=eteindre > "$d/Changer de session.desktop"
  printf '%s\n' '#!/bin/sh' '# note, pour fusion-1999-session, que l on veut une autre session' \
    ': > "${XDG_RUNTIME_DIR:-$HOME/.cache}/fusion-changer"' > "$1/usr/local/bin/fusion-changer"
  chmod 644 "$d/Changer de session.desktop" ; chmod 755 "$1/usr/local/bin/fusion-changer"
  poser_lanceurs "$1$D_ICONES"
  p=$(paquets_manquants "$1")
  if [ -n "$p" ] ; then
    if [ -z "$1$ESSAI" ] ; then                                # la source est ce systeme : les installer
      echo "Installation de $p (session Fusion-2005)..."
      # shellcheck disable=SC2086
      DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends $p ||
        stop "paquets non installes (reseau ?). A la main :  sudo apt install $p  puis relancer"
      # openbox arrive ici avec nous : sa propre ligne n'a rien a faire a l'ecran de connexion
      case "$p" in *openbox*) dpkg-divert --local --rename --quiet --add /usr/share/xsessions/openbox.desktop ;; esac
    else echo "(essai : $p absent de la source, non installe)" ; fi
  fi
  for d in "$1/usr/share/xsessions" "$1/opt/trinity/share/apps/tdm/sessions" ; do
    [ "$d" = "$1/usr/share/xsessions" ] && mkdir -p "$d"
    [ -d "$d" ] || continue
    for p in "2005:Mac OS X Tiger" "1999:Mac OS 9" ; do
      printf '%s\n' "[Desktop Entry]" Type=XSession "Name=Fusion-${p%:*}" \
        "Comment=${p#*:} seul a l'ecran, sans bureau (essai)" \
        "Exec=/usr/local/bin/fusion-${p%:*}-session" > "$d/fusion-${p%:*}.desktop"
    done
    # L'ecran de connexion (TDM) lit ce fichier en root pour dresser sa liste, puis au
    # nom de l'utilisateur pour lancer la session. Ferme a l'utilisateur, la session est
    # proposee mais ne part pas : Xsession recoit un nom vide (vu par Alex, f1).
    # Un fichier qui existe garde ses droits quand on le recrit : les redonner.
    chmod 644 "$d/fusion-2005.desktop" "$d/fusion-1999.desktop" && chmod a+rx "$d" || stop "session Fusion"
  done
}
# Le menu de demarrage d'un Mac (touche alt) : un nom et une icone, pour voir sans hesiter une cle
# ou un disque interne, et Linux, pas Mac OS. Dessines par outils/demarrage-mac.py ; l'idee et les
# formats sont de TenLives (github.com/Jab-Bonstein/TenLives, licence MIT). Un echec n'arrete rien.
enseigne() {                   # enseigne PARTITION-EFI-MONTEE cle|disque [IMAGE.icns de l'utilisateur]
  local t f ; t=$(mktemp -d) || return ; mkdir -p "$1/EFI/BOOT"
  base64 -d <<'FIN_ENSEIGNE' | tar -xJ -C "$t" 2>/dev/null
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
FIN_ENSEIGNE
  [ -f "${3-}" ] && cp "$3" "$t/$2.icns"
  for f in disk_label disk_label_2x contentDetails ; do cp "$t/$2.$f" "$1/EFI/BOOT/.$f" ; done 2>/dev/null &&
    cp "$t/$2.contentDetails" "$1/EFI/BOOT/.disk_label.contentDetails" && cp "$t/$2.icns" "$1/.VolumeIcon.icns" ||
    echo "(note : nom et icone du menu de demarrage non poses ; la cle demarre quand meme, \"EFI Boot\")"
  rm -rf "$t"
}
# Un serveur garde la protection de l'adresse 0 (ORCHESTRE 014) : un poste a pu l'ouvrir pour SSS.
MMAP='^[[:space:]]*-?vm[./]mmap_min_addr[[:space:]]*='
regle_mmap() { grep -lE "$MMAP" "$1"/etc/sysctl.conf "$1"/etc/sysctl.d/*.conf 2>/dev/null ; }
sans_mmap() {                  # sans_mmap CLONE
  local f ; while IFS= read -r f ; do [ -L "$f" ] || sed -i -E "s|$MMAP|# ote par le cloner (serveur) : &|" "$f" ; done < <(regle_mmap "$1")
  [ -z "$(regle_mmap "$1")" ] || stop "vm.mmap_min_addr reste regle sur le clone serveur"
}
# Le temoin : un systeme clone pose un fichier en demarrant et l'efface en s'eteignant. Un portable
# qui DORT avec sa cle la croit inchangee au reveil (Linux garde un disque USB rebranche pour le
# meme) : si on l'a recopiee entre-temps, il y ecrit ses vieilles donnees et la detruit (Alex, 1er janv.).
TEMOIN=/var/lib/fusion-2005/en-marche
temoin() {                     # temoin CLONE
  local u=$1/etc/systemd/system ; mkdir -p "$u/multi-user.target.wants" "$1${TEMOIN%/*}" ; rm -f "$1$TEMOIN"
  cat > "$u/fusion-temoin.service" <<FIN
# Pose par le cloner de Fusion-2005 : dit au prochain clonage si ce systeme a ete bien eteint.
[Unit]
Description=Temoin de marche, lu par le cloner
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/sh -c 'echo "\$\$(cat /sys/class/dmi/id/product_name), \$\$(date "+%%F %%H:%%M")" > $TEMOIN ; sync'
ExecStop=/bin/rm -f $TEMOIN
[Install]
WantedBy=multi-user.target
FIN
  ln -sfn ../fusion-temoin.service "$u/multi-user.target.wants/fusion-temoin.service"
}
mal_eteint() {                 # mal_eteint PARTITION -> ce que dit le temoin reste sur ce clone ; 2 : illisible
  local m r=1 ; m=$(mktemp -d) || return 1
  if mount -o ro,rescue=nologreplay,subvol=@ "$1" "$m" 2>/dev/null ||          # sans rien y ecrire
     { findmnt -n -S "$1" >/dev/null && mount -o ro,subvol=@ "$1" "$m" 2>/dev/null ; } ; then
    [ -f "$m$TEMOIN" ] && { head -c 100 "$m$TEMOIN" | tr -cd '[:print:]' ; r=0 ; }
    umount "$m"
  else r=2 ; fi
  rmdir "$m" ; return $r
}
ferme() { [ -e "$1" ] && [ -z "$(find "$1" -maxdepth 0 -perm -o=r 2>/dev/null)" ] ; }   # les autres ne le lisent pas
perso() { cat <<'FIN_PERSO'
#!/bin/bash
# personnaliser.sh - donne a un clone Q4OS son nom, son utilisateur, son mot
# de passe et son role (poste ou serveur). Projet "linux save old macs".
#
# A lancer UNE fois, sur le clone, en root, en console texte (Fn+Ctrl+Alt+F2 sur un Mac),
# AVANT toute connexion graphique :      bash /root/personnaliser.sh
# L'utilisateur d'origine est celui de /etc/cloner.conf (utilisateur=), sinon
# le premier compte (numero 1000) ; un autre nom : bash personnaliser.sh nom
#
# Trousseau : il n'est pas converti, il est efface. Il renait a la premiere
# connexion graphique, ouvert par le nouveau mot de passe. Un seul mot de
# passe ouvre donc la session et le trousseau.

set -u
[ "$(id -u)" -eq 0 ] || { echo "A lancer en root, en console texte."; exit 1; }
ANCIEN=${1:-$(sed -n 's/^utilisateur=//p' /etc/cloner.conf 2>/dev/null | head -1)}
ANCIEN=${ANCIEN:-$(id -nu 1000 2>/dev/null)}
id "$ANCIEN" >/dev/null 2>&1 || { echo "Utilisateur $ANCIEN introuvable."; exit 1; }

echo "=== Personnalisation de ce clone (Ctrl+C pour abandonner) ==="
echo "Machine actuelle : $(hostname) ; utilisateur actuel : $ANCIEN"

# --- 1. Questions -----------------------------------------------------------
while :; do
  read -rp "Nom de la machine (minuscules, chiffres, tirets) : " MACHINE
  [[ $MACHINE =~ ^[a-z0-9][a-z0-9-]{0,30}$ ]] && break
  echo "  Nom refuse."
done
while :; do
  read -rp "Nom de l'utilisateur (Entree = garder $ANCIEN) : " NOUVEAU
  NOUVEAU=${NOUVEAU:-$ANCIEN}
  [[ $NOUVEAU =~ ^[a-z][a-z0-9_-]{0,30}$ ]] || { echo "  Nom refuse."; continue; }
  [ "$NOUVEAU" = "$ANCIEN" ] && break
  id "$NOUVEAU" >/dev/null 2>&1 && { echo "  Ce nom existe deja."; continue; }
  break
done
read -rp "Nom complet affiche (ex. Marie D.) (Entree = aucun) : " COMPLET
while :; do
  read -rp "Role : p = poste (sans site web), s = serveur [p] : " ROLE
  ROLE=${ROLE:-p}
  [[ $ROLE =~ ^[ps]$ ]] && break
done
echo
echo "  machine : $MACHINE   utilisateur : $NOUVEAU   role : $ROLE"
read -rp "On y va ? (o/N) " OK
[ "$OK" = "o" ] || { echo "Abandon, rien n'est change."; exit 0; }

# --- 2. Plus aucun programme de l'ancien utilisateur ------------------------
loginctl terminate-user "$ANCIEN" 2>/dev/null
sleep 3
pkill -u "$ANCIEN" 2>/dev/null; sleep 2; pkill -9 -u "$ANCIEN" 2>/dev/null; sleep 1
if pgrep -u "$ANCIEN" >/dev/null; then
  echo "!!! Des programmes de $ANCIEN tournent encore : arret, rien n'est change."
  exit 1
fi

# --- 3. Utilisateur ---------------------------------------------------------
if [ "$NOUVEAU" != "$ANCIEN" ]; then
  usermod -l "$NOUVEAU" -m -d "/home/$NOUVEAU" "$ANCIEN" || { echo "!!! usermod a echoue."; exit 1; }
  groupmod -n "$NOUVEAU" "$ANCIEN" 2>/dev/null
  # ecran de connexion : presenter le nouveau nom
  for T in $(grep -rlE "^(DefaultUser|AutoLoginUser)=$ANCIEN$" /etc/trinity 2>/dev/null); do
    sed -i -E "s/^(DefaultUser|AutoLoginUser)=$ANCIEN$/\1=$NOUVEAU/" "$T"
  done
  # reglages qui citent l'ancien dossier (petits fichiers texte seulement ;
  # Firefox, Dropbox et les caches ne sont pas touches)
  H="/home/$NOUVEAU"
  find "$H" -xdev \( -path "$H/.mozilla" -o -path "$H/.cache" -o -path "$H/Dropbox" \
       -o -path "$H/.dropbox-dist" \) -prune -o -type f -size -1024k -print0 2>/dev/null |
    xargs -0 -r grep -IlZ "/home/$ANCIEN" 2>/dev/null |
    xargs -0 -r sed -i -E "s#/home/$ANCIEN([/\"' :]|\$)#/home/$NOUVEAU\1#g"
fi
[ -n "$COMPLET" ] && chfn -f "$COMPLET" "$NOUVEAU" >/dev/null

# --- 4. Mot de passe et trousseau -------------------------------------------
echo
echo "Mot de passe de $NOUVEAU (il ouvrira la session ET le trousseau) :"
until passwd "$NOUVEAU"; do echo "  Recommencons."; done
rm -rf "/home/$NOUVEAU/.local/share/keyrings"

# --- 5. Nom de la machine ---------------------------------------------------
hostnamectl set-hostname "$MACHINE"
if grep -q '^127\.0\.1\.1' /etc/hosts; then
  sed -i "s/^127\.0\.1\.1.*/127.0.1.1\t$MACHINE/" /etc/hosts
else
  printf '127.0.1.1\t%s\n' "$MACHINE" >> /etc/hosts
fi

# --- 6. Role ----------------------------------------------------------------
SERVICES="apache2 postgresql certbot.timer $(systemctl list-unit-files 'php*-fpm.service' --no-legend 2>/dev/null | awk '{print $1}')"
for s in $SERVICES; do
  systemctl list-unit-files "$s" --no-legend 2>/dev/null | grep -q . || continue
  if [ "$ROLE" = "p" ]; then systemctl disable "$s" >/dev/null 2>&1
  else systemctl enable "$s" >/dev/null 2>&1; fi
done

if [ "$ROLE" = s ]; then    # un serveur garde la protection de l'adresse 0
  sed -i -E 's|^[[:space:]]*-?vm[./]mmap_min_addr[[:space:]]*=|# ote (serveur) : &|' $(find /etc/sysctl.conf /etc/sysctl.d -type f 2>/dev/null)
fi

# --- 7. Controle : on affiche, on ne suppose pas ----------------------------
echo
echo "=== CONTROLE ==="
echo "machine      : $(hostname) ; $(grep '^127\.0\.1\.1' /etc/hosts)"
echo "utilisateur  : $(id "$NOUVEAU")"
echo "dossier      : $(getent passwd "$NOUVEAU" | cut -d: -f6)"
N=$(grep -cE '^-(auth|session).*pam_gnome_keyring' /etc/pam.d/tdm-trinity 2>/dev/null)
echo "trousseau    : ${N:-0} ligne(s) PAM sur 2 (0 ou 1 : lancer trousseau-systeme.sh)"
echo "auto-login   : $(grep -rh '^AutoLoginEnable' /etc/trinity 2>/dev/null | head -1) (attendu : false)"
for s in $SERVICES; do
  systemctl list-unit-files "$s" --no-legend 2>/dev/null | grep -q . || continue
  printf 'service      : %-22s %s\n' "$s" "$(systemctl is-enabled "$s" 2>/dev/null)"
done
RESTE=$(grep -rl "/home/$ANCIEN" /etc/fstab /etc/systemd/system /etc/trinity 2>/dev/null)
[ "$NOUVEAU" != "$ANCIEN" ] && [ -n "$RESTE" ] && { echo "A corriger a la main (ancien dossier cite) :"; echo "$RESTE"; }
echo
echo "Fini. Tapez : reboot    puis connectez-vous AVEC le mot de passe."
FIN_PERSO
}
trap 'menage ; exit 1' INT TERM ; trap menage EXIT

[ "$(id -u)" = 0 ] || { echo "A lancer en root :  sudo cloner" ; exit 1 ; }
for c in parted mkfs.btrfs mkfs.vfat rsync btrfs wipefs ; do
  command -v $c >/dev/null || stop "commande absente : $c"
done
MOI=$(readlink -f "$0") ; CONF=${SRC%/}/etc/cloner.conf
# Un cloner.conf ou un fiche.sh pose a cote du script (le navigateur a pu le nommer
# "cloner(1).conf") remplace celui qui est installe s'il est plus recent.
CONF_NEUF=$(plus_recent "$CONF" "${MOI%/*}"/cloner*.conf)
[ -n "$CONF_NEUF" ] && CONF=$CONF_NEUF
FICHE_NEUVE=$(plus_recent "${SRC%/}/usr/local/bin/fiche" "${MOI%/*}"/fiche*.sh)
# Vos icones (icones.txz) : a cote du script, un dossier plus haut, ou dans vos telechargements.
# Sans elles, celles du depot (dessins.txz), qui ne remplacent jamais les votres.
ICONES=$(plus_recent "${SRC%/}$D_ICONES/pose" "${MOI%/*}"/icones*.txz "${MOI%/*}"/../icones*.txz \
  "${SRC%/}"/home/*/{T*chargements,Downloads,Bureau,Desktop}/icones*.txz)
[ -n "$ICONES" ] || [ -e "${SRC%/}$D_ICONES/pose" ] || [ ! -f "${MOI%/*}/dessins.txz" ] || ICONES=${MOI%/*}/dessins.txz
if [ -n "$FICHE_NEUVE" ] ; then                  # bien la notre, et entiere
  { grep -q '^# fiche\.sh - ' "$FICHE_NEUVE" && bash -n "$FICHE_NEUVE" 2>/dev/null ; } || FICHE_NEUVE=""
fi
[ -f "$CONF" ] && lire_conf "$CONF"

# --- 1. Le disque du systeme, puis les disques candidats --------------------
SRCPART=$(findmnt -no SOURCE "$SRC" | sed 's/\[.*//')
SRCDISK=$(lsblk -npo PKNAME "$SRCPART" 2>/dev/null | head -1)
[ -n "$SRCDISK" ] || SRCDISK=$SRCPART
[ -b "$SRCDISK" ] || stop "disque du systeme introuvable"
titre "CLONER $VERSION - disques trouves"
if [ -f "$CONF" ] ; then echo "(valeurs de cette installation : $CONF)"
else echo "(pas de /etc/cloner.conf : reglages generaux)" ; fi
echo "(le disque du systeme, $SRCDISK, n'est jamais propose)"
N=0 ; LISTE=() ; [ -n "$ESSAI" ] && MINI=0 || MINI=8000000000   # ignore < 8 Go
while read -r nom type ; do
  case "$type" in disk) ;; loop) [ -n "$ESSAI" ] || continue ;; *) continue ;; esac
  [ "$nom" = "$SRCDISK" ] && continue
  [ "$(lsblk -dnbo SIZE "$nom")" -gt "$MINI" ] 2>/dev/null || continue
  N=$((N+1)) ; LISTE+=("$nom")
  printf ' %d) %-12s %s  [%s]\n' $N "$nom" \
    "$(lsblk -dno SIZE,TRAN,MODEL "$nom" | tr -s ' ')" "$(etat "$nom")"
done < <(lsblk -dnpo NAME,TYPE)
[ $N -gt 0 ] || stop "aucun autre disque. Brancher la cle, puis relancer."
read -r -p "Numero du disque CIBLE (Entree = abandonner) : " r
case "$r" in ''|*[!0-9]*) stop "abandon" ;; esac
[ "$r" -ge 1 ] && [ "$r" -le $N ] || stop "numero inconnu"
D=${LISTE[$((r-1))]}
[ "$(lsblk -dno TRAN "$D")" = usb ] && { USB=1 ; Z=8 ; } || { USB= ; Z=1 ; }
E=$(etat "$D")

# --- 2. Que faire ------------------------------------------------------------
titre "Que faire sur $D ?  [$E]"
CHOIX=""
case "$E" in *"clone Q4OS"*) CHOIX="${CHOIX}M"
  echo " M) Mettre a jour le clone existant (rapide, le reste n'est pas touche)" ;; esac
case "$E" in *LINUX*) case "$E" in
  *Windows*) echo "    (Windows present : installation a cote non prevue)" ;;
  *) CHOIX="${CHOIX}C"
     echo " C) Creer le clone dans la partition LINUX (macOS est garde)" ;; esac ;; esac
CHOIX="${CHOIX}T"
echo " T) TOUT EFFACER sur ce disque et creer le clone"
case "$E" in *macOS*) case "$E" in *LINUX*|*"clone Q4OS"*) ;; *)
  echo "    Pour garder macOS : voir CLONER-LISEZMOI.txt (partition LINUX)." ;; esac ;; esac
read -r -p "Votre choix [$CHOIX] (Entree = abandonner) : " A
A=$(echo "$A" | tr a-z A-Z)
case "$A" in M|C|T) case "$CHOIX" in *"$A"*) ;; *) stop "choix impossible ici" ;; esac ;;
  *) stop "abandon" ;; esac

SITE=n
if [ -d "${SRC%/}$WEB" ] ; then
  def=n ; [ -n "$SERVEUR" ] && [ "$(hostname)" = "$SERVEUR" ] && def=o
  echo ; echo "Clone SERVEUR = avec le site web, la base et les certificats."
  read -r -p "Clone serveur ? o/n [$def] : " SITE ; SITE=${SITE:-$def}
fi
[ "$SITE" = o ] && GENRE="SERVEUR (avec le site)" || GENRE="POSTE (sans le site)"

MODE=e
if [ -n "$USB$ESSAI" ] && [ "$SITE" != o ] ; then
  echo " e  exact : la copie conforme de ce systeme"
  echo " w  workstation : demarre plus vite (services de serveur masques, pas de menu GRUB)"
  read -r -p "Mode e/w [e] : " MODE ; MODE=${MODE:-e}
  case "$MODE" in e|w) ;; *) stop "reponse non comprise : $MODE" ;; esac
fi

# --- 3. Ce qui ne voyage pas (Dropbox ne voyage JAMAIS, sauf "garder=") ------
mapfile -t TOUS <<'FIN'
/mnt/*
/media/*
/tmp/*
/var/tmp/*
/swapfile
/etc/fstab
/etc/machine-id
/var/lib/dbus/machine-id
/var/cache/apt/archives/*
/var/log/journal/*
/.clone_src
/home/*/Dropbox/
/home/*/.dropbox/
/home/*/.dropbox-dist/
/home/*/.local/share/keyrings/
/home/*/.cache/
FIN
TOUS+=("${EXCLUS[@]}")
if [ "$SITE" = o ] ; then
  TOUS+=("${EXCLUS_S[@]}")
else
  [ -n "${WEB%/*}" ] || stop "dossier du site sans dossier parent : $WEB"
  TOUS+=("${WEB%/*}/*" "/etc/letsencrypt/" "${EXCLUS_P[@]}")
fi
disques_pp > "$TIG"            # l'historique de Ptolemy-Ports : des clones btrfs, que rsync
while IFS= read -r d ; do      # recopierait en entier. Jamais dans un clone.
  TOUS+=("$(motif "$(historique_de "$d")")/")
done < "$TIG"
for d in "${SRC%/}"/home/*/Dropbox ; do     # un Dropbox qui est un lien : son vrai dossier ne voyage pas non plus
  [ -L "$d" ] && d=$(vrai "${d#"${SRC%/}"}") && TOUS+=("$(motif "$d")/")
done
printf '%s\n' "${TOUS[@]}" > "$EXC"
# Ce qui doit voyager quand meme : les "garder=" de cloner.conf, et les dossiers partages que
# nomment les reglages des emulateurs (sans eux, pas de dossier partage dans le Mac).
for d in "${GARDER[@]}" ; do ajoute "$d" cloner.conf ; done
while IFS='|' read -r e d ; do ajoute "$d" "dossier partage de $e" ; done < <(partages)
NEUF=() ; while IFS= read -r d ; do NEUF+=("$d") ; done < <([ "$FUSION" = oui ] && disques_9)
tri_emulation
cat "$TIG" > "$LST" ; [ ${#NEUF[@]} -gt 0 ] && printf '%s\n' "${NEUF[@]#*|}" >> "$LST"
[ ${#CAND[@]} -gt 0 ] && printf '%s\n' "${CAND[@]}" >> "$LST"

# --- 4. Mesure, AVANT toute ecriture (pour M aussi) --------------------------
titre "Mesure de ce qu'il faut copier (rien n'est modifie ; une minute ou deux)"
RS="rsync -axHAXS --numeric-ids --delete --filter=._$EMU --exclude-from=$EXC"
VIDE=$(mktemp -d) || stop "dossier temporaire"
R=$($RS -8 --dry-run --stats --out-format='%n' "${SRC%/}/" "$VIDE/" 2>/dev/null |
  awk -v liste="$LST" '
    BEGIN { while ((getline l < liste) > 0) { sub(/^\//, "", l) ; d[l] = 1 } }
    { n = $0 ; sub(/\/$/, "", n) }              # un dossier (.sparsebundle) ou un fichier (.dsk)
    (n in d) { print "voyage:/" n }
    /^Total file size/ { gsub(",", "", $4) ; print "taille:" $4 }')
BESOIN=$(sed -n 's/^taille://p' <<< "$R") ; VOYAGE=$(sed -n 's/^voyage://p' <<< "$R")
case "$BESOIN" in ''|*[!0-9]*) stop "mesure impossible" ;; esac
case "$A" in
  T) PLACE=$(( $(lsblk -dnbo SIZE "$D") - 303*1048576 )) ;;
  C) PLACE=$(lsblk -bno SIZE "$(trouve "$D" LABEL LINUX)") ;;
  *) PLACE=$(lsblk -bno SIZE "$(trouve "$D" LABEL MASTER_ROOT)") ;;
esac
case "$PLACE" in ''|*[!0-9]*) stop "taille de la cible inconnue" ;; esac
# Chaque dossier a faire voyager : la copie generale le prend-elle ? Sinon il est copie a part
# (7 bis), depuis le systeme vivant : ni l'exclusion, ni un lien, ni un sous-volume ne l'arretent.
DEV=$(stat -c %d "${SRC%/}/") ; GARDES=() ; VOY=() ; LIGNES=() ; NPP=0
for i in "${!CAND[@]}" ; do
  c=${CAND[i]} ; q=${QUI[i]} ; o=$(du -sxb "${SRC%/}$c" 2>/dev/null | cut -f1) ; o=${o:-0}
  ici=non ; [ "$(stat -c %d "${SRC%/}$c")" = "$DEV" ] && ici=oui
  if [ $ici = oui ] && grep -qxF "$c" <<< "$VOYAGE" ; then
    case "$q" in cloner.conf*) ;; *) LIGNES+=(" Partage: $c ($(go "$o")) VOYAGE avec le clone ($q)") ;; esac
  else
    ou=$(arrete "$c") ; s=${c//[!\/]/} ; non=""
    case "$c" in *[\*\?\[\\]*) non="un nom avec * ? [ ou \\" ;; /?*/?*) ;; *) non="un seul niveau" ;; esac
    case "$q" in cloner.conf*) ;; *)             # pris d'office seulement DANS un dossier exclu, meme si ce
      case "$ici$c" in non/home/*) ;; non*) non=${non:-"sur un autre disque, hors de /home"} ;; esac   # dossier est un
      if [ -z "$ou" ] ; then non=${non:-"sur un autre disque"}       # sous-volume ou un autre disque, dans /home (f9)
      elif [ "$ou" -ge $((${#s} - 1)) ] ; then non=${non:-"un dossier exclu en entier"} ; fi ;;
    esac
    if [ -n "$non" ] ; then
      LIGNES+=(" ATTENTION : $c ne voyage PAS ($q ; $non)."
               "          Pour le prendre quand meme : une ligne garder= dans cloner.conf.")
      continue
    fi
    GARDES+=("$c") ; BESOIN=$((BESOIN + o))
    LIGNES+=(" Garde  : $c ($(go "$o")) VOYAGE, copie a part ($q)")
  fi
  VOY+=("$c") ; case "$q" in *Ptolemy*) NPP=$((NPP + 1)) ;; esac
done
{ garder_regles "${GARDES[@]}" ; printf '%s\n' "${TOUS[@]}" ; } > "$EXC2"
RS2="rsync -axHAXS --numeric-ids --delete --exclude-from=$EXC2"
TIGRE=()
while IFS= read -r d ; do
  if grep -qxF "$d" <<< "$VOYAGE" || sous_garde "$d" ; then
    o=$(du -sb "${SRC%/}$d" 2>/dev/null | cut -f1)
    TIGRE+=(" Tiger  : $d ($(go "$o")) VOYAGE avec le clone")
  else
    TIGRE+=(" Tiger  : $d ne voyage PAS (exclu, absent ou sur un autre disque) :"
            "          sur le clone, la session Fusion-2005 dira que le disque manque.")
  fi
  TIGRE+=("          Son historique (Ptolemy-Ports) n'est jamais copie.")
done < "$TIG"
# Les disques et ROM de SSS et de Basilisk II (Alex, f12 : Fusion-1999 sans disque). Nommes par
# les reglages, ils voyagent, meme dans un dossier exclu ou par une ligne exclure= ; on le dit.
FICH=() ; L9=() ; MANQUE=""
for x in "${NEUF[@]}" ; do
  e=${x%%|*} ; d=${x#*|} ; v=$(realpath -e -- "${SRC%/}$d" 2>/dev/null) ; r=${SRC%/} ; v=${v#"$r"}
  if [ -z "$v" ] || [ ! -e "$r$v" ] ; then
    L9+=(" Mac OS : $d ($e) n'existe pas ici.") ; [ "$e" = "ShapeShiftShaver, demarrage" ] && MANQUE="$MANQUE, $d"
    continue
  fi
  o=$(du -sxb "$r$v" | cut -f1)
  if grep -qxF "$d" <<< "$VOYAGE" && { [ "$d" = "$v" ] || grep -qxF "$v" <<< "$VOYAGE" ; } || sous_garde "$v" ; then
    L9+=(" Mac OS : $d ($(go "$o")) VOYAGE avec le clone ($e)")
  elif [ -f "$r$v" ] && { [ "$(stat -c %d "$r$v")" = "$DEV" ] || [[ $v == /home/* ]] ; } ; then
    case " ${FICH[*]} " in *" $v "*) ;; *) FICH+=("$v") ; BESOIN=$((BESOIN + o)) ;; esac
    L9+=(" Mac OS : $d ($(go "$o")) VOYAGE, copie a part ($e ; malgre une exclusion)")
  else
    L9+=(" ATTENTION : $d ($e) ne voyage PAS (sur un autre disque, hors de /home).")
    [ "$e" = "ShapeShiftShaver, demarrage" ] && MANQUE="$MANQUE, $d"
  fi
done
[ ${#TIGRE[@]} -gt 0 ] || TIGRE=(" Tiger  : aucun disque Mac dans les reglages de Ptolemy-Ports ici.")
echo " A copier : $(go "$BESOIN")   Place sur la cible : $(go "$PLACE")"
if [ "$BESOIN" -gt "$PLACE" ] ; then
  echo " Plus gros que la cible : seule la compression peut le faire tenir."
  echo " Si cela ne tient pas, la cible restera incomplete."
  read -r -p " Essayer quand meme ? o/n [n] : " r ; [ "$r" = o ] || stop "abandon"
fi

# --- 4 bis. Confirmation -----------------------------------------------------
titre "Recapitulatif"
echo " Cible  : $D  $(lsblk -dno SIZE,MODEL "$D" | tr -s ' ')"
echo " Clone  : $GENRE"
[ "$SITE" = o ] && [ -n "$(regle_mmap "${SRC%/}")" ] &&
  echo " Surete : la ligne vm.mmap_min_addr de ce poste est otee du clone (serveur)."
[ "$MODE" = w ] && echo " Mode   : workstation (services masques et GRUB cache, sur la cle seulement)"
echo " Taille : $(go "$BESOIN") a copier, $(go "$PLACE") sur la cible"
printf '%s\n' "${TIGRE[@]}"
if [ -s "$RESTE" ] ; then
  echo " Reste ici : $(go "$(awk -F'|' '{ n += $1 } END { printf "%d", n }' "$RESTE")") de /EMULATION, qu'aucun reglage ne nomme ; les plus gros :"
  sort -t'|' -k1,1nr "$RESTE" | head -5 | while IFS='|' read -r n x ; do echo "          $x ($(go "$n"))" ; done
  echo "          (tout prendre : une ligne emulation=tout dans cloner.conf)"
fi
[ ${#L9[@]} -gt 0 ] && printf '%s\n' "${L9[@]}"
[ ${#LIGNES[@]} -gt 0 ] && printf '%s\n' "${LIGNES[@]}"
if [ "$FUSION" = oui ] && [ "$NPP" = 0 ] ; then
  echo " ATTENTION : aucun dossier partage de Ptolemy-Ports ne voyage. Dans la session Fusion-2005 :"
  echo "          pas de dossier partage dans Tiger, ni les icones Firefox et Terminal."
  SANS=oui
fi
if [ "$FUSION" = oui ] ; then  # la session posee la fois d'avant se lisait-elle ?
  f=${SRC%/}/usr/share/xsessions/fusion-2005.desktop
  echo " Fusion : sessions \"Fusion-2005\" (Tiger) et \"Fusion-1999\" (Mac OS 9) a l'ecran de connexion."
  ls "${SRC%/}"/home/*/.local/bin/ShapeShiftShaver >/dev/null 2>&1 ||
    echo "          ShapeShiftShaver n'est pas installe ici : \"Fusion-1999\" le dira et rendra la main."
  ferme "$f" && echo "          Son fichier est FERME a l'utilisateur (droits $(stat -c %a "$f")) : il sera rouvert."
  p=$(paquets_manquants "${SRC%/}")
  [ -n "$p" ] && echo "          A installer ici, par apt (2 Mo environ) : $p"
fi
p=$(sed -n 's/^VERSION=\(f[0-9]*\).*/\1/p' "${SRC%/}/usr/local/sbin/cloner" 2>/dev/null | head -1)
[ "$p" = "$VERSION" ] || echo " Commande \"cloner\" et icone du bureau : ${p:-absentes} ici ; $VERSION des que le mot est tape."
if [ -n "$ICONES" ] ; then echo " Icones : $ICONES"
elif [ -e "${SRC%/}$D_ICONES/pose" ] ; then echo " Icones : les votres, deja installees ici"
else echo " Icones : dessins generaux (pas de icones.txz trouve)" ; fi
if [ -n "$FICHE_NEUVE" ] ; then echo " Fiche  : la commande \"fiche\" sera posee ($FICHE_NEUVE)"
elif [ ! -x "${SRC%/}/usr/local/bin/fiche" ] ; then
  echo " Fiche  : absente (mettre fiche.sh a cote de cloner.sh pour l'avoir sur le clone)" ; fi
if pgrep -f '/Ptolemy-Ports/ptolemy-ports' >/dev/null ; then
  echo " ATTENTION : Ptolemy-Ports tourne. Son disque Mac serait copie comme apres une"
  echo "          coupure de courant. Mieux : abandonner, eteindre le Mac dans Tiger, relancer."
fi
if pgrep -f '/(ShapeShiftShaver|BasiliskII)(-nozero)?( |$)' >/dev/null ; then
  echo " ATTENTION : ShapeShiftShaver ou Basilisk II tourne : meme remarque, l'eteindre d'abord."
fi
case "$A" in
  M) echo " Action : mise a jour du clone existant" ; MOT=o
     [ -z "$USB" ] && { MOT=OUI ; echo " ATTENTION : disque interne. Le systeme qui y est installe" \
       "(utilisateur, reglages, documents) est REMPLACE par celui-ci." ; } ;;
  C) echo " Action : la partition LINUX est effacee, macOS est garde" ; MOT=OUI ;;
  T) echo " Action : TOUT ce disque est EFFACE" ; MOT=EFFACER ;;
esac
P=$(trouve "$D" LABEL MASTER_ROOT)
if [ -n "$P" ] ; then
  r=$(mal_eteint "$P") ; rc=$?
  if [ $rc = 2 ] && [ "$A" = M ] ; then
    stop "ce clone est illisible (abime ?) : le refaire en entier, choix T (cle) ou C (disque interne)"
  elif [ $rc = 0 ] ; then
    echo ; echo " ATTENTION : ce clone n'a pas ete eteint proprement. Derniere machine : $r."
    echo "          Si elle DORT (capot ferme), elle detruira ce disque a son reveil : l'eteindre d'abord."
    read -r -p "Cette machine est-elle bien ETEINTE, ou redemarree depuis ? o/n [n] : " r ; [ "$r" = o ] || stop "abandon"
  fi
fi
if [ -n "$MANQUE" ] ; then
  read -r -p "Faire ce clone SANS le disque de Mac OS 9 (${MANQUE#, }) ? o/n [n] : " r ; [ "$r" = o ] || stop "abandon"
fi
if [ "${SANS:-}" = oui ] ; then  # f8 ne faisait que le dire : la ligne passait inapercue (Alex, 30 dec.)
  read -r -p "Faire ce clone SANS dossier partage dans Tiger ? o/n [n] : " r ; [ "$r" = o ] || stop "abandon"
fi
read -r -p "Taper $MOT pour lancer : " r
[ "$r" = "$MOT" ] || stop "abandon"
installe
if [ -z "$USB$ESSAI" ] && [ "$SITE" != o ] && [ "$(passwd -S root | cut -d' ' -f2)" != P ] ; then
  echo ; echo "Choisir un mot de passe root (il servira a la console texte, a la fin) :"
  passwd root || stop "mot de passe root"
fi
DEBUT=$(date +%s)

# --- 5. Preparer la cible ----------------------------------------------------
for p in $(parts "$D") ; do
  findmnt -n -S "$p" >/dev/null && { umount -A "$p" ||
    stop "impossible de demonter $p (une fenetre l'utilise ?)" ; }
done
mkdir -p "$DEST"
case "$A" in
T) titre "Partitions (comme avec GParted)"
   wipefs -qa "$D"
   parted -s "$D" mklabel gpt \
     mkpart bios 1MiB 3MiB set 1 bios_grub on \
     mkpart EFI fat32 3MiB 303MiB set 2 esp on \
     mkpart Q4OS btrfs 303MiB 100% || stop "partitionnement refuse"
   partprobe "$D" 2>/dev/null ; command -v udevadm >/dev/null && udevadm settle ; sleep 2
   # shellcheck disable=SC2046
   set -- $(parts "$D") ; [ $# = 3 ] || stop "partitions non vues par le systeme"
   EFI=$2 ; ROOT=$3 ; wipefs -qa "$1" "$2" "$3"
   mkfs.vfat -F 32 -n EFI "$EFI" >/dev/null || stop "formatage EFI"
   mkfs.btrfs -q -f -L MASTER_ROOT "$ROOT" || stop "formatage btrfs" ;;
C) titre "Partition LINUX -> btrfs"
   ROOT=$(trouve "$D" LABEL LINUX)
   parted -s "$D" type "${ROOT##*[!0-9]}" $T_LINUX || stop "type de partition"
   mkfs.btrfs -q -f -L MASTER_ROOT "$ROOT" || stop "formatage btrfs" ;;
M) ROOT=$(trouve "$D" LABEL MASTER_ROOT) ;;
esac
EFI=$(trouve "$D" PART_ENTRY_TYPE $T_EFI)
BIOS=$(trouve "$D" PART_ENTRY_TYPE $T_BIOS)
[ -b "$ROOT" ] && [ -b "$EFI" ] || stop "partition systeme ou EFI introuvable"
if [ "$A" != M ] ; then
  mount "$ROOT" "$DEST" && btrfs subvolume create "$DEST/@" >/dev/null &&
    umount "$DEST" || stop "creation du sous-volume @"
fi
OPT="compress=zstd:$Z,noatime,space_cache=v2,subvol=@"
mount -o "$OPT" "$ROOT" "$DEST" || stop "montage de la cible"
[ "$A" = M ] && { [ -d "$DEST/etc" ] && [ -d "$DEST/usr" ] ||
  stop "la cible ne ressemble pas a un clone" ; }

# --- 6. Photo figee de la source (le systeme continue de tourner) ------------
if [ "$SITE" = o ] && systemctl is-active -q postgresql 2>/dev/null ; then
  titre "Export de la base"
  F=/root/base-$(date +%F).sql.gz
  runuser -u postgres -- pg_dumpall | gzip > "$F"
  [ "${PIPESTATUS[0]}" = 0 ] && [ -s "$F" ] || stop "export de la base en echec"
  ls -t /root/base-*.sql.gz | tail -n +4 | xargs -r rm -f     # garde les 3 derniers
fi
if [ "$(findmnt -no FSTYPE "$SRC")" = btrfs ] ; then
  PHOTO=${SRC%/}/.clone_src
  [ -d "$PHOTO" ] && btrfs subvolume delete "$PHOTO" >/dev/null
  btrfs subvolume snapshot -r "$SRC" "$PHOTO" >/dev/null || stop "photo du systeme"
  DE=$PHOTO/
else
  DE=${SRC%/}/ ; echo "(systeme non btrfs : copie a chaud, comme le VQ6)"
fi

# --- 7. Copie, puis verifications --------------------------------------------
titre "Copie"
$RS --info=progress2 "$DE" "$DEST/" ; rc=$?
[ $rc = 0 ] || [ $rc = 24 ] || stop "rsync a echoue (code $rc)"
titre "Verification 1/2 : relecture complete (long, sans rien a faire)"
ECARTS=$($RS --checksum --dry-run --itemize-changes "$DE" "$DEST/" | tee /dev/stderr | wc -l)
[ -n "$PHOTO" ] && [ "$ECARTS" != 0 ] && stop "$ECARTS ecarts entre source et clone"
# --- 7 bis. Les dossiers gardes, a part ; puis la preuve qu'ils sont dans le clone -------------
for g in "${GARDES[@]}" ; do
  titre "Dossier garde : $g"
  for _ in 1 2 ; do            # une seconde fois si le dossier a change pendant la copie
    $RS2 -R "${SRC%/}/./${g#/}/" "$DEST/" ; rc=$?
    [ $rc = 0 ] || [ $rc = 24 ] || stop "copie de $g (rsync, code $rc)"
    a=$(find "${SRC%/}$g" -xdev | wc -l) ; b=$(find "$DEST$g" 2>/dev/null | wc -l)
    [ "$a" = "$b" ] && break
  done
  [ "$a" = "$b" ] || stop "$g : $a elements ici, $b sur le clone"
  echo "$g : $b elements, sur le clone"
done
for g in "${FICH[@]}" ; do       # un disque Mac ou une ROM : copie, puis relu en entier
  titre "Disque Mac : $g" ; b=non
  for _ in 1 2 ; do
    rsync -aHAXS --numeric-ids -R "${SRC%/}/./${g#/}" "$DEST/" || stop "copie de $g"
    cmp -s "${SRC%/}$g" "$DEST$g" && { b=oui ; break ; }
  done
  [ $b = oui ] || stop "$g change pendant la copie : eteindre ce Mac (ShapeShiftShaver, Basilisk II), puis relancer"
  echo "$g : identique, sur le clone"
done
for c in "${VOY[@]}" ; do [ -d "$DEST$c" ] || stop "$c manque dans le clone" ; done
titre "Verification 2/2 : controle btrfs de la cible"
btrfs scrub start -B "$DEST" | grep -E "Error summary|Status" ||
  stop "le controle btrfs signale des erreurs : cle ou disque douteux"

# --- 8. Identite, fstab, demarrage -------------------------------------------
titre "Identite et demarrage"
[ -s "$DEST/etc/machine-id" ] || systemd-machine-id-setup --root="$DEST" >/dev/null 2>&1
ln -sf /etc/machine-id "$DEST/var/lib/dbus/machine-id"
cat > "$DEST/etc/fstab" <<FIN
UUID=$(val "$EFI" UUID)   /boot/efi  vfat   umask=0077  0 1
UUID=$(val "$ROOT" UUID)  /          btrfs  defaults,$OPT  0 0
FIN
cat "$DEST/etc/fstab"
mkdir -p "$DEST/boot/efi"
mount "$EFI" "$DEST/boot/efi" || [ -n "$ESSAI" ] || stop "montage de l'EFI"
if [ -z "$ESSAI" ] ; then
  for i in /dev /dev/pts /proc /sys /run ; do mount -B $i "$DEST$i" ; done
  [ "$MODE" = w ] && allege "$DEST"
  chroot "$DEST" update-initramfs -u -k all || stop "initramfs"
  # Sur une cle, on n'inscrit rien dans la memoire de CETTE machine (--no-nvram)
  chroot "$DEST" grub-install --target=x86_64-efi --efi-directory=/boot/efi \
    --bootloader-id=debian --force-extra-removable --recheck ${USB:+--no-nvram} ||
    stop "installation de GRUB (EFI)"
  [ -n "$BIOS" ] && { chroot "$DEST" grub-install --target=i386-pc "$D" ||
    echo "(note : demarrage des vieux PC non installe, Mac et UEFI non concernes)" ; }
  chroot "$DEST" update-grub || stop "update-grub"
  # Ceinture et bretelles du VQ6 : "EFI Boot" lance GRUB sur Mac
  mkdir -p "$DEST/boot/efi/EFI/BOOT"
  cp "$DEST/boot/efi/EFI/debian/grubx64.efi" "$DEST/boot/efi/EFI/BOOT/BOOTX64.EFI"
  cp "$DEST/boot/efi/EFI/debian/grub.cfg" "$DEST/boot/efi/EFI/BOOT/grub.cfg"
elif [ "$MODE" = w ] ; then allege "$DEST"
fi
[ "$SITE" = o ] && sans_mmap "$DEST"
temoin "$DEST"
if [ -n "$USB" ] ; then
  go=64 ; [ "$(lsblk -dnbo SIZE "$D")" -gt 90000000000 ] && go=128
  enseigne "$DEST/boot/efi" cle "$DEST$D_ICONES/cle-$go.icns"
else enseigne "$DEST/boot/efi" disque ; fi

[ -x "$DEST/usr/local/sbin/cloner" ] && [ -x "$DEST/root/personnaliser.sh" ] ||
  stop "les scripts manquent dans le clone"

# --- 9. Fin ------------------------------------------------------------------
titre "Ecriture des dernieres donnees (ne rien debrancher)"
sync ; menage ; sync
MIN=$(( ($(date +%s) - DEBUT) / 60 ))
titre "TERMINE en $MIN min - clone $GENRE sur $D"
if [ -n "$USB" ] ; then
  [ -z "$ESSAI" ] && udisksctl power-off -b "$D" 2>/dev/null &&
    echo "Cle ejectee : vous pouvez la retirer."
  echo "Pour demarrer un Mac dessus : touche alt, puis \"Fusion - cle\" (ou \"EFI Boot\")."
else
  echo "Eteindre, retirer la cle, rallumer (Mac : touche alt, \"Fusion - disque\" ou \"EFI Boot\")."
  [ "$SITE" = o ] || echo "NE PAS ouvrir de session : console texte (Mac : Fn+Ctrl+Alt+F2," \
    "PC : Ctrl+Alt+F2), se connecter en root, puis  /root/personnaliser.sh"
fi
fin 0
