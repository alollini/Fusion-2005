#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
# demarrage-mac.py DOSSIER - dessine ce que le menu de demarrage d'un Mac (touche Option)
# montre pour un clone : un nom (.disk_label, .disk_label_2x) et une icone (.VolumeIcon.icns),
# pour une cle et pour un disque interne. Sert ici, une fois : le resultat est range dans
# cloner.sh (fonction "enseigne"). Il faut Pillow et la police DejaVu Sans.
#     python3 outils/demarrage-mac.py DOSSIER     ecrit aussi DOSSIER/enseigne.b64
# Et vos propres images (jamais dans ce depot : logos, photos), pour un fichier icones.txz a
# poser a cote de cloner.sh. Noms connus : Firefox, Terminal, "Changer de session" (les icones
# dans Tiger), cle-64, cle-128 (le menu de demarrage, selon la taille de la cle) :
#     python3 outils/demarrage-mac.py --images icones.txz Firefox=a.png cle-64=b.png ...
# "@Firefox", "@Terminal", "@Session" a la place d'un fichier : nos dessins (cloner/dessins.txz).
# L'idee et les deux formats viennent de TenLives (github.com/Jab-Bonstein/TenLives, e1070ba,
# cheetah/release/start_volume.py, licence MIT) ; les dessins et ce code sont a nous.
import base64, io, lzma, os, struct, sys, tarfile
from PIL import Image, ImageDraw, ImageFont
POLICE = "/usr/share/fonts/truetype/dejavu/DejaVuSans%s.ttf"
BLEU, GRIS, CLAIR, NOIR, BLANC = (52, 101, 164), (120, 126, 134), (214, 218, 223), (46, 52, 54), (255, 255, 255)
# La palette d'Apple pour ces etiquettes : 0 = le fond, et seize gris (les memes que grub-render-label).
GRISES = [(255, 0x00), (238, 0xf6), (221, 0xf7), (204, 0x2a), (187, 0xf8), (170, 0xf9), (153, 0x55), (136, 0xfa),
          (119, 0xfb), (102, 0x80), (85, 0xfc), (68, 0xfd), (51, 0xab), (34, 0xfe), (17, 0xff), (0, 0xd6)]

def etiquette(nom, m):          # m = 1 : 12 points de haut ; m = 2 : 24
    f = ImageFont.truetype(POLICE % "", 10 * m) ; l = int(f.getlength(nom)) + 4 * m
    i = Image.new("L", (l, 12 * m), 255) ; ImageDraw.Draw(i).text((2 * m, 9.5 * m), nom, fill=0, font=f, anchor="ls")
    t = bytes(min(GRISES, key=lambda g: abs(g[0] - v))[1] for v in range(256))
    return b"\1" + struct.pack(">HH", l, 12 * m) + i.tobytes().translate(t)

def dessin(cle):                # 1024 points, reduit ensuite
    i = Image.new("RGBA", (1024, 1024), (0, 0, 0, 0)) ; d = ImageDraw.Draw(i)
    if cle:                     # une cle USB debout : la prise en haut
        d.rounded_rectangle((372, 70, 652, 350), 24, fill=CLAIR, outline=GRIS, width=16)
        for x in (438, 538): d.rectangle((x, 150, x + 48, 210), fill=NOIR)
        d.rounded_rectangle((272, 320, 752, 960), 80, fill=BLEU, outline=NOIR, width=16)
        mot, y, t = "Linux", 640, 128
    else:                       # un disque interne, a plat
        d.rounded_rectangle((90, 220, 934, 820), 70, fill=CLAIR, outline=GRIS, width=16)
        d.rounded_rectangle((90, 560, 934, 820), 70, fill=BLEU, outline=NOIR, width=16)
        d.ellipse((800, 665, 850, 715), fill=(138, 226, 52))
        mot, y, t = "Linux", 690, 170
    d.text((512 if cle else 440, y), mot, fill=BLANC, font=ImageFont.truetype(POLICE % "-Bold", t), anchor="mm")
    if not cle: d.text((512, 390), "Fusion", fill=NOIR, font=ImageFont.truetype(POLICE % "-Bold", 170), anchor="mm")
    return i

def serre(b):                   # le PackBits des icones d'Apple
    o = bytearray() ; n = 0
    while n < len(b):
        r = 1
        while n + r < len(b) and r < 130 and b[n + r] == b[n]: r += 1
        if r >= 3: o += bytes((r + 125, b[n])) ; n += r ; continue
        k = n
        while n < len(b) and n - k < 128 and not (n + 2 < len(b) and b[n] == b[n + 1] == b[n + 2]): n += 1
        o += bytes((n - k - 1,)) + b[k:n]
    return bytes(o)

def peu(i, n):                  # peu de couleurs : trois fois moins lourd dans cloner.sh, a l'oeil le meme dessin
    a = i.getchannel("A") ; c = i.convert("RGB").quantize(n).convert("RGB") ; c.putalpha(a) ; return c

