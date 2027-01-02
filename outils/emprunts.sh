#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# emprunts.sh [verifier] - met les pieces de emprunts/hote_lance dans cloner.sh, ou verifie qu'elles y sont
cd "$(dirname "$0")/.." || exit 1 ; C=cloner/cloner.sh ; F="poser.sh lanceur.appledouble applications-unix.tar.gz"
if [ "${1:-}" = verifier ] ; then
  t=$(mktemp -d) ; sed -n "/<<'FIN_POSER'/,/^FIN_POSER/p" $C | sed '1d;$d' | base64 -d | tar -xJ -C "$t" || exit 1
  for f in $F ; do cmp "$t/$f" "emprunts/hote_lance/$f" || exit 1 ; done ; rm -rf "$t" ; echo "emprunts : les memes" ; exit
fi
b=$(mktemp) ; (cd emprunts/hote_lance && tar -c --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner --mode=u=rw,go=r $F | xz -9e | base64) > "$b"
sed -i -e "/<<'FIN_POSER'/r $b" -e "/<<'FIN_POSER'/,/^FIN_POSER/{/<<'FIN_POSER'/b;/^FIN_POSER/b;d}" $C ; rm -f "$b"
