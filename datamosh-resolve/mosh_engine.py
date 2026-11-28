#!/usr/bin/env python3
"""Moteur de datamosh réel (manipulation du flux MPEG-4 Part 2).

Chaîne : source -> MPEG-4 ASP brut (.m4v, sans B-frames, GOP géant)
         -> suppression des I-VOP et/ou duplication de P-VOP dans le flux compressé
         -> décodage du flux cassé par FFmpeg -> ProRes 422 HQ.

Aucune dépendance hors bibliothèque standard ; nécessite ffmpeg.
"""
import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile

VOP = 0xB6  # start code d'une image (Video Object Plane)
TYPES = "IPBS"


def find_ffmpeg(explicit=None):
    for c in [explicit, shutil.which("ffmpeg"), "/opt/homebrew/bin/ffmpeg",
              "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"]:
        if c and os.path.isfile(c) and os.access(c, os.X_OK):
            return c
    sys.exit("ffmpeg introuvable : installe-le avec `brew install ffmpeg`.")


def run(cmd):
    p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if p.returncode != 0:
        sys.exit("Échec : %s\n%s" % (" ".join(cmd), p.stderr.decode(errors="replace")[-2000:]))


def split_frames(data):
    """Découpe un flux m4v en (en-tête, [(type, octets), ...]).

    Une image = les en-têtes qui la précèdent (GOV, VOL répété) + son VOP,
    jusqu'au start code suivant qui n'appartient plus à cette image."""
    codes = []
    i = data.find(b"\x00\x00\x01")
    while i != -1:
        codes.append(i)
        i = data.find(b"\x00\x00\x01", i + 3)
    vops = [c for c in codes if c + 4 < len(data) and data[c + 3] == VOP]
    if not vops:
        sys.exit("Aucune image MPEG-4 trouvée dans le flux.")
    # début de chaque image = premier start code après la fin du VOP précédent
    starts, prev_vop = [], -1
    for v in vops:
        s = v
        for c in codes:
            if prev_vop < c <= v:
                s = c
                break
        starts.append(s)
        prev_vop = v
    header = data[:starts[0]]
    frames = []
    for k, v in enumerate(vops):
        end = starts[k + 1] if k + 1 < len(starts) else len(data)
        frames.append((TYPES[data[v + 4] >> 6], data[starts[k]:end]))
    return header, frames


def mosh(frames, bloom_from, bloom_to, glides, keep_length):
    """bloom : supprime les I-VOP d'index dans [bloom_from, bloom_to) (l'image 0 est toujours gardée).
    glides : liste de (index, répétitions) ; la P-VOP d'index donné est répétée.
    keep_length : la durée de sortie = durée d'entrée (une I supprimée est remplacée par
    la P précédente ; les répétitions d'un glide remplacent les images suivantes)."""
    glide_map = dict(glides)
    out, removed, skip = [], 0, 0
    for idx, (t, b) in enumerate(frames):
        if skip:
            skip -= 1
            continue
        if t == "I" and idx > 0 and bloom_from <= idx < bloom_to:
            removed += 1
            if keep_length and out[-1][0] != "I":
                out.append(out[-1])
            continue
        out.append((t, b))
        n = glide_map.get(idx, 0)
        if n and t != "I":
            out.extend([(t, b)] * n)
            if keep_length:
                skip = n
    if keep_length:
        out = out[:len(frames)]
    return out, removed


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("input")
    ap.add_argument("output")
    ap.add_argument("--fps", required=True, help="ex. 30, 29.97, 24000/1001")
    ap.add_argument("--quality", type=int, default=2, help="qscale MPEG-4, 1 (max) à 31")
    ap.add_argument("--bloom", action="store_true", help="supprimer les I-frames (bloom)")
    ap.add_argument("--bloom-from", type=int, default=1)
    ap.add_argument("--bloom-to", type=int, default=10**9)
    ap.add_argument("--glide", action="append", default=[],
                    help="INDEX:REPETITIONS (répétable)")
    ap.add_argument("--free-length", action="store_true",
                    help="ne pas conserver la durée d'origine (les répétitions allongent le plan)")
    ap.add_argument("--ffmpeg")
    ap.add_argument("--keep-temp", action="store_true")
    a = ap.parse_args()

    ff = find_ffmpeg(a.ffmpeg)
    tmp = tempfile.mkdtemp(prefix="mosh_")
    try:
        enc = os.path.join(tmp, "enc.m4v")
        bad = os.path.join(tmp, "moshed.m4v")
        # Encodage favorable au mosh : pas de B-frames, GOP immense, I-frames seulement aux coupes.
        run([ff, "-v", "error", "-y", "-i", a.input, "-an", "-map", "0:v:0",
             "-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2,format=yuv420p",
             "-c:v", "mpeg4", "-q:v", str(a.quality), "-bf", "0", "-g", "100000",
             "-f", "m4v", enc])
        with open(enc, "rb") as f:
            header, frames = split_frames(f.read())
        glides = []
        for g in a.glide:
            i, n = g.split(":")
            glides.append((int(i), int(n)))
        out, removed = mosh(frames, a.bloom_from if a.bloom else 1,
                            a.bloom_to if a.bloom else 0, glides, not a.free_length)
        with open(bad, "wb") as f:
            f.write(header)
            for _, b in out:
                f.write(b)
        # Décodage du flux cassé : l'horloge interne des VOP est ignorée, on impose la cadence.
        run([ff, "-v", "error", "-y", "-fflags", "+genpts", "-err_detect", "ignore_err",
             "-r", a.fps, "-f", "m4v", "-i", bad,
             "-c:v", "prores_ks", "-profile:v", "3", "-pix_fmt", "yuv422p10le",
             "-r", a.fps, a.output])
        print(json.dumps({
            "ok": True, "output": a.output,
            "frames_in": len(frames), "frames_out": len(out),
            "iframes_removed": removed,
            "frame_types": "".join(t for t, _ in frames),
        }))
    finally:
        if a.keep_temp:
            print("temp:", tmp, file=sys.stderr)
        else:
            shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    main()
