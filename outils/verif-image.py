#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
# verif-image.py - Coordination, 29 dec. 2026 ; tenu ici depuis (Fusion-2005). Pour les
# disques des emulateurs ; pour un clone entier : verif-anonyme.py, qui s'en sert.
#
# Cherche des mots (un nom, une ville, une adresse...) dans des images de disque,
# en lecture seule : fichier brut (.dsk, .iso, .img), .zip (chaque membre), dossier
# .sparsebundle (ses bandes). Chaque mot est cherche sans tenir compte de la casse,
# en ASCII et en UTF-16 des deux sens (les noms de fichiers de HFS+ sont en UTF-16).
# Ce qui a ete efface reste dans l'espace libre d'une image : il est trouve aussi,
# et c'est voulu.
#
#   python3 verif-image.py MOTS.txt IMAGE [IMAGE...]      (-v : montre 5 passages)
#
# MOTS.txt : un mot par ligne, en ASCII, assez particulier pour ne designer que
# vous ("lollini" oui, "alexandre" non : des auteurs de logiciels le portent).
# Ce fichier est personnel : jamais dans un depot.
# Sortie : 0 = aucun mot trouve ; 1 = au moins un ; 2 = erreur de lecture.
import os, sys, zipfile

HEXA = '0123456789abcdefABCDEF'

def leve(e):                                    # un dossier illisible n'est pas un dossier propre
    raise e

def formes(mot):
    # .lower() des octets ne touche que l'ASCII : ici de meme, pour un nom accentue
    m = mot.encode('utf-8').lower().decode('utf-8')
    return [m.encode('utf-8'), m.encode('utf-16-be'), m.encode('utf-16-le')]

def lire(flux, mots, compte, passages, voir, queue=b''):
    garde = max(len(f) for m in mots for f in formes(m)) - 1
    while True:
        bloc = flux.read(8 << 20)
        if not bloc:
            return queue
        bas = (queue + bloc).lower()            # ne touche que l'ASCII
        for m in mots:
            for f in formes(m):
                n = bas.count(f) - queue.count(f)   # queue : deja comptee
                if n > 0:
                    compte[m] = compte.get(m, 0) + n
                    if voir and len(passages) < 5:
                        i = bas.find(f, max(0, len(queue) - len(f) + 1))
                        s = bas[max(0, i - 40):i + len(f) + 40].replace(b'\0', b'')
                        passages.append(''.join(chr(c) if 32 <= c < 127 else '.' for c in s))
        queue = bas[-garde:]

def image(chemin, mots, voir):
    compte, passages = {}, []
    if os.path.isdir(chemin):                   # sparsebundle, ou tout dossier
        for racine, _, noms in os.walk(chemin, onerror=leve):
            bandes = os.path.basename(racine) == 'bands'
            if bandes:                          # leur nom est leur rang, en hexadecimal
                noms.sort(key=lambda n: int(n, 16) if all(c in HEXA for c in n) else -1)
            queue, rang = b'', None
            for nom in noms:
                # un mot a cheval sur deux bandes qui se suivent est trouve aussi
                r = int(nom, 16) if bandes and all(c in HEXA for c in nom) else None
                if r is None or rang is None or r != rang + 1:
                    queue = b''
                with open(os.path.join(racine, nom), 'rb') as f:
                    queue = lire(f, mots, compte, passages, voir, queue)
                rang = r
    elif zipfile.is_zipfile(chemin):
        with zipfile.ZipFile(chemin) as z:
            for membre in z.infolist():
                if not membre.is_dir():
                    with z.open(membre) as f:
                        lire(f, mots, compte, passages, voir)
    else:
        with open(chemin, 'rb') as f:
            lire(f, mots, compte, passages, voir)
    return compte, passages

def main(a):
    voir = '-v' in a
    a = [x for x in a if x != '-v']
    if len(a) < 2:
        print(__doc__ or 'usage : verif-image.py [-v] MOTS.txt IMAGE [IMAGE...]')
        return 2
    with open(a[0], encoding='ascii') as f:
        mots = [l.strip() for l in f if l.strip() and not l.startswith('#')]
    if not mots:
        print('MOTS.txt est vide')
        return 2
    trouve = 0
    for chemin in a[1:]:
        try:
            compte, passages = image(chemin, mots, voir)
        except (OSError, zipfile.BadZipFile) as e:
            print('ILLISIBLE  %s : %s' % (chemin, e))
            return 2
        if compte:
            trouve = 1
            print('TROUVE     %s : %s' % (chemin, ', '.join('%s x %d' % (m, compte[m]) for m in mots if m in compte)))
            for p in passages:
                print('             | ' + p)
        else:
            print('rien       %s' % chemin)
    return trouve

if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
