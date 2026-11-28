# Datamosh pour DaVinci Resolve Studio (macOS)

C'est un vrai datamosh. Les I-frames sont supprimées et les P-frames répétées directement dans le
flux compressé (MPEG-4 Part 2). L'image est ensuite décodée telle quelle, flux cassé compris.
Tout se pilote depuis un panneau dans Resolve.

## Installation

```bash
bash install.sh
```

Le script installe `ffmpeg` et `python` via Homebrew s'ils manquent, puis copie :
- `Datamosh.lua` vers `~/Library/Application Support/Blackmagic Design/DaVinci Resolve/Fusion/Scripts/Edit/`
- `mosh_engine.py` vers `~/Library/Application Support/Datamosh/`

Redémarre Resolve, puis ouvre **Workspace > Scripts > Edit > Datamosh**.

## Utilisation

| Plage | Usage |
|---|---|
| Autour de la tête de lecture | Place la tête sur une coupe A→B. Le mouvement de B coule sur l'image de A (bloom). |
| Clip sous la tête de lecture | Traite tout le clip. |

- **Bloom** : supprime les I-frames (sauf la première image de la plage).
- **Glide** : répète N fois la P-frame sous la tête de lecture. Le mouvement de cette image se répète en boucle et fait fondre l'image.
- **Qualité** : 1 donne une image nette. Au-delà de 5, les blocs deviennent visibles.

Le résultat (ProRes 422 HQ) est écrit dans `~/Movies/Datamosh/<projet>/`. Il est importé dans le bin
« Datamosh » et posé sur une nouvelle piste vidéo, au-dessus de la plage d'origine.

## Moteur en ligne de commande

```bash
python3 mosh_engine.py in.mov out.mov --fps 30 --bloom --glide 40:25
```
