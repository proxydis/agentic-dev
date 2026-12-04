#!/usr/bin/env bash
# Essai de cible-tests.py (sélection des tests d'une forme ciblée de fin-mecanique.sh), sans réseau : un petit dépôt
# fabriqué (app/ et tests/ du back, tests/playwright/ du front), des journaux pytest, vitest et e2e écrits à la main.
#   bash tests/essai-cible-tests.sh      (sortie 0 = tout passe ; quelques secondes)
set -uo pipefail
ICI=$(cd "$(dirname "$0")" && pwd)
C=$(dirname "$ICI")/cible-tests.py
T=$(mktemp -d "${TMPDIR:-/tmp}/essai-cible-XXXXXX")
trap 'rm -rf "$T"' EXIT
ECHECS=0
verifier() { if eval "$1"; then echo "  ok   $2"; else echo "  ÉCHEC $2"; ECHECS=$((ECHECS + 1)); fi; }
R=$T/r
g() { git -C "$R" -c user.name=e -c user.email=e@e.test "$@"; }
commit() { g add -A && g commit -qm "$1"; }
cible() {  # <mode> <sha> [--rouges <journal>] : liste dans $T/sortie, bilan dans $T/err, code dans $rc
  python3 -I "$C" "$1" "$R" "${@:2}" >"$T/sortie" 2>"$T/err"; rc=$?
}
a_seulement() {  # la sortie est exactement ces lignes (dans n'importe quel ordre)
  [ "$(sort "$T/sortie")" = "$(printf '%s\n' "$@" | sort)" ]
}

mkdir -p "$R/app/sous" "$R/tests/unit" "$R/tests/support" "$R/tests/playwright"
git init -q "$R"
# app/__init__.py écrirait un témoin s'il était exécuté : l'analyse doit rester statique
printf 'open("%s/execute", "w").write("x")\n' "$T" >"$R/app/__init__.py"
echo 'X = 1' >"$R/app/a.py"
echo 'from app.a import X' >"$R/app/b.py"                    # b importe a
echo 'from ..b import X' >"$R/app/sous/__init__.py"          # sous importe b (relatif, niveau 2), donc a par transitivité
echo 'from . import c' >"$R/app/sous/d2.py"                  # relatif de niveau 1 vers un sous-module
echo 'Z = 0' >"$R/app/sous/c.py"
echo 'Y = 2' >"$R/app/d.py"
echo 'import app.a' >"$R/tests/unit/test_a.py"               # direct
echo 'from app.b import X' >"$R/tests/unit/test_b.py"        # par b
echo 'from app import sous' >"$R/tests/unit/test_sous.py"    # par sous -> b -> a
echo 'import app.d' >"$R/tests/unit/test_d.py"               # sans rapport avec a
echo 'from app.d import Y' >"$R/tests/unit/aide.py"          # module d'aide des tests
echo 'from tests.unit.aide import Y' >"$R/tests/unit/test_aide.py"
echo 'def f(:' >"$R/tests/unit/test_casse.py"                # syntaxe invalide : ignoré par l'analyse, sans erreur
echo 'x = 1' >"$R/tests/support/outil.py"
echo 'import x' >"$R/tests/playwright/carte.e2e.mjs"
echo 'import x' >"$R/tests/playwright/menu.e2e.mjs"
echo 'export {}' >"$R/tests/playwright/navigateur.mjs"
echo '// lanceur sans liste de fichiers' >"$R/tests/playwright/lancer.mjs"
commit base; BASE=$(g rev-parse HEAD)

echo "1. back : module modifié, import direct, par un module, transitif et relatif"
echo 'X = 3' >"$R/app/a.py"; commit a
cible back "$BASE"
verifier '[ $rc -eq 0 ] && a_seulement tests/unit/test_a.py tests/unit/test_b.py tests/unit/test_sous.py' \
  "test_a (direct), test_b (par b), test_sous (sous -> b -> a) ; ni test_d ni test_aide"
verifier 'grep -q "^3 fichier(s) de test, 0 test(s) rouge(s)$" "$T/err"' "bilan sur la sortie d'erreur"
verifier '[ ! -e "$T/execute" ]' "rien du dépôt n'est exécuté (analyse ast)"

echo "2. back : module d'aide des tests modifié, fichier de test ajouté"
H=$(g rev-parse HEAD)
echo 'from app.d import Y  # aide' >"$R/tests/unit/aide.py"; echo 'pass' >"$R/tests/unit/test_neuf.py"; commit aide
cible back "$H"
verifier '[ $rc -eq 0 ] && a_seulement tests/unit/test_aide.py tests/unit/test_neuf.py' "test_aide (par aide.py) et le test ajouté"

echo "3. back : rouges lus dans le journal pytest"
cat >"$T/pytest.log" <<'EOF'
........F...
FAILED tests/unit/test_d.py::test_y[cas 1] - AssertionError: 1 != 2
ERROR tests/unit/test_aide.py::test_z - RuntimeError
ERROR tests/unit/test_disparu.py - ImportError
2 failed, 1 error
EOF
cible back "$H" --rouges "$T/pytest.log"
verifier '[ $rc -eq 0 ] && a_seulement tests/unit/test_aide.py tests/unit/test_neuf.py "tests/unit/test_d.py::test_y[cas 1]"' \
  "identifiant rouge gardé (paramètre à espace compris), rouge d'un fichier déjà choisi absorbé, fichier disparu ignoré"
