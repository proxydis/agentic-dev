#!/usr/bin/env bash
# Essai du passage allégé de fin-mecanique.sh (MECA_ALLEGE=1) et de la forme ciblée des commandes longues (reprise,
# rouge puis ciblé, sélection vide, repli, MECA_CIBLE=0), sans réseau : des dépôts git locaux, des listes de commandes
# qui comptent leurs passages.   bash tests/essai-fin-mecanique.sh      (sortie 0 = tout passe ; quelques secondes)
set -uo pipefail
ICI=$(cd "$(dirname "$0")" && pwd)
M=$(dirname "$ICI")/fin-mecanique.sh
T=$(mktemp -d "${TMPDIR:-/tmp}/essai-fin-meca-XXXXXX")
trap 'rm -rf "$T"' EXIT
ECHECS=0
verifier() { if eval "$1"; then echo "  ok   $2"; else echo "  ÉCHEC $2"; ECHECS=$((ECHECS + 1)); fi; }
git init -q "$T/r" && git -C "$T/r" -c user.name=e -c user.email=e@e.test commit -q --allow-empty -m a
cat >"$T/liste.txt" <<EOF
build | test ! -f $T/build-rouge
e2e apres=build long | echo e2e >>$T/compte
EOF
meca() { MECA_DISQUE_MIO=1 MECA_TMP="$T/tmp" bash "$M" back "$T/r" origin/x "$T/j" "$T/liste.txt"; }
passages() { wc -l <"$T/compte" 2>/dev/null || echo 0; }

echo "1. premier passage : tout est joué"
meca >"$T/r1.md"; verifier '[ "$(passages)" -eq 1 ] && ! grep -q repris "$T/r1.md"' "e2e joué"
echo "2. passage allégé, même tête : e2e vert repris, pas rejoué"
MECA_ALLEGE=1 meca >"$T/r2.md"
verifier '[ "$(passages)" -eq 1 ] && grep -qF "repris  **e2e**" "$T/r2.md" && grep -q "VERT" "$T/r2.md"' "e2e repris, verdict vert"
echo "3. passage allégé, build rouge : e2e sauté, pas repris"
touch "$T/build-rouge"; MECA_ALLEGE=1 meca >"$T/r3.md"
verifier 'grep -qF "sautée  **e2e**" "$T/r3.md" && ! grep -qF "repris" "$T/r3.md" && grep -q "ROUGE" "$T/r3.md"' "e2e sauté, verdict rouge"
echo "4. passage allégé après le rouge : e2e sauté au passage d'avant, donc rejoué"
rm "$T/build-rouge"; MECA_ALLEGE=1 meca >"$T/r4.md"
verifier '[ "$(passages)" -eq 2 ] && grep -qF "ok      **e2e**" "$T/r4.md"' "e2e rejoué"
echo "5. passage allégé sur une tête qui ne descend pas de la précédente : rejoué"
git -C "$T/r" checkout -q --orphan autre && git -C "$T/r" -c user.name=e -c user.email=e@e.test commit -q --allow-empty -m b
MECA_ALLEGE=1 meca >"$T/r5.md"
verifier '[ "$(passages)" -eq 3 ] && ! grep -qF "repris" "$T/r5.md"' "e2e rejoué"

# ---------------------------------------------------------------- forme ciblée
# Dépôt du back en miniature : la commande complète compte ses passages dans complet ; la forme ciblée copie sa liste
# ($CIBLE) et compte les siens dans cible. La suite complète rougit tant que $T/suite-rouge existe, en nommant un
# test rouge comme pytest ; la forme ciblée rougit tant que $T/cible-rouge existe.
R=$T/b
gb() { git -C "$R" -c user.name=e -c user.email=e@e.test "$@"; }
mkdir -p "$R/app" "$R/tests"
git init -q "$R"
echo 'X = 1' >"$R/app/a.py"; echo 'import app.a' >"$R/tests/test_a.py"; echo 'pass' >"$R/tests/test_b.py"
gb add -A && gb commit -qm base
DEPART=$(gb rev-parse HEAD)
cat >"$T/liste-b.txt" <<EOF
lint | true
tests long | echo complet >>$T/complet; if [ -f $T/suite-rouge ]; then echo 'FAILED tests/test_b.py::test_x - assert 1 == 2'; exit 1; fi
tests-cible cible-de=tests | cp "\$CIBLE" $T/vue; echo "\$DEPUIS" >$T/depuis; echo cible >>$T/cible; if [ -f $T/cible-rouge ]; then echo 'FAILED tests/test_b.py::test_x - encore'; exit 1; fi
EOF
mb() { MECA_DISQUE_MIO=1 MECA_TMP="$T/tmp" bash "$M" back "$R" origin/x "$T/jb$1" "$T/liste-b.txt"; }
compte() { cat "$T/$1" 2>/dev/null | wc -l; }
remise() { rm -f "$T/complet" "$T/cible" "$T/vue" "$T/depuis" "$T/suite-rouge" "$T/cible-rouge"; }

