#!/usr/bin/env python3
"""Sélection des tests d'une partie mécanique allégée (fin-mecanique.sh, forme ciblée d'une commande `long`).

    cible-tests.py <back|front-unit|front-e2e> <dépôt> <sha de départ> [--rouges <journal du passage précédent>]
                   [--sortie-rouges <fichier>] [--reduite]

Écrit sur sa sortie la liste des tests à jouer, un par ligne (chemins relatifs au dépôt, ou identifiants pytest
`chemin::test`), et sur sa sortie d'erreur une ligne de bilan (« N fichier(s) de test, M test(s) rouge(s) ») ou le
motif d'un repli. Sortie 0 : la liste (vide = rien à jouer). 3 (sans --reduite) : sélection trop large ou fichier
de configuration des tests modifié, repli sur la commande complète. 2 : n'a pas pu calculer (sha inconnu, journal sans rouge lisible,
lanceur e2e sans E2E_FICHIERS), repli aussi. --sortie-rouges : les identifiants rouges retenus (fichier encore
présent) sont aussi écrits dans ce fichier, un par ligne (rouges rejoués seuls d'abord par fin-mecanique.sh).

Motif : sur un lot réel, une reprise d'un seul défaut à corriger a rejoué trois fois la suite complète du back
(plus de 65 min chacune) alors que 2 tests rouges étaient connus dès le premier passage ; une autre reprise, pour un
seul fichier de test modifié, a joué plus d'une heure de suite complète locale que la CI a rejouée ensuite.

Sélection :
- back : fichiers `tests/**/test_*.py` modifiés ou ajoutés depuis le sha ; pour chaque module Python des sources
  (CIBLE_SOURCES, défaut `app`) ou de
  `tests/` modifié (ou supprimé), les fichiers de test qui l'importent, directement ou par d'autres modules qui
  l'importent (fermeture transitive, analyse statique des `import` avec `ast` : rien du dépôt n'est exécuté) ; les
  identifiants rouges du journal pytest (`FAILED chemin::test`, `ERROR chemin::test` ou `ERROR chemin`).
- front-unit : vitest calcule lui-même les tests touchés (`vitest run --changed <sha>`) ; le script ne fournit que les
  fichiers rouges du journal (` FAIL  chemin > …`).
- front-e2e : fichiers `<CIBLE_E2E_DOSSIER>/*.e2e.mjs` modifiés (défaut `tests/e2e`), plus ceux marqués rouges
  (`✗ nom.e2e.mjs`) dans le journal du lanceur. Seulement si le lanceur des e2e du dépôt (CIBLE_E2E_LANCEUR, défaut
  `<CIBLE_E2E_DOSSIER>/lancer.mjs`) lit `E2E_FICHIERS` : sinon, sortie 2 et repli sur la commande complète. Le
  suffixe des fichiers e2e se règle par CIBLE_E2E_SUFFIXE (`.e2e.mjs`).

Bornes : plus de MECA_CIBLE_MAX fichiers de test (défaut 400), ou un fichier de configuration des tests modifié
(conftest.py, pyproject.toml, uv.lock, tests/support/, vitest.config.*, playwright*, lanceur e2e, package.json,
pnpm-lock.yaml ; en e2e, un module partagé du dossier des e2e) : sortie 3. Ces fichiers changent ce que fait
chaque test : seule la suite complète dit si rien ne casse.

Sélection réduite (--reduite, que fin-mecanique.sh pose en reprise. Mesure sur un dépôt réel : dès qu'un module atteint
depuis le point d'entrée de l'application change, la fermeture transitive donne plus de la moitié des fichiers de test,
et la règle retombait sur la suite complète à chaque passage). Pas de sortie 3 : la liste est prise par étages,
chaque étage en entier tant qu'il tient sous MECA_CIBLE_MAX, dans cet ordre : les rouges du journal (toujours, même
au-delà du plafond), les fichiers de test modifiés ou ajoutés, les importeurs directs des modules modifiés
(profondeur 1), ceux de profondeur 2, etc. Le premier étage qui ne tient pas en entier n'est pas pris, ni les
suivants : pas de coupe arbitraire au milieu d'un étage. Un fichier de configuration des tests modifié ne fait pas
sortir non plus : une ligne « configuration des tests modifiée : … » précède le bilan. Quand un étage a été laissé,
le bilan se termine par « ; réduite : <ce qui est gardé, profondeur gardée> ; fermeture complète : F fichiers,
laissée à la CI ». Les sorties 2 ne changent pas (sans rouge lisible, on ne sait pas ce qui est rouge).
"""
import ast
import os
import re
import subprocess
import sys
from collections import deque

