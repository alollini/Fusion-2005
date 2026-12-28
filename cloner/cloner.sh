#!/bin/bash
# cloner.sh (Fusion-2005 f1) - clone ce systeme Q4OS vers une cle USB ou un disque.
# Issu du VQ9 revision 2 de "linux save old macs". https://github.com/alollini/Fusion-2005
#   Premiere fois :  sudo bash cloner.sh     Ensuite :  sudo cloner
# Au premier lancement il s'installe lui-meme (commande, icone, personnaliser.sh),
# donc il est toujours present dans les clones.
# Ce qui est propre a une installation (nom du serveur, dossier du site, fichiers
# a ne pas copier) n'est pas ici : c'est dans /etc/cloner.conf, que le script lit
# sans rien y executer. Un cloner.conf pose a cote de cloner.sh est installe a
# la place de l'ancien. Voir LISEZMOI.txt et cloner.conf.exemple.
# Fait tout : partitions, formatage, copie, verification, demarrage, ejection.
# Depuis le poste ou le serveur : fabrique ou met a jour la cle.
# Demarre sur la cle : installe sur le disque interne (seul, ou a cote de macOS).
# Ne propose jamais le disque sur lequel le systeme tourne.
set -u
export LC_ALL=C
VERSION=f1
SRC=${CLONER_SOURCE:-/}        # autre valeur : essais seulement
ESSAI=${CLONER_ESSAI:-}        # non vide : essais (ni GRUB ni ejection)
DEST=/mnt/cloner.$$ ; EXC=$(mktemp) ; PHOTO=
T_EFI=c12a7328-f81f-11d2-ba4b-00a0c93ec93b      # types de partition GPT
T_BIOS=21686148-6449-6e6f-744e-656564454649
T_LINUX=0fc63daf-8483-4772-8e79-3d69d8477de4
# Valeurs generales ; /etc/cloner.conf les remplace (lire_conf)
SERVEUR=""                     # nom de la machine dont le clone est "serveur" par defaut
WEB=/var/www/html              # dossier du site web
FUSION=non                     # oui : ajoute la session sans bureau "Fusion-2005" (essai)
EXCLUS=() ; EXCLUS_S=() ; EXCLUS_P=()     # a ne pas copier : toujours, serveur, poste
CONF="" ; CONF_NEUF=""

menage() {                     # demonte la cible, supprime la photo
  trap - EXIT INT TERM
  mountpoint -q "$DEST" && umount -R "$DEST"
  [ -n "$PHOTO" ] && [ -d "$PHOTO" ] && btrfs subvolume delete "$PHOTO" >/dev/null
  rmdir "$DEST" 2>/dev/null ; rm -f "$EXC"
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
      site) [[ $v == /?* ]] || stop "cloner.conf : site=$v doit commencer par /" ; WEB=${v%/} ;;
      exclure|exclure-serveur|exclure-poste)
        [[ $v == /?* ]] || stop "cloner.conf : $k=$v doit commencer par /"
        case "$k" in exclure) EXCLUS+=("$v") ;; exclure-serveur) EXCLUS_S+=("$v") ;;
          *) EXCLUS_P+=("$v") ;; esac ;;
      *) stop "cloner.conf : ligne inconnue : $k" ;;
    esac
  done < "$1"
}