echo "6. reprise, premier passage : forme ciblée sur les tests touchés depuis la tête d'avant"
echo 'import app.a  # modifié' >"$R/tests/test_a.py"; gb commit -qam "test_a"
MECA_REPRISE=$DEPART mb 6 >"$T/r6.md"; rc=$?
verifier '[ $rc -eq 0 ] && [ "$(compte complet)" -eq 0 ] && [ "$(compte cible)" -eq 1 ] && [ "$(cat "$T/vue")" = tests/test_a.py ]' \
  "suite complète non jouée, forme ciblée jouée sur tests/test_a.py"
verifier '[ "$(cat "$T/depuis")" = "$DEPART" ] && grep -qF "ciblée : 1 fichier(s), 0 test(s) rouge(s)" "$T/r6.md"' "\$DEPUIS posé, rapport : ciblée, 1 fichier"
verifier 'grep -q "^Commandes longues : tests ciblée : 1 fichiers, 0 tests rouges$" "$T/r6.md" && grep -q "CI de fin de reprise" "$T/r6.md"' \
  "ligne « Commandes longues » pour le lanceur, rappel de la CI de fin de reprise"
verifier '[ "$(cut -f1-3 "$T/jb6/etat.tsv" | head -n 1 | tr "\t" " ")" = "lint ok $(gb rev-parse HEAD)" ] && [ "$(awk -F"\t" "\$1 == \"tests\" {print \$4}" "$T/jb6/etat.tsv")" = ciblee ]' \
  "etat.tsv : trois premières colonnes inchangées, forme ajoutée en fin de ligne"

echo "7. reprise, aucun test touché : rien à jouer"
remise; H=$(gb rev-parse HEAD); echo doc >"$R/LISEZMOI"; gb add -A; gb commit -qm doc
MECA_REPRISE=$H mb 7 >"$T/r7.md"; rc=$?
verifier '[ $rc -eq 0 ] && [ "$(compte complet)" -eq 0 ] && [ "$(compte cible)" -eq 0 ] && grep -qF "rien à jouer **tests**" "$T/r7.md" && grep -q VERT "$T/r7.md"' \
  "rien n'est lancé, état vert, ligne « rien à jouer »"

echo "8. hors reprise : suite complète rouge, puis forme ciblée sur le rouge et les tests touchés"
remise; touch "$T/suite-rouge"
mb 8 >"$T/r8a.md"; rc=$?
verifier '[ $rc -eq 1 ] && [ "$(compte complet)" -eq 1 ] && [ "$(compte cible)" -eq 0 ]' "premier passage d'un lot : suite complète, rouge"
H1=$(gb rev-parse HEAD); echo 'X = 2' >"$R/app/a.py"; gb commit -qam correction
MECA_ALLEGE=1 mb 8 >"$T/r8b.md"; rc=$?
verifier '[ $rc -eq 0 ] && [ "$(compte complet)" -eq 1 ] && [ "$(compte cible)" -eq 1 ]' "après la correction : forme ciblée seulement, verte"
verifier '[ "$(sort "$T/vue" | tr "\n" " ")" = "tests/test_a.py tests/test_b.py::test_x " ] && [ "$(cat "$T/depuis")" = "$H1" ]' \
  "sélection : test rouge du journal + test qui importe le module corrigé, depuis la tête du passage rouge"
