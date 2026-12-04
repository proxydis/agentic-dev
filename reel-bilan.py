#!/usr/bin/env python3
"""reel-bilan.py : bilan d'un côté des preuves en réel, pour les lignes stables du log de chaîne de run-lot.sh et de
run-reel.sh.

    reel-bilan.py <dossier du côté> [<commit attendu>]

Lit <dossier>/rapport.json, écrit par le lanceur des preuves du dépôt (reel-back.txt, reel-front.txt) :

    {"app": "back", "cible": "preprod", "commit_attendu": "<sha>", "commit_servi": "<sha>",
     "verdict": "vert" | "rouge" | "non_joue", "motif": "<si non joué>",
     "preuves": [{"carte": 12, "id": "B12", "critere": "…", "classe": "S" | "T" | "M" | "X",
                  "verdict": "vert" | "rouge" | "non_joue", "motif": "…", "quarantaine": "<date, facultatif>",
                  "pieces": ["pieces/…"]}]}

et écrit une ligne, champs séparés par des tabulations :

    <commit servi, 8 caractères> <preuves> <rouges> <non jouées> <cartes rouges : 9,52 | -> <rapport.md | ->

Sans rapport lisible (la commande d'attente n'a pas pu tourner, le lanceur n'a pas été joué) : le commit attendu
(8 caractères) ou « ? », zéro preuve, et « - ». Une preuve rouge en quarantaine datée ne compte pas rouge : le lanceur
ne la compte pas non plus. Sortie 0 toujours : ce script ne juge rien, le verdict est la sortie du moteur."""
import json
import sys
from pathlib import Path


def main():
    dossier = Path(sys.argv[1])
    attendu = (sys.argv[2] if len(sys.argv) > 2 else "") or "?"
    try:
        rapport = json.loads((dossier / "rapport.json").read_text(encoding="utf-8"))
        preuves = [p for p in rapport.get("preuves") or [] if isinstance(p, dict)]
    except (OSError, ValueError, AttributeError):
        print("\t".join((attendu[:8], "0", "0", "0", "-", "-")))
        return
    rouges = [p for p in preuves if p.get("verdict") == "rouge" and not p.get("quarantaine")]
    non_jouees = [p for p in preuves if p.get("verdict") == "non_joue"]
    cartes = sorted({str(p.get("carte")) for p in rouges if str(p.get("carte") or "").isdigit()}, key=int)
    servi = str(rapport.get("commit_servi") or attendu)[:8]
    md = dossier / "rapport.md"
    print("\t".join((servi, str(len(preuves)), str(len(rouges)), str(len(non_jouees)), ",".join(cartes) or "-",
                     str(md) if md.is_file() else "-")))


if __name__ == "__main__":
    main()