verifier 'grep -q "3 test(s) rouge(s)" "$T/err" && grep -q "test_disparu.py ignoré" "$T/err"' "bilan : 3 rouges lus, le disparu signalé"
echo "........" >"$T/vide.log"
cible back "$H" --rouges "$T/vide.log"
verifier '[ $rc -eq 2 ] && grep -q "aucun test rouge lisible" "$T/err"' "journal sans rouge lisible : sortie 2 (repli)"

echo "4. back : sélection vide, trop large, configuration, sha inconnu, module supprimé"
H=$(g rev-parse HEAD); echo doc >"$R/LISEZMOI"; commit doc
cible back "$H"
verifier '[ $rc -eq 0 ] && [ ! -s "$T/sortie" ] && grep -q "^0 fichier(s)" "$T/err"' "rien de touché : liste vide, sortie 0"
MECA_CIBLE_MAX=2 cible back "$BASE"
verifier '[ $rc -eq 3 ] && grep -q "MECA_CIBLE_MAX" "$T/err"' "plus de MECA_CIBLE_MAX fichiers : sortie 3"
H=$(g rev-parse HEAD); echo '# conf' >"$R/tests/conftest.py"; commit conftest
cible back "$H"
verifier '[ $rc -eq 3 ] && grep -q "configuration des tests modifié : tests/conftest.py" "$T/err"' "conftest.py ajouté : sortie 3"
H=$(g rev-parse HEAD); echo 'y = 2' >"$R/tests/support/outil.py"; commit support
cible back "$H"
verifier '[ $rc -eq 3 ]' "tests/support/ modifié : sortie 3"
H=$(g rev-parse HEAD); echo '[tool]' >"$R/pyproject.toml"; commit pyproject
cible back "$H"; verifier '[ $rc -eq 3 ]' "pyproject.toml modifié : sortie 3"
cible back 0123456789abcdef0123456789abcdef01234567
verifier '[ $rc -eq 2 ]' "sha inconnu : sortie 2"
H=$(g rev-parse HEAD); g rm -q app/d.py; commit "d supprimé"
cible back "$H"
verifier '[ $rc -eq 0 ] && a_seulement tests/unit/test_d.py tests/unit/test_aide.py' "module supprimé : ses importeurs (directs et par aide.py) sont joués"

echo "5. front e2e : lanceur sans E2E_FICHIERS, puis avec"
H=$(g rev-parse HEAD); echo 'import y' >"$R/tests/playwright/carte.e2e.mjs"; commit carte
cible front-e2e "$H"
verifier '[ $rc -eq 2 ] && grep -q "ne lit pas encore E2E_FICHIERS" "$T/err"' "lanceur qui ignore E2E_FICHIERS : sortie 2 (repli)"
echo 'const f = process.env.E2E_FICHIERS;' >"$R/tests/playwright/lancer.mjs"; commit lanceur
cible front-e2e "$H"
verifier '[ $rc -eq 3 ]' "lanceur e2e modifié dans le diff : sortie 3"
H=$(g rev-parse HEAD); echo 'import z' >"$R/tests/playwright/carte.e2e.mjs"; commit carte2
printf '▶ menu.e2e.mjs\n✗ menu.e2e.mjs (12.0 s)\nTests navigateur : 1/2 verts\n  ✗ menu.e2e.mjs : 12.0 s\n' >"$T/e2e.log"
cible front-e2e "$H" --rouges "$T/e2e.log"
verifier '[ $rc -eq 0 ] && a_seulement tests/playwright/carte.e2e.mjs tests/playwright/menu.e2e.mjs' "e2e touché et e2e rouge du journal"
H=$(g rev-parse HEAD); echo 'export const x = 1' >"$R/tests/playwright/navigateur.mjs"; commit nav
cible front-e2e "$H"
verifier '[ $rc -eq 3 ] && grep -q "module partagé des e2e" "$T/err"' "module partagé des e2e modifié : sortie 3"
H=$(g rev-parse HEAD); echo '[]' >"$R/tests/playwright/quarantaine.json"; commit quarantaine
cible front-e2e "$H"
verifier '[ $rc -eq 0 ] && [ ! -s "$T/sortie" ]' "quarantaine.json seul : pas un repli, rien à jouer"

echo "6. front unit : les rouges du journal vitest seulement"
printf ' ✓ tests/ok.test.ts (3 tests)\n FAIL  tests/unit/carte.test.ts > Carte > zoom\n FAIL  tests/unit/carte.test.ts > Carte > pan\n' >"$T/vitest.log"
mkdir -p "$R/tests/unit"; echo 'x' >"$R/tests/unit/carte.test.ts"; commit vitest
H=$(g rev-parse HEAD); echo y >"$R/src.ts"; commit src
cible front-unit "$H" --rouges "$T/vitest.log"
verifier '[ $rc -eq 0 ] && a_seulement tests/unit/carte.test.ts' "fichier rouge du journal, une fois"
H=$(g rev-parse HEAD); echo 'export default {}' >"$R/vitest.config.ts"; commit vitestconf
cible front-unit "$H"; verifier '[ $rc -eq 3 ]' "vitest.config.ts modifié : sortie 3"
cible inconnu "$H"; verifier '[ $rc -eq 2 ]' "mode inconnu : sortie 2"

echo
[ "$ECHECS" -eq 0 ] && echo "TOUT PASSE" || echo "$ECHECS ÉCHEC(S)"
[ "$ECHECS" -eq 0 ]