def icns(i):
    p = peu(i.resize((128, 128), Image.LANCZOS), 24) ; r, v, b, a = p.split() ; s = io.BytesIO()
    i.resize((256, 256), Image.LANCZOS).quantize(32, method=Image.Quantize.FASTOCTREE).save(s, "PNG", optimize=True)
    m = [(b"it32", bytes(4) + b"".join(serre(c.tobytes()) for c in (r, v, b))), (b"t8mk", a.tobytes()), (b"ic08", s.getvalue())]
    c = b"".join(t + struct.pack(">I", len(x) + 8) + x for t, x in m)
    return b"icns" + struct.pack(">I", len(c) + 8) + c

def general(quoi):              # nos dessins pour dessins.txz : un navigateur, un terminal, un changement de session
    i = Image.new("RGBA", (1024, 1024), (0, 0, 0, 0)) ; d = ImageDraw.Draw(i)
    if quoi == "Firefox":       # un globe : le logo du navigateur n'est pas a nous
        d.ellipse((72, 72, 952, 952), fill=BLEU, outline=NOIR, width=24)
        for m in (150, 330): d.ellipse((512 - m, 84, 512 + m, 940), outline=BLANC, width=26)
        for y, x in ((300, 385), (512, 426), (724, 385)): d.line((512 - x, y, 512 + x, y), fill=BLANC, width=26)
    elif quoi == "Terminal":
        d.rounded_rectangle((62, 132, 962, 892), 70, fill=NOIR, outline=GRIS, width=40)
        d.line((220, 320, 400, 460, 220, 600), fill=BLANC, width=60, joint="curve") ; d.line((460, 620, 720, 620), fill=BLANC, width=60)
    else:                       # une porte, et la fleche pour sortir
        d.rounded_rectangle((120, 82, 620, 942), 40, fill=CLAIR, outline=NOIR, width=30) ; d.ellipse((500, 490, 560, 550), fill=NOIR)
        d.polygon(((440, 420), (740, 420), (740, 290), (970, 512), (740, 734), (740, 604), (440, 604)), fill=BLEU, outline=NOIR, width=18)
    return i

def icns_image(chemin):         # de 16 a 128 points pour Tiger, 256 (ic08) pour le menu de demarrage
    i = general(chemin[1:]) if chemin[0] == "@" else Image.open(chemin).convert("RGBA") ; i = i.crop(i.getchannel("A").getbbox()) ; c = max(i.size)
    o = Image.new("RGBA", (c, c), (0, 0, 0, 0)) ; o.paste(i, ((c - i.width) // 2, (c - i.height) // 2)) ; m = []
    for n, t, k in ((16, b"is32", b"s8mk"), (32, b"il32", b"l8mk"), (48, b"ih32", b"h8mk"), (128, b"it32", b"t8mk")):
        r, v, b, a = o.resize((n, n), Image.LANCZOS).split()
        m += [(t, bytes(4 if n == 128 else 0) + b"".join(serre(x.tobytes()) for x in (r, v, b))), (k, a.tobytes())]
    s = io.BytesIO() ; o.resize((256, 256), Image.LANCZOS).save(s, "PNG", optimize=True) ; m.append((b"ic08", s.getvalue()))
    c = b"".join(t + struct.pack(">I", len(x) + 8) + x for t, x in m)
    return b"icns" + struct.pack(">I", len(c) + 8) + c

if __name__ == "__main__" and sys.argv[1] == "--images":
    with tarfile.open(sys.argv[2], "w:xz", format=tarfile.USTAR_FORMAT) as a:
        for x in sys.argv[3:]:
            nom, f = x.split("=", 1) ; b = icns_image(f) ; e = tarfile.TarInfo(nom + ".icns") ; e.size = len(b) ; e.mode = 0o644
            a.addfile(e, io.BytesIO(b)) ; print(nom, len(b))
elif __name__ == "__main__":
    os.chdir(sys.argv[1]) ; t = io.BytesIO() ; a = tarfile.open(fileobj=t, mode="w", format=tarfile.USTAR_FORMAT)
    for q, nom in (("cle", "Fusion - cl\u00e9"), ("disque", "Fusion - disque")):
        i = dessin(q == "cle") ; i.resize((256, 256), Image.LANCZOS).save(q + ".png")
        for f, x in (("disk_label", etiquette(nom, 1)), ("disk_label_2x", etiquette(nom, 2)), ("contentDetails", nom.encode()), ("icns", icns(i))):
            open(q + "." + f, "wb").write(x) ; e = tarfile.TarInfo(q + "." + f) ; e.size = len(x) ; a.addfile(e, io.BytesIO(x))
    a.close() ; z = lzma.compress(t.getvalue(), preset=9 | lzma.PRESET_EXTREME)
    open("enseigne.b64", "wb").write(base64.encodebytes(z)) ; print(len(t.getvalue()), "->", len(z), "octets")
