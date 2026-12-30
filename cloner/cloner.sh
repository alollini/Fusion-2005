#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# cloner.sh (Fusion-2005 f8) - clone ce systeme Q4OS vers une cle USB ou un disque.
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
VERSION=f10
SRC=${CLONER_SOURCE:-/}        # autre valeur : essais seulement
ESSAI=${CLONER_ESSAI:-}        # non vide : essais (ni GRUB ni ejection)
DEST=/mnt/cloner.$$ ; EXC=$(mktemp) ; EXC2=$(mktemp) ; TIG=$(mktemp) ; LST=$(mktemp) ; VIDE="" ; PHOTO=
T_EFI=c12a7328-f81f-11d2-ba4b-00a0c93ec93b      # types de partition GPT
T_BIOS=21686148-6449-6e6f-744e-656564454649
T_LINUX=0fc63daf-8483-4772-8e79-3d69d8477de4
# Valeurs generales ; /etc/cloner.conf les remplace (lire_conf)
SERVEUR=""                     # nom de la machine dont le clone est "serveur" par defaut
WEB=/var/www/html              # dossier du site web
FUSION=non                     # oui : ajoute la session sans bureau "Fusion-2005" (essai)
EXCLUS=() ; EXCLUS_S=() ; EXCLUS_P=()     # a ne pas copier : toujours, serveur, poste
GARDER=()                      # dossiers a copier quand meme, dans un dossier exclu (cloner.conf)
CONF="" ; CONF_NEUF="" ; FICHE_NEUVE=""

