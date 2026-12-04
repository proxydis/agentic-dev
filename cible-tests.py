#!/usr/bin/env python3
"""Sélection des tests d'une partie mécanique allégée (fin-mecanique.sh, forme ciblée d'une commande `long`).

    cible-tests.py <back|front-unit|front-e2e> <dépôt> <sha de départ> [--rouges <journal du passage précédent>]

Écrit sur sa sortie la liste des tests à jouer, un par ligne (chemins relatifs au dépôt, ou identifiants pytest
`chemin::test`), et sur sa sortie d'erreur une ligne de bilan (« N fichier(s) de test, M test(s) rouge(s) ») ou le
motif d'un repli. Sortie 0 : la liste (vide = rien à jouer). 3 : sélection trop large ou fichier de configuration
des tests modifié, repli sur la commande complète. 2 : n'a pas pu calculer (sha inconnu, journal sans rouge lisible,
lanceur e2e sans E2E_FICHIERS), repli aussi.

Motif : sur un lot réel, une reprise d'un seul défaut à corriger a rejoué trois fois la suite complète du back
(plus de 65 min chacune) alors que 2 tests rouges étaient connus dès le premier passage ; une autre reprise, pour un
seul fichier de test modifié, a joué plus d'une heure de suite complète locale que la CI a rejouée ensuite.

Sélection :
- back : fichiers `tests/**/test_*.py` modifiés ou ajoutés depuis le sha ; pour chaque module Python de `app/` ou de
  `tests/` modifié (ou supprimé), les fichiers de test qui l'importent, directement ou par d'autres modules qui
  l'importent (fermeture transitive, analyse statique des `import` avec `ast` : rien du dépôt n'est exécuté) ; les
  identifiants rouges du journal pytest (`FAILED chemin::test`, `ERROR chemin::test` ou `ERROR chemin`).
- front-unit : vitest calcule lui-même les tests touchés (`vitest run --changed <sha>`) ; le script ne fournit que les
  fichiers rouges du journal (` FAIL  chemin > …`).
- front-e2e : fichiers `tests/playwright/*.e2e.mjs` modifiés, plus ceux marqués rouges (`✗ nom.e2e.mjs`) dans le
  journal du lanceur. Seulement si le lanceur du dépôt (`tests/playwright/lancer.mjs`) lit `E2E_FICHIERS` : sinon,
  sortie 2 et repli sur la commande complète.

Bornes : plus de MECA_CIBLE_MAX fichiers de test (défaut 400), ou un fichier de configuration des tests modifié
(conftest.py, pyproject.toml, uv.lock, tests/support/, vitest.config.*, playwright*, lanceur e2e, package.json,
pnpm-lock.yaml ; en e2e, un module partagé de tests/playwright/) : sortie 3. Ces fichiers changent ce que fait
chaque test : seule la suite complète dit si rien ne casse.
"""
import ast
import os
import re
import subprocess
import sys
from collections import deque

MODES = ("back", "front-unit", "front-e2e")
LANCEUR_E2E = "tests/playwright/lancer.mjs"
# fichiers qui changent la collecte ou l'environnement de tous les tests : jamais de sélection quand l'un bouge
CONFIG_NOMS = {"conftest.py", "pyproject.toml", "uv.lock", "setup.cfg", "pytest.ini", "package.json", "pnpm-lock.yaml"}
CONFIG_PREFIXES = ("tests/support/",)
CONFIG_MOTIFS = (re.compile(r"(^|/)vitest(\.[^/]+)?\.config\.[^/]+$"), re.compile(r"(^|/)playwright[^/]*$"))
# journaux : pytest (résumé court, `-q`), vitest, lanceur e2e du front
RE_PYTEST = re.compile(r"^(?:FAILED|ERROR) (.+?)(?: - .*)?$")
RE_VITEST = re.compile(r"^\s*FAIL\s+(\S+\.(?:test|spec)\.[cm]?[jt]sx?)\b")
RE_E2E = re.compile(r"✗ (\S+\.e2e\.mjs)\b")