MODES = ("back", "front-unit", "front-e2e")
# Dossiers du dépôt (réglages de l'installation, par l'environnement)
SOURCES = tuple((os.environ.get("CIBLE_SOURCES") or "app").split())
E2E_DOSSIER = (os.environ.get("CIBLE_E2E_DOSSIER") or "tests/e2e").rstrip("/")
E2E_SUFFIXE = os.environ.get("CIBLE_E2E_SUFFIXE") or ".e2e.mjs"
LANCEUR_E2E = os.environ.get("CIBLE_E2E_LANCEUR") or f"{E2E_DOSSIER}/lancer.mjs"
# fichier de données des e2e qui ne change pas ce que fait chaque test (liste de quarantaine)
E2E_NEUTRES = set((os.environ.get("CIBLE_E2E_NEUTRES") or "quarantaine.json").split())
# fichiers qui changent la collecte ou l'environnement de tous les tests : hors reprise, jamais de sélection quand
# l'un bouge ; en reprise (--reduite), sélection réduite et avertissement
CONFIG_NOMS = {"conftest.py", "pyproject.toml", "uv.lock", "setup.cfg", "pytest.ini", "package.json", "pnpm-lock.yaml"}
CONFIG_PREFIXES = ("tests/support/",)
CONFIG_MOTIFS = (re.compile(r"(^|/)vitest(\.[^/]+)?\.config\.[^/]+$"), re.compile(r"(^|/)playwright[^/]*$"))
# journaux : pytest (résumé court, `-q`), vitest, lanceur e2e du front
RE_PYTEST = re.compile(r"^(?:FAILED|ERROR) (.+?)(?: - .*)?$")
RE_VITEST = re.compile(r"^\s*FAIL\s+(\S+\.(?:test|spec)\.[cm]?[jt]sx?)\b")
RE_E2E = re.compile(r"✗ (\S+" + re.escape(E2E_SUFFIXE) + r")\b")
# pytest-xdist en `--dist loadgroup` suffixe l'identifiant de son groupe (`chemin::test[p]@groupe`), que pytest ne
# retrouve pas en argument (« not found », sortie 4 ; vu dans le journal d'une reprise réelle) : il est retiré. Un
# `@` dans un paramètre (`test[a@b]`) reste, puisque ce qui le suit contient `]`.
RE_GROUPE_XDIST = re.compile(r"@[^\[\]:@\s]+$")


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