installe() {                   # s'installe dans la source, AVANT la photo
  local moi b ; moi=$(readlink -f "$0") ; b=${SRC%/}
  mkdir -p "$b/usr/local/sbin" "$b/usr/share/applications" "$b/root"
  [ "$moi" = "$b/usr/local/sbin/cloner" ] ||
    install -m 755 "$moi" "$b/usr/local/sbin/cloner" || stop "installation de cloner"
  ln -sf cloner "$b/usr/local/sbin/clone"        # "sudo clone" marche aussi
  if [ -n "$CONF_NEUF" ] ; then                  # les valeurs voyagent avec chaque clone
    install -m 600 -o 0 -g 0 "$CONF_NEUF" "$b/etc/cloner.conf" || stop "installation de cloner.conf"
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
  for d in "$b"/home/*/Bureau "$b"/home/*/Desktop ; do
    [ -d "$d" ] && install -m 755 -o "$(stat -c %u "$d")" -g "$(stat -c %g "$d")" \
      "$b/usr/share/applications/cloner.desktop" "$d/Cloner.desktop"
  done
  perso > "$b/root/personnaliser.sh" ; chmod 700 "$b/root/personnaliser.sh"
}
session_fusion() {             # la session sans bureau (essai) : Ptolemy-Ports seul a l'ecran
  local d
  cat > "$1/usr/local/bin/fusion-2005-session" <<'FIN'
#!/bin/sh
# fusion-2005-session (f1, essai) - la session sans bureau de Fusion-2005.
# Ptolemy-Ports seul a l'ecran : ni bureau, ni gestionnaire de fenetres, donc
# personne pour lui prendre une touche ou un coin d'ecran. Quand il s'arrete,
# la session se ferme : retour a l'ecran de connexion.
# Ce qui s'est passe : ~/.fusion-2005-session.log
exec > "$HOME/.fusion-2005-session.log" 2>&1
echo "fusion-2005-session f1 $(date '+%F %T')"
P="$HOME/.local/bin/ptolemy-ports"
xsetroot -solid black 2>/dev/null
if [ -x "$P" ] ; then
  "$P" ; echo "ptolemy-ports a rendu $?"
else
  echo "absent : $P"
  M="Ptolemy-Ports n'est pas installe pour cet utilisateur : $P. Retour a l'ecran de connexion dans 20 secondes."
  if command -v xmessage >/dev/null 2>&1 ; then xmessage -center -timeout 20 "$M" ; else sleep 5 ; fi
fi
echo "fin $(date '+%F %T')"
FIN
  chmod 755 "$1/usr/local/bin/fusion-2005-session" || stop "session Fusion"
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
  done
}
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
if [ -f "${MOI%/*}/cloner.conf" ] && [ "${MOI%/*}" != "${SRC%/}/etc" ] ; then
  CONF_NEUF=${MOI%/*}/cloner.conf ; CONF=$CONF_NEUF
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

# --- 3. Ce qui ne voyage pas (Dropbox ne voyage JAMAIS) ----------------------
cat > "$EXC" <<'FIN'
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
[ ${#EXCLUS[@]} -gt 0 ] && printf '%s\n' "${EXCLUS[@]}" >> "$EXC"
if [ "$SITE" = o ] ; then
  [ ${#EXCLUS_S[@]} -gt 0 ] && printf '%s\n' "${EXCLUS_S[@]}" >> "$EXC"
else
  printf '%s\n' "${WEB%/*}/*" "/etc/letsencrypt/" >> "$EXC"
  [ ${#EXCLUS_P[@]} -gt 0 ] && printf '%s\n' "${EXCLUS_P[@]}" >> "$EXC"
fi

# --- 4. Confirmation ---------------------------------------------------------
titre "Recapitulatif"
echo " Cible  : $D  $(lsblk -dno SIZE,MODEL "$D" | tr -s ' ')"
echo " Clone  : $GENRE"
case "$A" in
  M) echo " Action : mise a jour du clone existant" ; MOT=o
     [ -z "$USB" ] && { MOT=OUI ; echo " ATTENTION : disque interne. Le systeme qui y est installe" \
       "(utilisateur, reglages, documents) est REMPLACE par celui-ci." ; } ;;
  C) echo " Action : la partition LINUX est effacee, macOS est garde" ; MOT=OUI ;;
  T) echo " Action : TOUT ce disque est EFFACE" ; MOT=EFFACER ;;
esac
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
RS="rsync -axHAXS --numeric-ids --delete --exclude-from=$EXC"

if [ "$A" != M ] ; then        # la place suffit-elle ?
  titre "Mesure de ce qu'il faut copier"
  BESOIN=$($RS --dry-run --stats "$DE" "$DEST/" | awk '/^Total file size/{gsub(",","",$4);print $4}')
  PLACE=$(lsblk -bno SIZE "$ROOT")
  echo " A copier : $((BESOIN/1000000000)) Go   Cible : $((PLACE/1000000000)) Go"
  if [ "$BESOIN" -gt "$PLACE" ] ; then
    echo " Plus gros que la cible : seule la compression peut le faire tenir."
    read -r -p " Essayer quand meme ? o/n [n] : " r ; [ "$r" = o ] || stop "abandon"
  fi
fi

# --- 7. Copie, puis verifications --------------------------------------------
titre "Copie"
$RS --info=progress2 "$DE" "$DEST/" ; rc=$?
[ $rc = 0 ] || [ $rc = 24 ] || stop "rsync a echoue (code $rc)"
titre "Verification 1/2 : relecture complete (long, sans rien a faire)"
ECARTS=$($RS --checksum --dry-run --itemize-changes "$DE" "$DEST/" | tee /dev/stderr | wc -l)
[ -n "$PHOTO" ] && [ "$ECARTS" != 0 ] && stop "$ECARTS ecarts entre source et clone"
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