verifier 'grep -q "^Verdict : \*\*VERT\*\*" "$T/r8b.md" && grep -q "vert dans sa forme ciblée seulement" "$T/r8b.md" && grep -q "CI de fin de lot" "$T/r8b.md"' \
  "vert, et le rapport dit en clair que la suite complète verte n'est vue que par la CI"
verifier '[ "$(awk -F"\t" "\$1 == \"tests\" {print \$5}" "$T/jb8/etat.tsv")" = "$H1" ]' "etat.tsv garde la tête du dernier passage complet"
MECA_ALLEGE=1 mb 8 >"$T/r8c.md"
verifier '[ "$(compte cible)" -eq 1 ] && grep -qF "repris  **tests**" "$T/r8c.md" && grep -q "forme ciblée (passage précédent)" "$T/r8c.md"' \
  "passage suivant : reprise verte, l'avertissement reste"

echo "9. reprise : rouge en forme ciblée, puis ciblée de nouveau sur ses rouges"
remise; touch "$T/cible-rouge"; H=$(gb rev-parse HEAD)
echo 'import app.a  # encore' >"$R/tests/test_a.py"; gb commit -qam test_a2
MECA_REPRISE=$H mb 9 >"$T/r9a.md"; rc=$?
verifier '[ $rc -eq 1 ] && [ "$(compte complet)" -eq 0 ] && [ "$(compte cible)" -eq 1 ]' "forme ciblée rouge"
rm "$T/cible-rouge"; H2=$(gb rev-parse HEAD); echo doc2 >"$R/LISEZMOI"; gb commit -qam doc2
MECA_REPRISE=$H MECA_ALLEGE=1 mb 9 >"$T/r9b.md"; rc=$?
verifier '[ $rc -eq 0 ] && [ "$(compte complet)" -eq 0 ] && [ "$(compte cible)" -eq 2 ] && [ "$(cat "$T/vue")" = "tests/test_b.py::test_x" ] && [ "$(cat "$T/depuis")" = "$H2" ]' \
  "rejouée en forme ciblée sur le seul test rouge (rien de touché depuis), jamais en entier"

echo "10. repli sur la commande complète : sélection trop large, fichier de configuration modifié"
remise; H=$(gb rev-parse HEAD)
echo 'import app.a  # 3' >"$R/tests/test_a.py"; echo 'pass  # 3' >"$R/tests/test_b.py"; gb commit -qam deux
MECA_CIBLE_MAX=1 MECA_REPRISE=$H mb 10 >"$T/r10a.md"
verifier '[ "$(compte complet)" -eq 1 ] && [ "$(compte cible)" -eq 0 ] && grep -q "complète : repli, .*MECA_CIBLE_MAX=1" "$T/r10a.md"' \
  "plus de MECA_CIBLE_MAX fichiers : commande complète, repli dit au rapport"
H=$(gb rev-parse HEAD); echo '# conf' >"$R/tests/conftest.py"; gb add -A; gb commit -qm conftest
MECA_REPRISE=$H mb 10 >"$T/r10b.md"
verifier '[ "$(compte complet)" -eq 2 ] && grep -q "repli, fichier de configuration des tests modifié : tests/conftest.py" "$T/r10b.md" && grep -q "tests complète (repli" "$T/r10b.md"' \
  "conftest.py modifié : commande complète, repli dit au rapport"

echo "11. retour arrière : MECA_CIBLE=0, en reprise et après un rouge"
remise; touch "$T/suite-rouge"
MECA_CIBLE=0 MECA_REPRISE=$DEPART mb 11 >"$T/r11a.md"
rm "$T/suite-rouge"
MECA_CIBLE=0 MECA_REPRISE=$DEPART MECA_ALLEGE=1 mb 11 >"$T/r11b.md"
verifier '[ "$(compte complet)" -eq 2 ] && [ "$(compte cible)" -eq 0 ] && ! grep -q "ciblée" "$T/r11a.md" "$T/r11b.md"' \
  "suite complète aux deux passages, comme avant"
echo
[ "$ECHECS" -eq 0 ] && echo "TOUT PASSE" || echo "$ECHECS ÉCHEC(S)"
[ "$ECHECS" -eq 0 ]