def selection_back(depot, modifies):
    """(fichiers de test modifiés ou ajoutés, importeurs par profondeur) : etages[d - 1] est l'ensemble des fichiers de
    test atteints à la distance d d'un module modifié (1 = importeur direct), chacun compté à sa plus petite distance."""
    suivis = [c for c in git(depot, "ls-files", "-z", "--", *SOURCES, "tests").split("\0") if c.endswith(".py")]
    modules = {module_de(c): c for c in suivis}
    # modules modifiés ou supprimés (un module supprimé casse ceux qui l'importent encore : son nom reste résoluble)
    depart = {module_de(c) for c in modifies
              if c.endswith(".py") and c.startswith(tuple(f"{d}/" for d in SOURCES + ("tests",))) and not est_test_back(c)}
    connus = set(modules) | depart
    importeurs = {}
    for m, c in modules.items():
        for nom in imports_de(os.path.join(depot, c), m, c.endswith("__init__.py")):
            for dep in resoudre(nom, connus):
                if dep != m:
                    importeurs.setdefault(dep, set()).add(m)
    tests_modifies = {c for c in modifies if est_test_back(c) and c in suivis}
    # parcours en largeur : la distance d'un module est le nombre d'imports qui le séparent d'un module modifié
    etages, distance, file = [], dict.fromkeys(depart, 0), deque(depart)
    while file:
        m = file.popleft()
        for imp in importeurs.get(m, ()):
            if imp in distance:
                continue
            d = distance[imp] = distance[m] + 1
            file.append(imp)
            c = modules[imp]
            if est_test_back(c) and c not in tests_modifies:
                while len(etages) < d:
                    etages.append(set())  # une profondeur sans fichier de test (modules intermédiaires) reste un étage
                etages[d - 1].add(c)
    return tests_modifies, etages


def reduire(fichiers_rouges, etages, maximum):
    """Sélection réduite : les rouges toujours, puis les étages pris en entier tant qu'ils tiennent sous le plafond ;
    le premier qui ne tient pas arrête tout. Rend (fichiers pris, indice du dernier étage pris : -1 aucun, 0 tests
    modifiés, d importeurs de profondeur d)."""
    pris, garde = set(), -1
    for i, etage in enumerate(etages):
        if len(fichiers_rouges | pris | etage) > maximum:
            break
        pris |= etage
        garde = i
    return pris, garde


def description_reduite(etages, garde, rouges, complet):
    """« rouges, tests modifiés, importeurs jusqu'à la profondeur P ; profondeur P+1 non prise (…) ; fermeture
    complète : F fichiers, laissée à la CI »"""
    parts = ["rouges"] if rouges else []
    if garde < 0:
        parts.append(f"sans les tests modifiés ({len(etages[0])} fichiers, au-delà du plafond)")
    else:
        parts.append("tests modifiés")
        parts.append(f"importeurs jusqu'à la profondeur {garde}" if garde >= 1 else "aucun importeur")
    texte = ", ".join(parts)
    if 0 <= garde < len(etages) - 1:
        texte += (f" ; profondeur {garde + 1} non prise ({len(etages[garde + 1])} fichiers de plus, "
                  "ne tient pas en entier)")
    return f"{texte} ; fermeture complète : {complet} fichiers, laissée à la CI"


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
                x = f"{E2E_DOSSIER}/{os.path.basename(x)}"
            elif mode == "back":
                x = RE_GROUPE_XDIST.sub("", x)
            if x not in ids:
                ids.append(x)
    if not ids:
        # rouge sans test nommé (délai dépassé, collecte cassée, serveur mort) : rien ne dit quoi rejouer
        raise Repli(2, "aucun test rouge lisible dans le journal du passage précédent")
    return ids


def motif_config(mode, c):
    nom = os.path.basename(c)
    if nom in CONFIG_NOMS or c.startswith(CONFIG_PREFIXES) or c == LANCEUR_E2E \
            or any(r.search(c) for r in CONFIG_MOTIFS):
        return f"fichier de configuration des tests modifié : {c}"
    if mode == "front-e2e" and c.startswith(f"{E2E_DOSSIER}/") and not c.endswith(E2E_SUFFIXE) \
            and nom not in E2E_NEUTRES:
        # module partagé des e2e (navigateur, faux services, session) : il touche tous les tests
        return f"module partagé des e2e modifié : {c}"
    return None


