#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
# verif-anonyme.py - un clone "anonyme" porte-t-il encore quelque chose de son auteur ?
#
#   sudo python3 -I verif-anonyme.py MOTS.txt CIBLE       (la cible montee, /boot/efi aussi)
#
# Ne fait que lire. Cherche dans la cible, noms de fichiers compris :
#   - les mots de MOTS.txt (prive, jamais dans un depot) ;
#   - pris tout seul sur CE systeme : son nom, "/home/NOM" de ses utilisateurs, ses Wi-Fi.
# Un fichier identique a celui de son paquet Debian (MD5) n'est pas relu : il est a tout le
# monde. Tout le reste l'est, .gz .bz2 .xz ouverts, images de disque comprises.
# Dit aussi tout fichier de /home absent de anonyme.liste et de /etc/skel.
# Sortie : 0 = rien ; 1 = au moins un resultat, le clone NE SE DONNE PAS ; 2 = erreur.
import bz2, configparser, fnmatch, gzip, hashlib, importlib.util, lzma, os, socket, stat, sys

sys.dont_write_bytecode = True
ICI = os.path.dirname(os.path.realpath(__file__))
_s = importlib.util.spec_from_file_location('verif_image', os.path.join(ICI, 'verif-image.py'))
vi = importlib.util.module_from_spec(_s) ; _s.loader.exec_module(vi)
OUVRE = {'.gz': gzip.open, '.bz2': bz2.open, '.xz': lzma.open}
BANAL = {'localhost', 'debian', 'q4os', 'macintosh'}

def mots_du_systeme(src='/'):
    mots = [os.environ.get('VERIF_HOTE') or socket.gethostname()]
    for l in open(os.path.join(src, 'etc/passwd'), errors='replace'):
        c = l.split(':')
        if len(c) > 5 and c[2].isdigit() and 1000 <= int(c[2]) < 60000 and c[5].startswith('/home/'):
            mots.append(c[5].rstrip('/'))
    d = os.path.join(src, 'etc/NetworkManager/system-connections')
    for n in os.listdir(d) if os.path.isdir(d) else []:
        ini = configparser.RawConfigParser(strict=False)
        ini.read(os.path.join(d, n), encoding='utf-8')
        mots += [ini.get(s, k) for s, k in (('wifi', 'ssid'), ('802-11-wireless', 'ssid')) if ini.has_option(s, k)]
    return mots

def md5_des_paquets(cible):
    m, d = {}, os.path.join(cible, 'var/lib/dpkg')
    def note(chemin, somme):
        chemin = chemin.lstrip('/')
        if chemin.split('/')[0] in ('bin', 'sbin', 'lib', 'lib64'): chemin = 'usr/' + chemin
        m.setdefault(chemin, set()).add(somme)
    info = os.path.join(d, 'info')
    for n in os.listdir(info) if os.path.isdir(info) else []:
        if n.endswith('.md5sums'):
            for l in open(os.path.join(info, n), errors='replace'):
                if len(l) > 34: note(l[34:].rstrip('\n'), l[:32])
    if os.path.exists(os.path.join(d, 'status')):
        dans = False
        for l in open(os.path.join(d, 'status'), errors='replace'):
            if l.startswith('Conffiles:'): dans = True
            elif not l.startswith(' '): dans = False
            elif dans and len(l.split()) >= 2: note(*l.split()[:2])
    return m

def md5(chemin):
    h = hashlib.md5()
    with open(chemin, 'rb') as f:
        for b in iter(lambda: f.read(1 << 20), b''): h.update(b)
    return h.hexdigest()

def main(a):
    if len(a) != 2 or os.path.realpath(a[1]) == '/' or not os.path.isdir(os.path.join(a[1], 'etc')):
        print('usage : sudo python3 -I verif-anonyme.py MOTS.txt CIBLE   (un clone monte, pas ce systeme)')
        return 2
    cible = os.path.realpath(a[1])
    mots = [l.strip() for l in open(a[0], encoding='utf-8') if l.strip() and not l.startswith('#')]
    if not mots: print('MOTS.txt est vide') ; return 2
    for m in mots_du_systeme(os.environ.get('VERIF_SOURCE', '/')):
        if len(m) < 4 or m.lower() in BANAL: print('(mot trop banal, pas cherche : %s)' % m)
        elif m not in mots: mots.append(m)
    liste = [l.strip() for l in open(os.path.join(ICI, 'anonyme.liste')) if l.strip() and l[0] != '#']
    paquets, res, lus, sautes = md5_des_paquets(cible), [], 0, 0
    formes = [(m, vi.formes(m)[0]) for m in mots]
    def rate(e): raise e
    for racine, dossiers, noms in os.walk(cible, onerror=rate):
        for nom in list(dossiers) + noms:
            p = os.path.join(racine, nom) ; rel = os.path.relpath(p, cible) ; st = os.lstat(p)
            fichier = stat.S_ISREG(st.st_mode)
            if fichier and rel in paquets and md5(p) in paquets[rel]: sautes += 1 ; continue
            texte = os.fsencode(nom) + (b' -> ' + os.fsencode(os.readlink(p)) if stat.S_ISLNK(st.st_mode) else b'')
            for m, f in formes:
                if f in texte.lower(): res.append('NOM       /%s : %s' % (rel, m))
            parts = rel.split('/')
            if parts[0] == 'home' and len(parts) > 2 and not stat.S_ISDIR(st.st_mode):
                r = '/'.join(parts[2:]) ; sk = os.path.join(cible, 'etc/skel', r)
                skel = fichier and os.path.isfile(sk) and md5(sk) == md5(p)
                ok = any(l.count('/') == r.count('/') and fnmatch.fnmatchcase(r, l) for l in liste)
                if not (skel or ok): res.append('HORS LISTE /%s' % rel)
            if not fichier or parts[-2:-1] == ['bands']: continue
            lus += 1 ; compte = {}
            with open(p, 'rb') as f: vi.lire(f, mots, compte, [], False)
            o = OUVRE.get(os.path.splitext(nom)[1].lower())
            if o:
                try:
                    with o(p, 'rb') as f: vi.lire(f, mots, compte, [], False)
                except (OSError, EOFError, lzma.LZMAError): print('(pas ouvert, lu tel quel : /%s)' % rel)
            elif nom.endswith(('.zst', '.zip', '.sit', '.7z')) or nom.startswith('initrd.img'):
                print('(compresse, lu tel quel : /%s)' % rel)
            if compte: res.append('CONTENU   /%s : %s' % (rel, ', '.join('%s x %d' % c for c in compte.items())))
        if os.path.basename(racine) == 'bands':          # un sparsebundle, ses bandes a la suite
            compte, _ = vi.image(racine, mots, False)
            if compte: res.append('CONTENU   /%s : %s' % (os.path.relpath(racine, cible), ', '.join('%s x %d' % c for c in compte.items())))
    print('\n'.join(res))
    print('%d fichiers lus, %d identiques a leur paquet, %d mots cherches' % (lus, sautes, len(mots)))
    print('%d RESULTAT(S) : ce clone ne se donne pas.' % len(res) if res else 'RIEN TROUVE.')
    return 1 if res else 0

if __name__ == '__main__':
    try: sys.exit(main(sys.argv[1:]))
    except (OSError, UnicodeError, configparser.Error) as e: print('ERREUR, rien de prouve : %s' % e) ; sys.exit(2)