class Repli(Exception):
    def __init__(self, code, motif):
        super().__init__(motif)
        self.code = code


def git(depot, *args):
    r = subprocess.run(["git", "-C", depot, *args], capture_output=True, text=True)
    if r.returncode != 0:
        raise Repli(2, f"git {' '.join(args)} : {r.stderr.strip()[:200]}")
    return r.stdout


def est_test_back(chemin):
    return chemin.startswith("tests/") and chemin.endswith(".py") and os.path.basename(chemin).startswith("test_")


def module_de(chemin):
    m = chemin[:-3].replace("/", ".")
    return m[: -len(".__init__")] if m.endswith(".__init__") else m


def imports_de(chemin_abs, module, est_paquet):
    """Noms de modules importés par un fichier (candidats : le résolveur ne garde que ceux du dépôt)."""
    try:
        with open(chemin_abs, encoding="utf-8") as f:
            arbre = ast.parse(f.read(), filename=chemin_abs)
    except (OSError, SyntaxError, ValueError):
        return set()
    noms = set()
    paquet = module if est_paquet else module.rpartition(".")[0]
    for n in ast.walk(arbre):
        if isinstance(n, ast.Import):
            noms.update(a.name for a in n.names)
        elif isinstance(n, ast.ImportFrom):
            if n.level:
                base = paquet
                for _ in range(n.level - 1):
                    base = base.rpartition(".")[0]
                base = f"{base}.{n.module}" if n.module else base
            else:
                base = n.module or ""
            if base:
                noms.add(base)
            # `from paquet import sous_module` : le sous-module est une dépendance s'il existe
            noms.update(f"{base}.{a.name}" if base else a.name for a in n.names if a.name != "*")
    return noms


def resoudre(nom, modules):
    """Le module du dépôt désigné par un nom importé, et ses paquets parents (leur __init__ s'exécute aussi)."""
    trouves = set()
    for candidat in (nom, f"tests.{nom}"):  # des tests importent `support.x` avec tests/ dans le chemin
        parties = candidat.split(".")
        for i in range(len(parties), 0, -1):
            m = ".".join(parties[:i])
            if m in modules:
                trouves.add(m)
        if trouves:
            break
    return trouves


def selection_back(depot, modifies, maximum):
    suivis = [c for c in git(depot, "ls-files", "-z", "--", "app", "tests").split("\0") if c.endswith(".py")]
    modules = {module_de(c): c for c in suivis}
    # modules modifiés ou supprimés (un module supprimé casse ceux qui l'importent encore : son nom reste résoluble)
    depart = {module_de(c) for c in modifies
              if c.endswith(".py") and (c.startswith("app/") or c.startswith("tests/")) and not est_test_back(c)}
    connus = set(modules) | depart
    importeurs = {}
    for m, c in modules.items():
        for nom in imports_de(os.path.join(depot, c), m, c.endswith("__init__.py")):
            for dep in resoudre(nom, connus):
                if dep != m:
                    importeurs.setdefault(dep, set()).add(m)
    choisis = {c for c in modifies if est_test_back(c) and c in suivis}
    vus, file = set(depart), deque(depart)
    while file:
        m = file.popleft()
        for imp in importeurs.get(m, ()):
            if imp in vus:
                continue
            vus.add(imp)
            file.append(imp)
            c = modules[imp]
            if est_test_back(c):
                choisis.add(c)
                if len(choisis) > maximum:
                    raise Repli(3, f"plus de {maximum} fichiers de test importent les modules modifiés (MECA_CIBLE_MAX)")
    return choisis


def rouges_du_journal(mode, journal):
    try:
        lignes = open(journal, encoding="utf-8", errors="replace").read().splitlines()
    except OSError as e:
        raise Repli(2, f"journal du passage précédent illisible ({e.strerror}) : {journal}")
    ids = []
    for ligne in lignes:
        if mode == "back":
            m = RE_PYTEST.match(ligne.strip())
        elif mode == "front-unit":
            m = RE_VITEST.match(ligne)
        else:
            m = RE_E2E.search(ligne)
        if m:
            x = m.group(1).strip()
            if mode == "front-e2e":
                x = f"tests/playwright/{os.path.basename(x)}"
            if x not in ids:
                ids.append(x)
    if not ids:
        # rouge sans test nommé (délai dépassé, collecte cassée, serveur mort) : rien ne dit quoi rejouer
        raise Repli(2, "aucun test rouge lisible dans le journal du passage précédent")
    return ids