def calculer(mode, depot, depuis, journal, maximum, reduite=False):
    """Rend (liste, nombre de fichiers, nombre de rouges lus, rouges retenus, fichiers de configuration modifiés,
    description de la réduction ou None si rien n'a été laissé)."""
    git(depot, "rev-parse", "--verify", "-q", f"{depuis}^{{commit}}")
    # --no-renames : un fichier renommé compte deux fois (l'ancien chemin, supprimé ; le nouveau, ajouté)
    modifies = [c for c in git(depot, "diff", "--name-only", "--no-renames", "-z", depuis, "HEAD").split("\0") if c]
    config = []
    for c in modifies:
        motif = motif_config(mode, c)
        if motif and not reduite:
            raise Repli(3, motif)
        if motif:
            config.append(c)  # en reprise : sélection réduite quand même, la CI joue la suite complète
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
        tests_modifies, importeurs = selection_back(depot, modifies)
    elif mode == "front-e2e":
        tests_modifies = {c for c in modifies if c.startswith(f"{E2E_DOSSIER}/") and c.endswith(E2E_SUFFIXE) and c in presents}
        importeurs = []
    else:
        tests_modifies, importeurs = set(), []  # vitest --changed fait la sélection des tests touchés
    etages = [tests_modifies] + importeurs
    retenus = []
    for r in rouges:
        if r.split("::", 1)[0] in presents:
            retenus.append(r)
        else:
            print(f"cible-tests : rouge {r} ignoré, son fichier n'existe plus", file=sys.stderr)
    fichiers_rouges = {r.split("::", 1)[0] for r in retenus}
    ferme = set().union(*etages)
    complet = len(ferme | fichiers_rouges)
    description = None
    if complet <= maximum:
        fichiers = ferme
    elif not reduite:
        if len(ferme) > maximum:
            raise Repli(3, f"plus de {maximum} fichiers de test importent les modules modifiés (MECA_CIBLE_MAX)")
        raise Repli(3, f"{complet} fichiers de test à jouer, plus que MECA_CIBLE_MAX={maximum}")
    else:
        fichiers, garde = reduire(fichiers_rouges, etages, maximum)
        description = description_reduite(etages, garde, retenus, complet)
    sortie = sorted(fichiers)
    for r in retenus:
        if r.split("::", 1)[0] not in fichiers and r not in sortie:  # un fichier déjà choisi en entier couvre ses tests
            sortie.append(r)
    nb_fichiers = len({x.split("::", 1)[0] for x in sortie})
    return sortie, nb_fichiers, len(rouges), retenus, config, description


def main(argv):
    args = list(argv)
    reduite = "--reduite" in args
    if reduite:
        args.remove("--reduite")
    valeurs = {}
    for opt in ("--rouges", "--sortie-rouges"):
        if opt in args:
            i = args.index(opt)
            if i + 1 >= len(args):
                print(f"cible-tests : {opt} sans fichier", file=sys.stderr)
                return 2
            valeurs[opt] = args[i + 1]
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
        sortie, nb_fichiers, nb_rouges, retenus, config, description = calculer(
            mode, depot, depuis, valeurs.get("--rouges"), maximum, reduite)
    except Repli as e:
        print(f"cible-tests : {e}", file=sys.stderr)
        return e.code
    if "--sortie-rouges" in valeurs:
        try:
            with open(valeurs["--sortie-rouges"], "w", encoding="utf-8") as f:
                f.writelines(f"{r}\n" for r in retenus)
        except OSError as e:
            print(f"cible-tests : liste des rouges non écrite ({e.strerror}) : {valeurs['--sortie-rouges']}", file=sys.stderr)
            return 2
    for x in sortie:
        print(x)
    if config:
        print(f"cible-tests : configuration des tests modifiée : {', '.join(config)} ; la suite complète est laissée "
              "à la CI", file=sys.stderr)
    bilan = f"{nb_fichiers} fichier(s) de test, {nb_rouges} test(s) rouge(s)"
    print(f"{bilan} ; réduite : {description}" if description else bilan, file=sys.stderr)  # toujours la dernière ligne
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
