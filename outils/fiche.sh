#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# fiche.sh - la fiche d'une machine, pour en comparer plusieurs
# Ecrit par Coordination, 29 dec. 2026 ; tenu ici depuis (Fusion-2005) : la partie
# DEMARRAGE est plus longue. Les mesures du processeur et des disques sont les siennes.
# Usage, dans LXTerminal :   fiche        (pose par le cloner sur chaque cle ; sinon : bash fiche.sh)
# Ne change RIEN sur la machine : il lit, mesure, et ecrit un seul fichier,
# ~/fiche-NOM-date.txt. Le disque interne n'est que LU (dd ... of=/dev/null).
# Duree : environ 1 minute 30. Le mot de passe sert aux mesures du disque.
export LC_ALL=C PATH="$PATH:/usr/sbin:/sbin"   # smartctl est la, hors du chemin d'un utilisateur
echo ; echo "FICHE D'UNE MACHINE - rien n'est modifie, le disque interne est seulement lu."
read -r -p "Un nom court pour cette machine (ex. air-2015, mini-2012) : " NOM
NOM=$(printf '%s' "$NOM" | tr -c 'A-Za-z0-9-' '-' | cut -c1-20) ; NOM=${NOM:-machine}
F="$HOME/fiche-$NOM-$(date +%m%d%H%M).txt"
ROOT=0 ; if sudo -v 2>/dev/null ; then ROOT=1 ; else echo "(sans mot de passe : pas de mesure du disque)" ; fi
lis() { cat "$1" 2>/dev/null | head -1 ; }
{
echo "FICHE $NOM - $(date '+%F %T') - fiche.sh de Fusion-2005 f11"
echo
echo "== MACHINE"
echo "modele      : $(lis /sys/class/dmi/id/product_name)   carte : $(lis /sys/class/dmi/id/board_name)"
echo "firmware    : $(lis /sys/class/dmi/id/bios_version) du $(lis /sys/class/dmi/id/bios_date)"
[ $ROOT = 1 ] && echo "serie (fin) : ...$(sudo cat /sys/class/dmi/id/product_serial 2>/dev/null | tail -c 6)"
echo "processeur  : $(sed -n 's/^model name[^:]*: //p' /proc/cpuinfo | head -1)"
echo "coeurs      : $(lscpu 2>/dev/null | awk -F: '/^Core\(s\) per socket/{c=$2} /^Thread\(s\) per core/{t=$2} END{gsub(/ /,"",c);gsub(/ /,"",t);print c" coeurs, "c*t" fils"}')   MHz max : $(lscpu 2>/dev/null | sed -n 's/^CPU max MHz: *//p')"
echo "turbo       : $( [ "$(lis /sys/devices/system/cpu/intel_pstate/no_turbo)" = 0 ] && echo actif || echo "coupe ou inconnu" )   regulateur : $(lis /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor)"
echo "memoire     : $(awk '/^MemTotal/{printf "%.1f Go", $2/1048576}' /proc/meminfo)"
echo "carte 3D    : $(lspci 2>/dev/null | sed -n 's/.*VGA compatible controller: //p' | head -1)"
command -v glxinfo >/dev/null && echo "OpenGL      : $(glxinfo -B 2>/dev/null | sed -n 's/^OpenGL renderer string: //p')"
echo "ecran       : $(xrandr 2>/dev/null | awk '/ connected/{print $0}' | head -1 | sed 's/(normal[^)]*) //' | cut -c1-110)"
echo "Wi-Fi       : $(lspci 2>/dev/null | sed -n 's/.*Network controller: //p' | head -1)"
echo "clavier     : $(lsusb 2>/dev/null | grep -i 'apple.*keyboard' | head -1 | sed 's/.*ID //')"
K=/sys/class/leds/smc::kbd_backlight
echo "eclairage   : $( [ -e $K/brightness ] && echo "clavier eclaire, $(lis $K/brightness) sur $(lis $K/max_brightness) ; touches F5 F6 : $( [ -x /usr/local/sbin/touches-mac ] && echo posees || echo "pas posees (touches-mac)" )" || echo "pas de clavier eclaire" )"
echo "noyau       : $(uname -r)   racine : $(findmnt -no SOURCE,FSTYPE,OPTIONS / | cut -c1-110)"
echo
echo "== BATTERIE"
for b in /sys/class/power_supply/* ; do
  [ "$(lis "$b/type")" = Battery ] || continue
  d=$(lis "$b/charge_full_design") ; p=$(lis "$b/charge_full") ; [ -z "$d" ] && { d=$(lis "$b/energy_full_design") ; p=$(lis "$b/energy_full") ; }
  echo "$(basename "$b") : $(lis "$b/manufacturer") $(lis "$b/model_name") ; etat $(lis "$b/status"), $(lis "$b/capacity") % ; cycles $(lis "$b/cycle_count")"
  [ -n "$d" ] && [ "$d" -gt 0 ] 2>/dev/null && echo "  capacite : $p sur $d a l'origine = $((100 * p / d)) % de sante"
done
echo
echo "== DISQUES (le disque interne est celui qui n'est pas usb)"
lsblk -d -o NAME,SIZE,TRAN,ROTA,MODEL,REV 2>/dev/null | grep -v '^loop'
SRC=$(findmnt -no SOURCE / | sed 's/\[.*//')
CLE=$(lsblk -no PKNAME "$SRC" 2>/dev/null | head -1) ; CLE=${CLE:-$(basename "$SRC")}
INT=$(lsblk -dn -o NAME,TYPE,TRAN 2>/dev/null | awk -v c="$CLE" '$2=="disk" && $3!="usb" && $1!=c && $1!~/^(loop|zram|sr)/{print $1; exit}')
echo "demarre sur : ${CLE:-?}   disque interne mesure : ${INT:-aucun}"
if [ $ROOT = 1 ] ; then
  sudo lspci -vv 2>/dev/null | awk '/SATA controller|Non-Volatile memory|NVM Express/{f=1; print "controleur  : " substr($0, index($0,$2))} f && /LnkCap:|LnkSta:/{sub(/^[ \t]+/,""); print "  " substr($0,1,70)} /^$/{f=0}'
  command -v smartctl >/dev/null || echo "usure du disque : pas lue (smartctl absent)"
  command -v smartctl >/dev/null && [ -n "$INT" ] && sudo smartctl -a "/dev/$INT" 2>/dev/null | grep -i -E 'Model|Firmware|Power_On|Wear|Percentage Used|Data Units Written|Total_LBAs_Written|Reallocated|Media and Data' | cut -c1-90
fi
echo
echo "== DEMARRAGE DE CETTE CLE SUR CETTE MACHINE"
systemd-analyze 2>/dev/null | head -2
echo "-- les plus longs (en meme temps que d'autres : ils ne s'ajoutent pas)"
systemd-analyze blame --no-pager 2>/dev/null | head -20
echo "-- l'ecran de connexion : quand il part, et ce qu'il attendait"
systemd-analyze critical-chain --no-pager display-manager.service 2>/dev/null | sed '1,/^$/d' | head -15
echo "-- la fin du demarrage (ce que l'ecran de connexion n'attend pas forcement)"
systemd-analyze critical-chain --no-pager 2>/dev/null | sed '1,/^$/d' | head -25
echo "-- mis en route au demarrage : $(systemctl list-unit-files --state=enabled --no-legend 2>/dev/null | wc -l)"
systemctl list-unit-files --state=enabled --no-legend 2>/dev/null | awk '{print $1}' | tr '\n' ' ' | fold -s -w 100 ; echo
echo "-- en echec : $(systemctl --failed --no-legend --plain 2>/dev/null | awk '{print $1}' | tr '\n' ' ')"
echo "mode        : $(cat /etc/fusion-2005-mode 2>/dev/null || echo exact)"
echo "GRUB        : $(grep -h -E '^GRUB_(TIMEOUT|TIMEOUT_STYLE|CMDLINE_LINUX_DEFAULT)=' /etc/default/grub /etc/default/grub.d/*.cfg 2>/dev/null | tr '\n' ' ')"
echo "noyau       : $(sed 's/BOOT_IMAGE=[^ ]* //;s/root=[^ ]* //;s/rootflags=[^ ]* //' /proc/cmdline | cut -c1-150)"
echo "initrd      : $(du -Lh "/boot/initrd.img-$(uname -r)" 2>/dev/null | cut -f1)   $(grep -h '^MODULES=' /etc/initramfs-tools/initramfs.conf 2>/dev/null)"
echo "paquets     : $(dpkg-query -f '.\n' -W 2>/dev/null | wc -l)   occupe sur / : $(df -h --output=used / 2>/dev/null | tail -1 | tr -d ' ')"
echo "-- derniere session Fusion-2005"
grep -a -v -E '^(>>|$)' "$HOME/.fusion-2005-session.log" 2>/dev/null | sed -n '1p;$p' | cut -c1-110
echo
echo "== MESURES DU PROCESSEUR (3 passages ; plus grand = plus rapide)"
python3 -I - <<'PY'
import hashlib, time, glob, os
from multiprocessing import get_context
Pool = get_context("fork").Pool        # ce programme arrive par un tuyau : seul fork le permet
BLOC = bytes(1 << 20)
def sha(sec):
    h = hashlib.sha256(); n = 0; t = time.perf_counter()
    while time.perf_counter() - t < sec: h.update(BLOC); n += 1
    return n / (time.perf_counter() - t)
def boucle(sec):
    n = 0; x = 0; t = time.perf_counter()
    while time.perf_counter() - t < sec:
        for i in range(100000): x = (x * 31 + i) & 0xffffffff
        n += 1
    return n * 0.1 / (time.perf_counter() - t)
def temp():
    v = []
    for f in glob.glob('/sys/class/hwmon/hwmon*/temp*_input') + glob.glob('/sys/class/thermal/thermal_zone*/temp'):
        try: v.append(int(open(f).read()) / 1000)
        except Exception: pass
    return max(v) if v else 0
def med(l): return sorted(l)[len(l) // 2]
if __name__ == '__main__':
    n = os.cpu_count() or 2
    print("temperature au depart : %.0f C" % temp())
    a = [sha(2) for _ in range(3)]
    print("un fil, calcul brut   : %s Mo/s   (mediane %.0f)" % (' '.join('%.0f' % v for v in a), med(a)))
    b = [boucle(2) for _ in range(3)]
    print("un fil, programme     : %s M tours/s   (mediane %.2f)" % (' '.join('%.2f' % v for v in b), med(b)))
    with Pool(n) as p:
        c = [sum(p.map(sha, [2] * n)) for _ in range(3)]
        print("%d fils ensemble       : %s Mo/s   (mediane %.0f)" % (n, ' '.join('%.0f' % v for v in c), med(c)))
        print("20 secondes a fond (la chaleur fait-elle ralentir ?) :")
        for k in range(4):
            v = sum(p.map(sha, [5] * n)); print("  de %2d a %2d s : %.0f Mo/s, %.0f C" % (5 * k, 5 * k + 5, v, temp()))
PY
echo
echo "== MESURES DU DISQUE INTERNE (lecture seule)"
if [ $ROOT = 1 ] && [ -n "$INT" ] ; then
  T=$(lsblk -bdno SIZE "/dev/$INT") ; M=$((T / 1048576))
  for q in 0 30 70 ; do
    sudo dd if="/dev/$INT" of=/dev/null bs=1M count=1024 skip=$((M * q / 100)) iflag=direct 2>&1 | tail -1 | sed "s/^/lecture suivie, a $q % du disque : /"
  done
  sudo python3 -I - "/dev/$INT" <<'PY'
import os, sys, mmap, random, time
try:
    fd = os.open(sys.argv[1], os.O_RDONLY | os.O_DIRECT); taille = os.lseek(fd, 0, os.SEEK_END)
    buf = mmap.mmap(-1, 4096); random.seed(1); n = 0; t = time.perf_counter()
    while time.perf_counter() - t < 3:
        os.preadv(fd, [buf], random.randrange(taille // 4096) * 4096); n += 1
    d = time.perf_counter() - t
    print("petites lectures au hasard (4 Ko, une a la fois) : %.0f par seconde" % (n / d))
except Exception as e: print("petites lectures : pas mesurees (%s)" % e)
PY
else echo "pas mesure (pas de mot de passe, ou pas de disque interne vu)" ; fi
echo
echo "== CARTE 3D (indicatif)"
if command -v glxgears >/dev/null ; then
  vblank_mode=0 timeout 7 glxgears 2>/dev/null | tail -1
else echo "glxgears absent : pas mesure" ; fi
echo
echo "FIN - fichier : $F"
} 2>&1 | tee "$F"
echo ; echo "Fait. Envoyez ce fichier a Coordination : $F"