def calculer(mode, depot, depuis, journal, maximum):
    git(depot, "rev-parse", "--verify", "-q", f"{depuis}^{{commit}}")
    # --no-renames : un fichier renommé compte deux fois (l'ancien chemin, supprimé ; le nouveau, ajouté)
    modifies = [c for c in git(depot, "diff", "--name-only", "--no-renames", "-z", depuis, "HEAD").split("\0") if c]
    for c in modifies:
        nom = os.path.basename(c)
        if nom in CONFIG_NOMS or c.startswith(CONFIG_PREFIXES) or c == LANCEUR_E2E \
                or any(r.search(c) for r in CONFIG_MOTIFS):
            raise Repli(3, f"fichier de configuration des tests modifié : {c}")
        if mode == "front-e2e" and c.startswith("tests/playwright/") and not c.endswith(".e2e.mjs") \
                and nom != "quarantaine.json":
            # module partagé des e2e (navigateur, faux services, session) : il touche tous les tests
            raise Repli(3, f"module partagé des e2e modifié : {c}")
    if mode == "front-e2e":
        try:
            lanceur = open(os.path.join(depot, LANCEUR_E2E), encoding="utf-8").read()
        except OSError:
            raise Repli(2, f"lanceur e2e absent : {LANCEUR_E2E}")
        if "E2E_FICHIERS" not in lanceur:
            raise Repli(2, f"le lanceur e2e du dépôt ({LANCEUR_E2E}) ne lit pas encore E2E_FICHIERS")
    rouges = rouges_du_journal(mode, journal) if journal else []
    presents = set(git(depot, "ls-files", "-z").split("\0"))
    if mode == "back":
        fichiers = selection_back(depot, modifies, maximum)
    elif mode == "front-e2e":
        fichiers = {c for c in modifies if c.startswith("tests/playwright/") and c.endswith(".e2e.mjs") and c in presents}
    else:
        fichiers = set()  # vitest --changed fait la sélection des tests touchés
    sortie = sorted(fichiers)
    for r in rouges:
        f = r.split("::", 1)[0]
        if f not in presents:
            print(f"cible-tests : rouge {r} ignoré, son fichier n'existe plus", file=sys.stderr)
            continue
        if f not in fichiers and r not in sortie:  # un fichier déjà choisi en entier couvre ses tests
            sortie.append(r)
    nb_fichiers = len({x.split("::", 1)[0] for x in sortie})
    if nb_fichiers > maximum:
        raise Repli(3, f"{nb_fichiers} fichiers de test à jouer, plus que MECA_CIBLE_MAX={maximum}")
    return sortie, nb_fichiers, len(rouges)


def main(argv):
    args = list(argv)
    journal = None
    if "--rouges" in args:
        i = args.index("--rouges")
        if i + 1 >= len(args):
            print("cible-tests : --rouges sans journal", file=sys.stderr)
            return 2
        journal = args[i + 1]
        del args[i:i + 2]
    if len(args) != 3 or args[0] not in MODES:
        print(__doc__.split("\n\n")[1], file=sys.stderr)
        return 2
    mode, depot, depuis = args
    try:
        maximum = int(os.environ.get("MECA_CIBLE_MAX") or 400)
    except ValueError:
        maximum = 400
    try:
        sortie, nb_fichiers, nb_rouges = calculer(mode, depot, depuis, journal, maximum)
    except Repli as e:
        print(f"cible-tests : {e}", file=sys.stderr)
        return e.code
    for x in sortie:
        print(x)
    print(f"{nb_fichiers} fichier(s) de test, {nb_rouges} test(s) rouge(s)", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