menage() {                     # demonte la cible, supprime la photo
  trap - EXIT INT TERM
  mountpoint -q "$DEST" && umount -R "$DEST"
  [ -n "$PHOTO" ] && [ -d "$PHOTO" ] && btrfs subvolume delete "$PHOTO" >/dev/null
  rmdir "$DEST" 2>/dev/null ; rm -f "$EXC" "$EXC2" "$TIG" "$LST"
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
  local p a i ou n
  for p ; do
    ou=$(arrete "$p") ; [ -n "$ou" ] || continue
    IFS=/ read -r -a n <<< "${p#/}"
    a="" ; for ((i=0 ; i<${#n[@]} ; i++)) ; do # + chaque dossier, de l'exclu jusqu'au garde
      a="$a/${n[i]}" ; [ "$i" -ge "$ou" ] && echo "+ $a/" ; done
    echo "+ $p/**"
    a=$p ; for ((i=${#n[@]}-1 ; i>ou ; i--)) ; do  # - leurs voisins
      a=${a%/*} ; echo "- $a/*" ; done
  done
}
partages() {                   # "emulateur|dossier" : les dossiers partages (lignes "extfs" de leurs reglages)
  local f d e
  for f in "${SRC%/}"/home/*/.config/{Ptolemy-Ports,ShapeShiftShaver,BasiliskII}/prefs \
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
paquets_manquants() {          # matchbox : le plein ecran ; wmctrl : un programme deja ouvert passe devant
  local p m="" ; for p in matchbox-window-manager wmctrl ; do [ -x "$1/usr/bin/$p" ] || m="$m $p" ; done
  echo "${m# }"
}
session_fusion() {             # la session sans bureau (essai) : Ptolemy-Ports seul a l'ecran
  local d p
  cat > "$1/usr/local/bin/fusion-2005-session" <<'FIN_SESSION'
#!/bin/sh
# fusion-2005-session (f10, essai) - la session sans bureau de Fusion-2005.
# Ptolemy-Ports (PP) seul a l'ecran : personne pour lui prendre une touche ou un coin.
#   Eteindre dans Tiger    : l'ordinateur s'eteint.
#   Redemarrer dans Tiger  : Tiger seul redemarre (PP se relance dans le meme processus).
#   Firefox, le terminal   : des icones, dossier "Applications Unix" du dossier partage de PP.
#   Changer de session     : une icone aussi ; Tiger s'eteint, retour a l'ecran de connexion.
# Ce qui s'est passe : ~/.fusion-2005-session.log
exec > "$HOME/.fusion-2005-session.log" 2>&1
echo "fusion-2005-session f10 $(date '+%F %T'), $(cut -d. -f1 /proc/uptime) s apres le depart du noyau"
P="$HOME/.local/bin/ptolemy-ports" ; R="$HOME/.config/Ptolemy-Ports/prefs"
D=$(sed -n 's/^disk //p' "$R" 2>/dev/null | tail -1)
dit() {                        # le dire a l'ecran, puis rendre la main
  echo "$1"
  if command -v xmessage >/dev/null 2>&1 ; then
    xmessage -center -timeout 30 "$1  Retour a l'ecran de connexion (30 secondes, ou le bouton)."
  else sleep 5 ; fi
}
present() { for p ; do command -v "$p" && return ; done ; return 1 ; }     # le premier qui existe

# --- Les icones : Tiger ecrit un fichier "demande.NUMERO" dans l'icone, la boucle plus bas
# le voit et l'efface. Un nom neuf a chaque clic : Tiger garde un moment les noms d'avant.
# Rien n'est installe dans Tiger, et il ne choisit que dans cette liste : aucun texte venu
# de lui n'est execute. Recrites sur place a chaque session : un alias du Dock les garde.
icone() {                      # nom, et ce que Tiger fait ensuite
  a="$L/$1.app/Contents"
  mkdir -p "$a/MacOS" || return
  cat > "$a/Info.plist" <<FIN
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple Computer//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>demander</string>
<key>CFBundleIdentifier</key><string>alollini.fusion-2005.$(echo "$1" | tr -d ' ')</string>
<key>CFBundleName</key><string>$1</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><string>1</string>
</dict></plist>
FIN
  printf '%s\n' '#!/bin/sh' "# Fusion-2005 : demande \"$1\" a Linux, qui regarde ce fichier chaque seconde." \
    ': > "${0%/*}/../demande.$$"' "$2" > "$a/MacOS/demander"
  chmod 755 "$a/MacOS/demander" ; rm -f "$a"/demande.*    # une demande d'hier ne compte plus
}
demande() { set -- "$L/$1.app/Contents"/demande.* ; [ -e "$1" ] && rm -f "$@" ; }
ouvre() {                      # comme le Dock : deja ouvert, il passe devant ; sinon il est lance
  wmctrl -xa "$1" 2>/dev/null && return
  echo "$(date +%T) $2" ; "$2" & DERNIER=$!
}

xsetroot -solid black 2>/dev/null
if [ ! -x "$P" ] ; then
  dit "Ptolemy-Ports n'est pas installe pour cet utilisateur : $P." ; exit
elif [ -z "$D" ] || [ ! -e "$D" ] ; then
  dit "Le disque Mac de Ptolemy-Ports manque : ${D:-aucun dans ses reglages}. A regler dans une session Trinity." ; exit
fi

# --- Un gestionnaire de fenetres : le plein ecran de PP se demande a lui (sans lui, une
# image reduite au milieu du noir : Alex, f3). matchbox : chaque fenetre prend tout l'ecran ;
# "-kbdconfig /dev/null" : aucune touche pour lui (seize sinon). PP en plein ecran : les
# programmes de Linux ont une barre de titre, a gauche la liste des fenetres (revenir a
# Tiger sans fermer), a droite la fermeture. PP en fenetre : pas de barre, il l'aurait aussi.
case $(sed -n 's/^screen //p' "$R" | tail -1) in dga/*) B=yes ;; *) B=no ;; esac
G=""
if command -v matchbox-window-manager >/dev/null 2>&1 ; then
  matchbox-window-manager -use_titlebar $B -kbdconfig /dev/null & G=$!
else echo "matchbox-window-manager absent : le plein ecran peut ne pas prendre tout l'ecran" ; fi

F=$(present firefox firefox-esr) ; T=$(present lxterminal x-terminal-emulator)
S=$(sed -n 's/^extfs[2-8]\{0,1\} //p' "$R" | while IFS= read -r d ; do    # le premier dossier partage
      [ -d "$d" ] && [ -w "$d" ] && { printf '%s\n' "$d" ; break ; } ; done)
L="$S/Applications Unix"        # un seul nom partout (ORCHESTRE 009) ; l'ancien dossier est renomme
[ -n "$S" ] && [ -d "$S/Applications Linux" ] && [ ! -e "$L" ] && mv "$S/Applications Linux" "$L"
if [ -n "$S" ] ; then
  [ -n "$F" ] && icone Firefox
  [ -n "$T" ] && icone Terminal
  icone "Changer de session" "osascript -e 'tell application \"Finder\" to shut down'"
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
  echo "$(date +%T) eteindre l'ordinateur"
  if systemctl --no-ask-password poweroff ; then sleep 60     # systemd ferme la session
  else dit "Tiger est eteint, mais Linux a refuse d'eteindre l'ordinateur." ; fi
fi
[ -n "$G" ] && kill "$G" 2>/dev/null
echo "fin $(date '+%F %T')"
FIN_SESSION
  chmod 755 "$1/usr/local/bin/fusion-2005-session" || stop "session Fusion"
  # La liste de ce que le Mac pourra faire lancer (ORCHESTRE 009, C) : des fichiers .desktop, a
  # root, hors de tout dossier partage. Personne ne la lit encore (la porte "hote_lance" est a venir).
  d="$1/EMULATION/Applications Unix" ; mkdir -p "$d" && chmod 755 "$1/EMULATION" "$d"
  for p in Firefox:firefox Firefox:firefox-esr LXTerminal:lxterminal ; do
    [ -f "$1/usr/share/applications/${p#*:}.desktop" ] && [ ! -e "$d/${p%:*}.desktop" ] &&
      install -m 644 "$1/usr/share/applications/${p#*:}.desktop" "$d/${p%:*}.desktop"
  done
  p=$(paquets_manquants "$1")
  if [ -n "$p" ] ; then
    if [ -z "$1$ESSAI" ] ; then                                # la source est ce systeme : les installer
      echo "Installation de $p (session Fusion-2005)..."
      # shellcheck disable=SC2086
      DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends $p ||
        stop "paquets non installes (reseau ?). A la main :  sudo apt install $p  puis relancer"
    else echo "(essai : $p absent de la source, non installe)" ; fi
  fi
  for d in "$1/usr/share/xsessions" "$1/opt/trinity/share/apps/tdm/sessions" ; do
    [ "$d" = "$1/usr/share/xsessions" ] && mkdir -p "$d"
    [ -d "$d" ] || continue
    cat > "$d/fusion-2005.desktop" <<'FIN'
[Desktop Entry]
Type=XSession
Name=Fusion-2005
Comment=Mac OS X Tiger seul a l'ecran, sans bureau (essai)
Exec=/usr/local/bin/fusion-2005-session
FIN
    # L'ecran de connexion (TDM) lit ce fichier en root pour dresser sa liste, puis au
    # nom de l'utilisateur pour lancer la session. Ferme a l'utilisateur, la session est
    # proposee mais ne part pas : Xsession recoit un nom vide (vu par Alex, f1).
    # Un fichier qui existe garde ses droits quand on le recrit : les redonner.
    chmod 644 "$d/fusion-2005.desktop" && chmod a+rx "$d" || stop "session Fusion"
  done
}
ferme() { [ -e "$1" ] && [ -z "$(find "$1" -maxdepth 0 -perm -o=r 2>/dev/null)" ] ; }   # les autres ne le lisent pas
perso() { cat <<'FIN_PERSO'
#!/bin/bash
# personnaliser.sh - donne a un clone Q4OS son nom, son utilisateur, son mot
# de passe et son role (poste ou serveur). Projet "linux save old macs".
#
# A lancer UNE fois, sur le clone, en root, en console texte (Ctrl+Alt+F3),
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
cat "$TIG" > "$LST" ; [ ${#CAND[@]} -gt 0 ] && printf '%s\n' "${CAND[@]}" >> "$LST"

# --- 4. Mesure, AVANT toute ecriture (pour M aussi) --------------------------
titre "Mesure de ce qu'il faut copier (rien n'est modifie ; une minute ou deux)"
RS="rsync -axHAXS --numeric-ids --delete --exclude-from=$EXC"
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
[ "$MODE" = w ] && echo " Mode   : workstation (services masques et GRUB cache, sur la cle seulement)"
echo " Taille : $(go "$BESOIN") a copier, $(go "$PLACE") sur la cible"
printf '%s\n' "${TIGRE[@]}"
[ ${#LIGNES[@]} -gt 0 ] && printf '%s\n' "${LIGNES[@]}"
if [ "$FUSION" = oui ] && [ "$NPP" = 0 ] ; then
  echo " ATTENTION : aucun dossier partage de Ptolemy-Ports ne voyage. Dans la session Fusion-2005 :"
  echo "          pas de dossier partage dans Tiger, ni les icones Firefox et Terminal."
  SANS=oui
fi
if [ "$FUSION" = oui ] ; then  # la session posee la fois d'avant se lisait-elle ?
  f=${SRC%/}/usr/share/xsessions/fusion-2005.desktop
  echo " Fusion : session \"Fusion-2005\" a l'ecran de connexion."
  ferme "$f" && echo "          Son fichier est FERME a l'utilisateur (droits $(stat -c %a "$f")) : il sera rouvert."
  p=$(paquets_manquants "${SRC%/}")
  [ -n "$p" ] && echo "          A installer ici, par apt (moins de 400 Ko) : $p"
fi
if [ -n "$FICHE_NEUVE" ] ; then echo " Fiche  : la commande \"fiche\" sera posee ($FICHE_NEUVE)"
elif [ ! -x "${SRC%/}/usr/local/bin/fiche" ] ; then
  echo " Fiche  : absente (mettre fiche.sh a cote de cloner.sh pour l'avoir sur le clone)" ; fi
if pgrep -f '/Ptolemy-Ports/ptolemy-ports' >/dev/null ; then
  echo " ATTENTION : Ptolemy-Ports tourne. Son disque Mac serait copie comme apres une"
  echo "          coupure de courant. Mieux : abandonner, eteindre le Mac dans Tiger, relancer."
fi
case "$A" in
  M) echo " Action : mise a jour du clone existant" ; MOT=o
     [ -z "$USB" ] && { MOT=OUI ; echo " ATTENTION : disque interne. Le systeme qui y est installe" \
       "(utilisateur, reglages, documents) est REMPLACE par celui-ci." ; } ;;
  C) echo " Action : la partition LINUX est effacee, macOS est garde" ; MOT=OUI ;;
  T) echo " Action : TOUT ce disque est EFFACE" ; MOT=EFFACER ;;
esac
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
  echo "Pour demarrer un Mac dessus : touche alt, puis \"EFI Boot\"."
else
  echo "Eteindre, retirer la cle, rallumer (Mac : touche alt, \"EFI Boot\")."
  [ "$SITE" = o ] || echo "NE PAS ouvrir de session : console texte (Ctrl+Alt+F2)," \
    "root, puis  /root/personnaliser.sh"
fi
fin 0
