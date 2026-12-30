#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# touches-mac.sh - les touches de lumiere d'un Mac sous Debian, Q4OS : clavier (F5, F6), ecran (F1, F2).
# Dans le SYSTEME, pas dans un bureau : elles marchent a la console, sous Trinity, et sous
# un programme en plein ecran qui tient le clavier. https://github.com/alollini/Fusion-2005
#
#   sudo bash touches-mac.sh     l'installe (a refaire sans risque) ; il faut le reseau la 1re fois
#   sudo touches-mac ecoute      15 secondes : montre les touches que le systeme recoit
#   sudo touches-mac retirer     l'enleve
#
# Clavier : dix paliers (0 = eteint), serres en bas. Ecran : seize, jamais jusqu'au noir.
# Trois pieces : ce script, en /usr/local/sbin/touches-mac ; le paquet Debian triggerhappy
# (130 Ko), qui lit les touches a leur source et lance "touches-mac plus" ou "moins" ; une
# regle udev, qui laisse ecrire la valeur de l'eclairage. acpid ne connait pas ces deux touches.
# La valeur est gardee d'un demarrage a l'autre par systemd (systemd-backlight), deja la.
# Sur une machine sans ce clavier : rien, aucune erreur.
set -u ; export LC_ALL=C
LED=${TOUCHES_LED:-/sys/class/leds/smc::kbd_backlight}
T=/etc/triggerhappy/triggers.d/touches-mac.conf ; U=/etc/udev/rules.d/90-touches-mac.rules
ECR=${TOUCHES_ECRAN:-$(ls -d /sys/class/backlight/* 2>/dev/null | head -1)}
case "${1:-installer}" in
ecran-plus|ecran-moins) LED=$ECR ; set -- "${1#ecran-}" ;; esac    # l'ecran : meme calcul, autre fichier
case "${1:-installer}" in
plus|moins)
  [ -n "$LED" ] && [ -w "$LED/brightness" ] || exit 0
  m=$(cat "$LED/max_brightness") ; v=$(cat "$LED/brightness") ; p=$(( (m + 8) / 16 )) ; [ "$p" -ge 1 ] || p=1
  if [ "$LED" = "$ECR" ] ; then          # l'ecran : seize paliers egaux, jamais eteint par une touche
    if [ "$1" = plus ] ; then v=$((v + p)) ; else v=$((v - p)) ; fi
    [ "$v" -lt "$p" ] && v=$p ; [ "$v" -gt "$m" ] && v=$m
  else                                   # le clavier : dix paliers, serres en bas, ou l'oeil les distingue ;
    n=$v                                 # en haut ils se confondent (Alex, MacBook Air, 30 dec. 2026)
    for i in 0 1 2 3 4 5 7 9 11 16 ; do  # en seiziemes du maximum : le premier au-dessus, ou le dernier en dessous
      x=$((i * m / 16))
      if [ "$1" = plus ] ; then [ "$x" -gt "$v" ] && { n=$x ; break ; }
      else [ "$x" -lt "$v" ] && n=$x ; fi
    done ; v=$n
  fi
  echo "$v" > "$LED/brightness" ;;
ecoute)
  echo "Appuyez sur F1, F2, F5, F6, F10, F11, F12 (15 secondes)..."
  systemctl stop triggerhappy 2>/dev/null
  timeout 15 thd --dump /dev/input/event* 2>/dev/null | awk '$1=="EV_KEY" && $3==1 {print "  recu : " $2}'
  systemctl start triggerhappy 2>/dev/null ; echo "Fini." ;;
retirer)
  [ "$(id -u)" = 0 ] || { echo "avec sudo" ; exit 1 ; }
  rm -f "$T" "$U" /usr/local/sbin/touches-mac ; systemctl restart triggerhappy 2>/dev/null
  echo "Retire. Le paquet triggerhappy reste : sudo apt purge triggerhappy  pour l'enlever aussi." ;;
installer)
  [ "$(id -u)" = 0 ] || { echo "a lancer ainsi : sudo bash $0" ; exit 1 ; }
  command -v thd >/dev/null || DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends triggerhappy ||
    { echo "!!! paquet triggerhappy non installe (reseau ?). Rien n'est change." ; exit 1 ; }
  install -m 755 "$0" /usr/local/sbin/touches-mac || exit 1
  mkdir -p "${T%/*}" && cat > "$T" <<'FIN'
# Pose par touches-mac : l'eclairage du clavier d'un Mac. 1 : appui ; 2 : touche tenue.
KEY_KBDILLUMUP    1  /usr/local/sbin/touches-mac plus
KEY_KBDILLUMUP    2  /usr/local/sbin/touches-mac plus
KEY_KBDILLUMDOWN  1  /usr/local/sbin/touches-mac moins
KEY_KBDILLUMDOWN  2  /usr/local/sbin/touches-mac moins
KEY_BRIGHTNESSUP    1  /usr/local/sbin/touches-mac ecran-plus
KEY_BRIGHTNESSUP    2  /usr/local/sbin/touches-mac ecran-plus
KEY_BRIGHTNESSDOWN  1  /usr/local/sbin/touches-mac ecran-moins
KEY_BRIGHTNESSDOWN  2  /usr/local/sbin/touches-mac ecran-moins
FIN
  mkdir -p "${U%/*}" && cat > "$U" <<'FIN'
# Pose par touches-mac : tout utilisateur peut regler l'eclairage du clavier (triggerhappy n'est pas root).
ACTION=="add", SUBSYSTEM=="leds", KERNEL=="smc::kbd_backlight", RUN+="/bin/chmod a+w /sys/class/leds/%k/brightness"
ACTION=="add", SUBSYSTEM=="backlight", RUN+="/bin/chmod a+w /sys/class/backlight/%k/brightness"
FIN
  udevadm control --reload 2>/dev/null ; for f in "$LED" "$ECR" ; do [ -n "$f" ] && [ -e "$f/brightness" ] && chmod a+w "$f/brightness" ; done
  systemctl enable triggerhappy >/dev/null 2>&1 ; systemctl restart triggerhappy 2>/dev/null
  if [ -e "$LED/brightness" ] ; then echo "Installe. Ce clavier s'eclaire : essayez F5 et F6 (valeur : $(cat "$LED/brightness"))."
  else echo "Installe. Cette machine n'a pas de clavier eclaire : rien ne change ici ; ses clones l'auront." ; fi ;;
*) echo "usage : sudo bash touches-mac.sh | sudo touches-mac ecoute | sudo touches-mac retirer" ; exit 1 ;;
esac
