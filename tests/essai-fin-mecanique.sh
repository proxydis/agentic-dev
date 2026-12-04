#!/usr/bin/env bash
# Essai du passage allégé de fin-mecanique.sh (MECA_ALLEGE=1) et de la forme ciblée des commandes longues (reprise,
# rouge puis ciblé, sélection vide, repli hors reprise, sélection réduite en reprise, rouges d'abord,
# MECA_REPRISE_COMPLETE=1, MECA_CIBLE=0), sortie2=attente, si-diff=, la commande rejeu de la liste du back et
# port=E2E_PORT (port des e2e tenu : orphelin du lot arrêté, étranger jamais), sans réseau : des dépôts git locaux, des
# listes de commandes qui comptent leurs passages.   bash tests/essai-fin-mecanique.sh      (sortie 0 = tout passe)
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
# ($CIBLE) dans vue, l'ajoute à vues (une liste par lancement, séparées par « == ») et compte ses lancements dans
# cible. La suite complète rougit tant que $T/suite-rouge existe, en nommant un test rouge comme pytest ; la forme
# ciblée rougit tant que $T/cible-rouge existe et que sa liste contient le test rouge test_x, ou tant que
# $T/cible-rouge-tout existe.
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
tests-cible cible-de=tests | cp "\$CIBLE" $T/vue; { cat "\$CIBLE"; echo ==; } >>$T/vues; echo "\$DEPUIS" >$T/depuis; echo cible >>$T/cible; if [ -f $T/cible-rouge-tout ] || { [ -f $T/cible-rouge ] && grep -q test_x "\$CIBLE"; }; then echo 'FAILED tests/test_b.py::test_x - encore'; exit 1; fi
EOF
mb() { MECA_DISQUE_MIO=1 MECA_TMP="$T/tmp" bash "$M" back "$R" origin/x "$T/jb$1" "$T/liste-b.txt"; }
compte() { cat "$T/$1" 2>/dev/null | wc -l; }
remise() { rm -f "$T/complet" "$T/cible" "$T/vue" "$T/vues" "$T/depuis" "$T/suite-rouge" "$T/cible-rouge" "$T/cible-rouge-tout"; }
vues() { tr '\n' ' ' <"$T/vues" 2>/dev/null; }  # listes jouées, dans l'ordre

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
verifier '[ $rc -eq 0 ] && [ "$(compte complet)" -eq 1 ] && [ "$(compte cible)" -eq 2 ]' "après la correction : forme ciblée seulement (deux lancements), verte"
verifier '[ "$(sort "$T/jb8/tests-cible.txt" | tr "\n" " ")" = "tests/test_a.py tests/test_b.py::test_x " ] && [ "$(cat "$T/depuis")" = "$H1" ]' \
  "sélection : test rouge du journal + test qui importe le module corrigé, depuis la tête du passage rouge"
verifier '[ "$(vues)" = "tests/test_b.py::test_x == tests/test_a.py == " ] && grep -qF "rouges rejoués seuls d'"'"'abord : 1 verts" "$T/r8b.md"' \
  "rouges d'abord : le rouge seul, vert, puis le reste de la sélection (sans le rouge)"
verifier 'grep -q "^Verdict : \*\*VERT\*\*" "$T/r8b.md" && grep -q "vert dans sa forme ciblée seulement" "$T/r8b.md" && grep -q "CI de fin de lot" "$T/r8b.md"' \
  "vert, et le rapport dit en clair que la suite complète verte n'est vue que par la CI"
verifier '[ "$(awk -F"\t" "\$1 == \"tests\" {print \$5}" "$T/jb8/etat.tsv")" = "$H1" ]' "etat.tsv garde la tête du dernier passage complet"
MECA_ALLEGE=1 mb 8 >"$T/r8c.md"
verifier '[ "$(compte cible)" -eq 2 ] && grep -qF "repris  **tests**" "$T/r8c.md" && grep -q "forme ciblée (passage précédent)" "$T/r8c.md"' \
  "passage suivant : reprise verte, l'avertissement reste"

echo "9. reprise : rouge en forme ciblée, puis ciblée de nouveau sur ses rouges"
remise; touch "$T/cible-rouge-tout"; H=$(gb rev-parse HEAD)
echo 'import app.a  # encore' >"$R/tests/test_a.py"; gb commit -qam test_a2
MECA_REPRISE=$H mb 9 >"$T/r9a.md"; rc=$?
verifier '[ $rc -eq 1 ] && [ "$(compte complet)" -eq 0 ] && [ "$(compte cible)" -eq 1 ]' "forme ciblée rouge"
rm "$T/cible-rouge-tout"; H2=$(gb rev-parse HEAD); echo doc2 >"$R/LISEZMOI"; gb commit -qam doc2
MECA_REPRISE=$H MECA_ALLEGE=1 mb 9 >"$T/r9b.md"; rc=$?
verifier '[ $rc -eq 0 ] && [ "$(compte complet)" -eq 0 ] && [ "$(compte cible)" -eq 2 ] && [ "$(cat "$T/vue")" = "tests/test_b.py::test_x" ] && [ "$(cat "$T/depuis")" = "$H2" ]' \
  "rejouée en forme ciblée sur le seul test rouge (rien de touché depuis), jamais en entier"

echo "10. reprise trop large : sélection réduite, jamais la suite complète ; MECA_REPRISE_COMPLETE=1 ; configuration"
remise; H=$(gb rev-parse HEAD)
# test_b modifié (étage 0, 1 fichier) ; app/a.py modifié, importé par test_a (profondeur 1) : 2 fichiers > 1
echo 'X = 3' >"$R/app/a.py"; echo 'pass  # 3' >"$R/tests/test_b.py"; gb commit -qam deux
MECA_CIBLE_MAX=1 MECA_REPRISE=$H mb 10 >"$T/r10a.md"; rc=$?
verifier '[ $rc -eq 0 ] && [ "$(compte complet)" -eq 0 ] && [ "$(compte cible)" -eq 1 ] && [ "$(cat "$T/vue")" = tests/test_b.py ]' \
  "plus de MECA_CIBLE_MAX fichiers en reprise : suite complète non jouée, sélection réduite au test modifié"
verifier 'grep -qF "ciblée réduite : 1 fichiers (tests modifiés, aucun importeur ; profondeur 1 non prise (1 fichiers de plus, ne tient pas en entier) ; fermeture complète : 2 fichiers, laissée à la CI)" "$T/r10a.md" && grep -q "^Commandes longues : tests ciblée réduite : 1 fichiers (" "$T/r10a.md" && ! grep -q repli "$T/r10a.md"' \
  "rapport et ligne du log de chaîne : « ciblée réduite », profondeur, fermeture laissée à la CI ; pas de repli"
MECA_REPRISE_COMPLETE=1 MECA_CIBLE_MAX=1 MECA_REPRISE=$H mb 10 >"$T/r10b.md"
verifier '[ "$(compte complet)" -eq 1 ] && [ "$(compte cible)" -eq 1 ] && grep -q "complète : repli, .*MECA_CIBLE_MAX" "$T/r10b.md"' \
  "MECA_REPRISE_COMPLETE=1 : l'ancien repli sur la commande complète en reprise"
H=$(gb rev-parse HEAD); echo '# conf' >"$R/tests/conftest.py"; echo 'import app.a  # 4' >"$R/tests/test_a.py"; gb add -A; gb commit -qm conftest
MECA_REPRISE=$H mb 10 >"$T/r10c.md"; rc=$?
verifier '[ $rc -eq 0 ] && [ "$(compte complet)" -eq 1 ] && [ "$(compte cible)" -eq 2 ] && [ "$(cat "$T/vue")" = tests/test_a.py ]' \
  "conftest.py modifié en reprise : pas de suite complète, même sélection"
verifier '[ "$(sed -n 3p "$T/r10c.md")" = "**Attention** : configuration des tests modifiée : la suite complète est laissée à la CI (\`tests\`, reprise : \`tests/conftest.py\`)." ] && grep -q "^Commandes longues : tests ciblée : 1 fichiers, 0 tests rouges, configuration des tests modifiée" "$T/r10c.md"' \
  "avertissement en tête du rapport (avant le verdict) et dans la ligne du log de chaîne"
remise; touch "$T/suite-rouge"; mb 10h >/dev/null
rm "$T/suite-rouge"; echo '# conf 2' >"$R/tests/conftest.py"; gb commit -qam conftest2
MECA_ALLEGE=1 mb 10h >"$T/r10d.md"
verifier '[ "$(compte complet)" -eq 2 ] && [ "$(compte cible)" -eq 0 ] && grep -q "repli, fichier de configuration des tests modifié : tests/conftest.py" "$T/r10d.md" && grep -q "tests complète (repli" "$T/r10d.md"' \
  "hors reprise, rien ne change : conftest.py modifié après un rouge, repli sur la commande complète"

echo "11. retour arrière : MECA_CIBLE=0, en reprise et après un rouge"
remise; touch "$T/suite-rouge"
MECA_CIBLE=0 MECA_REPRISE=$DEPART mb 11 >"$T/r11a.md"
rm "$T/suite-rouge"
MECA_CIBLE=0 MECA_REPRISE=$DEPART MECA_ALLEGE=1 mb 11 >"$T/r11b.md"
verifier '[ "$(compte complet)" -eq 2 ] && [ "$(compte cible)" -eq 0 ] && ! grep -q "ciblée" "$T/r11a.md" "$T/r11b.md"' \
  "suite complète aux deux passages, comme avant"
echo "12. rouges d'abord : un rouge qui reste arrête la commande, le reste de la sélection n'est pas joué"
remise; touch "$T/cible-rouge"; H=$(gb rev-parse HEAD)
echo 'import app.a  # 5' >"$R/tests/test_a.py"; gb commit -qam test_a5
MECA_REPRISE=$H mb 12 >"$T/r12a.md"   # premier passage de la reprise : ciblée sur test_a, verte (pas de test_x)
echo 'FAILED tests/test_b.py::test_x - assert' >"$T/jb12/tests.log"; sed -i 's/\tok\t/\trouge\t/' "$T/jb12/etat.tsv"
echo 'import app.a  # 6' >"$R/tests/test_a.py"; gb commit -qam test_a6
MECA_REPRISE=$H MECA_ALLEGE=1 mb 12 >"$T/r12b.md"; rc=$?
verifier '[ $rc -eq 1 ] && [ "$(compte cible)" -eq 2 ] && [ "$(cat "$T/vue")" = tests/test_b.py::test_x ] && [ "$(compte complet)" -eq 0 ]' \
  "le rouge seul est rejoué, rouge encore : test_a (touché) n'est pas joué"
verifier 'grep -qF "rouges rejoués seuls : 1 encore rouges sur 1, le reste de la sélection n'"'"'a pas été joué" "$T/r12b.md" && grep -q "^Commandes longues : .*rouges rejoués seuls : 1 encore rouges sur 1" "$T/r12b.md" && grep -qF "FAILED tests/test_b.py::test_x" "$T/jb12/tests.log"' \
  "rapport et log de chaîne le disent ; le journal garde le rouge pour le passage suivant"
rm "$T/cible-rouge"; echo 'import app.a  # 7' >"$R/tests/test_a.py"; gb commit -qam test_a7
MECA_REPRISE=$H MECA_ALLEGE=1 mb 12 >"$T/r12c.md"; rc=$?
verifier '[ $rc -eq 0 ] && [ "$(compte cible)" -eq 4 ] && [ "$(tail -n 4 "$T/vues" | tr "\n" " ")" = "tests/test_b.py::test_x == tests/test_a.py == " ]' \
  "rouge corrigé : rejoué seul, vert, puis le reste (test_a)"

echo "13. reprise, journal rouge sans test lisible : repli complet (on ne sait pas ce qui est rouge)"
echo 'Timeout' >"$T/jb12/tests.log"; sed -i 's/\tok\t/\trouge\t/' "$T/jb12/etat.tsv"
MECA_REPRISE=$H MECA_ALLEGE=1 mb 12 >"$T/r13.md"
verifier '[ "$(compte complet)" -eq 1 ] && grep -q "complète : repli, aucun test rouge lisible" "$T/r13.md"' "suite complète, motif au rapport"

# ---------------------------------------------------------------- preuves en réel : sortie2=attente
echo "14. sortie2=attente : non jouée, commande apres= sautée, sortie 3 ; sortie2=non-joue inchangée"
cat >"$T/liste-r.txt" <<EOF
deploiement sortie2=attente | echo "attendre-commit : sortie 2, motif prealable/commit : https://preprod ne sert pas abc1234"; echo "suite"; exit 2
reel apres=deploiement sortie2=attente | echo joue >>$T/reel-joue
audit sortie2=non-joue | exit 2
EOF
mr() { MECA_DISQUE_MIO=1 MECA_TMP="$T/tmp" MECA_TITRE="Preuves en réel" bash "$M" back "$T/r" origin/x "$T/jr$1" "$T/liste-r.txt"; }
mr 1 >"$T/rr1.md"; rc=$?
verifier '[ $rc -eq 3 ] && [ ! -e "$T/reel-joue" ]' "sortie 3 du moteur ; la commande qui en dépend n'est pas jouée"
verifier 'grep -qF "NON JOUÉ **deploiement**" "$T/rr1.md" && grep -qF "motif : attendre-commit : sortie 2, motif prealable/commit : https://preprod ne sert pas abc1234)" "$T/rr1.md"' \
  "rapport : non jouée, motif lu en première ligne du journal"
verifier 'grep -qF "sautée  **reel** : dépend de \`deploiement\`, qui n'"'"'a pas pu tourner : non jouée" "$T/rr1.md"' "apres= : sautée, comptée non jouée"
verifier 'grep -qF "Verdict : **NON JOUÉ**, 2 commande(s) sur 3 n'"'"'ont pas pu tourner : deploiement reel (ni vert ni rouge)." "$T/rr1.md" && grep -qF "Motif (deploiement) : attendre-commit" "$T/rr1.md"' \
  "verdict NON JOUÉ, ligne du motif ; sortie2=non-joue (audit) toujours comptée verte"
verifier 'grep -q "^## Preuves en réel : back, tête" "$T/rr1.md" && grep -qF "non joué **audit**" "$T/rr1.md" && grep -q "^deploiement	non-joue	" "$T/jr1/etat.tsv"' \
  "titre MECA_TITRE ; état non-joue dans etat.tsv"
echo "15. attente et rouge : sortie 1 ; motif écrit en dernière ligne (front) ; apres= sur deux commandes"
cat >"$T/liste-r.txt" <<EOF
servi sortie2=attente | echo "front : lecture 1, sert 1111111"; echo "front : lecture 2, sert 1111111"; echo "motif : prealable/commit : front front-x.example : sert 1111111, attendu 2222222"; exit 2
back-servi sortie2=attente | true
reel-front apres=back-servi,servi sortie2=attente | echo joue >>$T/reel-joue
lint | exit 1
EOF
mr 2 >"$T/rr2.md"; rc=$?
verifier '[ $rc -eq 1 ] && grep -qF "Verdict : **ROUGE**, 1 commande(s) sur 4 : lint." "$T/rr2.md"' "un rouge l'emporte sur le non joué : sortie 1"
verifier 'grep -qF "motif : motif : prealable/commit : front front-x.example : sert 1111111, attendu 2222222)" "$T/rr2.md"' \
  "première ligne sans motif : dernière ligne qui en nomme un"
verifier '[ ! -e "$T/reel-joue" ] && grep -qF "sautée  **reel-front** : dépend de \`servi\`" "$T/rr2.md"' "apres=a,b : sautée dès que l'une n'est pas verte"
cat >"$T/liste-r.txt" <<EOF
deploiement sortie2=attente | true
reel apres=deploiement sortie2=attente | echo joue >>$T/reel-joue
EOF
mr 3 >"$T/rr3.md"; rc=$?
verifier '[ $rc -eq 0 ] && [ -s "$T/reel-joue" ] && grep -qF "Verdict : **VERT** (2 commandes)" "$T/rr3.md"' "tout passe : sortie 0, la dépendante est jouée"

# ---------------------------------------------------------------- si-diff= (règle « scénario de rejeu »)
# Dépôt miniature avec une base origin/rel : la commande `rejeu` compte ses lancements dans rejeu-joue.
S=$T/s
gs() { git -C "$S" -c user.name=e -c user.email=e@e.test "$@"; }
mkdir -p "$S/app/ingestion" "$S/app/sources" "$S/app/autre" "$S/tests/rejeu"
git init -q "$S"
echo 'X = 1' >"$S/app/autre/x.py"; echo 'I = 1' >"$S/app/ingestion/flux.py"
gs add -A && gs commit -qm base && gs update-ref refs/remotes/origin/rel HEAD
ecrit() { echo "$2" >>"$S/$1"; gs add -A && gs commit -qm "$1"; }  # <fichier> <ligne> : un commit
cat >"$T/liste-s.txt" <<EOF
lint | true
rejeu long si-diff=app/ingestion/flux.py,app/sources/source_*.py | echo joue >>$T/rejeu-joue
EOF
ms() { MECA_DISQUE_MIO=1 MECA_TMP="$T/tmp" bash "$M" back "$S" "${BASE_S:-origin/rel}" "$T/js$1" "$T/liste-s.txt"; }
joues() { { wc -l <"$T/rejeu-joue"; } 2>/dev/null || echo 0; }

echo "16. si-diff : sauté (sans objet), joué, passage allégé, reprise, diff illisible"
ecrit app/autre/x.py 'X = 2'
ms 1 >"$T/s1.md"; rc=$?
verifier '[ $rc -eq 0 ] && [ "$(joues)" -eq 0 ] && grep -qF "sans objet **rejeu** : aucun fichier du diff \`origin/rel...HEAD\` ne répond à" "$T/s1.md" && grep -qF "Verdict : **VERT** (2 commandes" "$T/s1.md"' \
  "diff du lot hors des chemins : rien n'est lancé, compte verte"
verifier 'grep -q "^Commandes longues : rejeu sans objet$" "$T/s1.md" && grep -q "^rejeu	ok	[0-9a-f]*	sans-objet	" "$T/js1/etat.tsv"' \
  "ligne des commandes longues et etat.tsv (forme sans-objet)"
mkdir -p "$S/app/ingestion" "$S/app/sources"; ecrit app/sources/source_a.py 'A = 1'
ms 2 >"$T/s2.md"
verifier '[ "$(joues)" -eq 1 ] && grep -qF "ok      **rejeu** (" "$T/s2.md" && grep -qF "jouée : le diff \`origin/rel...HEAD\` touche \`app/sources/source_a.py\`" "$T/s2.md"' \
  "diff qui touche source_*.py (motif) : jouée, le fichier qui déclenche est nommé"
MECA_ALLEGE=1 ms 1 >"$T/s3.md"
verifier '[ "$(joues)" -eq 2 ] && ! grep -qF "repris  **rejeu**" "$T/s3.md"' "allégé après un passage « sans objet » : jouée, jamais reprise"
ecrit app/autre/x.py 'X = 3'
MECA_ALLEGE=1 ms 2 >"$T/s4.md"
verifier '[ "$(joues)" -eq 2 ] && grep -qF "repris  **rejeu**" "$T/s4.md" && grep -qF "la correction ne touche pas \`app/ingestion" "$T/s4.md" && ! grep -q "repris.*CI de fin de lot" "$T/s4.md"' \
  "allégé, correction hors des chemins : verte reprise, pas rejouée (sans promettre la CI)"
ecrit app/ingestion/flux.py 'I = 2'
MECA_ALLEGE=1 ms 2 >"$T/s5.md"
verifier '[ "$(joues)" -eq 3 ] && ! grep -qF "repris  **rejeu**" "$T/s5.md"' "allégé, correction qui touche flux.py : rejouée"
DEPART_S=$(gs rev-parse HEAD); ecrit app/autre/x.py 'X = 4'
MECA_REPRISE=$DEPART_S ms 6 >"$T/s6.md"
verifier '[ "$(joues)" -eq 3 ] && grep -qF "sans objet **rejeu** : aucun fichier du diff \`$DEPART_S..HEAD\`" "$T/s6.md"' \
  "reprise : diff de la reprise seul (hors des chemins), sans objet même si le lot les touche"
ecrit app/ingestion/flux.py 'I = 3'
MECA_REPRISE=$DEPART_S ms 7 >"$T/s7.md"
verifier '[ "$(joues)" -eq 4 ] && grep -qF "touche \`app/ingestion/flux.py\`" "$T/s7.md"' "reprise qui touche flux.py : jouée"
BASE_S=origin/inconnue ms 8 >"$T/s8.md"
verifier '[ "$(joues)" -eq 5 ] && grep -qF "jouée par prudence : diff \`origin/inconnue...HEAD\` illisible" "$T/s8.md"' "diff illisible : jouée par prudence"

echo "17. commande rejeu de fin-mecanique-back.txt : banc absent non joué, pytest vert, sortie 2 de pytest rouge, sans objet"
grep '^rejeu ' "$(dirname "$ICI")/fin-mecanique-back.txt" >"$T/liste-rejeu.txt"
mkdir -p "$S/.venv/bin"
cat >"$S/.venv/bin/pytest" <<EOF
#!/usr/bin/env bash
echo "\$*" >$T/pytest-args; echo "\$REJEU_RAPPORT" >$T/pytest-rapport
exit \${PYTEST_RC:-0}
EOF
chmod +x "$S/.venv/bin/pytest"
mrj() { MECA_DISQUE_MIO=1 MECA_TMP="$T/tmp" bash "$M" back "$S" origin/rel "$T/jrj$1" "$T/liste-rejeu.txt"; }
verifier '[ "$(wc -l <"$T/liste-rejeu.txt")" -eq 1 ] && grep -q "^rejeu long sortie2=non-joue si-diff=" "$T/liste-rejeu.txt"' "une ligne rejeu, long, sortie2=non-joue, si-diff"
mrj 1 >"$T/rj1.md"; rc=$?
verifier '[ $rc -eq 0 ] && [ ! -e "$T/pytest-args" ] && grep -qF "non joué **rejeu** (" "$T/rj1.md" && grep -qF "motif : motif : banc de rejeu absent du dépôt (tests/rejeu/test_rejeu.py) : lot tiré avant son arrivée" "$T/rj1.md"' \
  "banc absent (lot tiré avant son arrivée) : non joué avec son motif, jamais rouge"
echo 'def test_x(): pass' >"$S/tests/rejeu/test_rejeu.py"
mrj 2 >"$T/rj2.md"; rc=$?
verifier '[ $rc -eq 0 ] && grep -q -- "-m rejeu -n 2 .*tests/rejeu/test_rejeu.py" "$T/pytest-args" && [ "$(cat "$T/pytest-rapport")" = "$T/jrj2/rejeu" ] && grep -qF "ok      **rejeu**" "$T/rj2.md"' \
  "banc présent : pytest -m rejeu -n 2 sur le banc de rejeu, rapport dans \$J/rejeu"
PYTEST_RC=2 mrj 3 >"$T/rj3.md"; rc=$?
verifier '[ $rc -eq 1 ] && grep -qF "ROUGE   **rejeu** (" "$T/rj3.md"' "sortie 2 de pytest (collecte, interruption) : rouge, pas « non joué »"
PYTEST_RC=1 mrj 4 >"$T/rj4.md"; rc=$?
verifier '[ $rc -eq 1 ] && grep -qF "ROUGE   **rejeu** (" "$T/rj4.md"' "cas rouge : rouge"
rm -f "$T/pytest-args"
MECA_REPRISE=$(gs rev-parse HEAD) mrj 5 >"$T/rj5.md"; rc=$?
verifier '[ $rc -eq 0 ] && [ ! -e "$T/pytest-args" ] && grep -qF "sans objet **rejeu**" "$T/rj5.md"' "reprise sans fichier surveillé touché : sans objet, pytest pas lancé"

# ---------------------------------------------------------------- port des e2e tenu
# Un faux serveur d'e2e (serveur-e2e : script lancé par son shebang, il porte ce nom) écoute sur un port libre tiré au
# hasard (jamais 3123-3125, ceux des lots réels de la machine). Orphelin du lot : lancé dans un sous-shell qui meurt
# aussitôt, il est repris par systemd --user, hors de l'unité de l'essai. Étranger : enfant vivant de l'essai, ou
# orphelin d'une autre unité (scope systemd-run).
echo "18. port=E2E_PORT : orphelin du lot arrêté (TERM, puis KILL), étrangers jamais arrêtés : non joué, jamais rouge"
mkdir -p "$T/bin"
cat >"$T/bin/serveur-e2e" <<'FIN'
#!/usr/bin/python3
import os, signal, socket, sys, time
if len(sys.argv) > 3:
    signal.signal(signal.SIGTERM, signal.SIG_IGN)  # serveur qui ne meurt qu'au KILL
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", int(sys.argv[1])))
s.listen()
open(sys.argv[2], "w").write(str(os.getpid()))
time.sleep(float(os.environ.get("DUREE", "120")))
FIN
chmod +x "$T/bin/serveur-e2e"
PORT=$(python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
SERVEURS=()
trap 'for p in "${SERVEURS[@]}"; do kill -9 "$p" 2>/dev/null; done; rm -rf "$T"' EXIT
ecoute() { local n=0; until ss -Hltn "sport = :$PORT" | grep -q .; do sleep 0.1; n=$((n + 1)); [ $n -lt 50 ] || return 1; done; }
servi_par() { SERVEURS+=("$(cat "$T/ns.pid")"); cat "$T/ns.pid"; }
vivant() { kill -0 "$1" 2>/dev/null; }
joues_port() { wc -l <"$T/port-joue"; }
cat >"$T/liste-port.txt" <<FIN
e2e long port=E2E_PORT | echo joue >>$T/port-joue
suite apres=e2e | echo suite >>$T/port-joue
FIN
mp() { MECA_DISQUE_MIO=1 MECA_TMP="$T/tmp" E2E_PORT=$PORT MECA_PORT_ESSAIS=${ESSAIS:-1} MECA_PORT_PAS_S=${PAS:-1} \
         bash "$M" front "$T/r" origin/x "$T/jp$1" "$T/liste-port.txt" 2>"$T/p$1.err"; }
lance_orphelin() { rm -f "$T/ns.pid"; ( "$@" & ); ecoute; until [ -s "$T/ns.pid" ]; do sleep 0.1; done; P=$(servi_par); }

lance_orphelin "$T/bin/serveur-e2e" "$PORT" "$T/ns.pid"
verifier '[ "$(ps -o ppid= -p "$P" | tr -d " ")" != "$$" ]' "orphelin : repris hors de l'essai (parent $(ps -o ppid= -p "$P" | tr -d " "))"
: >"$T/port-joue"; mp 1 >"$T/p1.md"; rc=$?
verifier '[ $rc -eq 0 ] && ! vivant "$P" && [ "$(joues_port)" -eq 2 ] && grep -qF "ok      **e2e**" "$T/p1.md"' "orphelin du lot arrêté, e2e et la suite jouées, vert"
verifier 'grep -qF "**Port libéré** : port $PORT de \`e2e\` tenu par \`serveur-e2e\` (pid $P, unité" "$T/p1.md" && grep -qF "orphelin de l'\''unité du lot (parent disparu) : arrêté (TERM)." "$T/p1.md"' \
  "rapport : port libéré, processus nommé, arrêté au TERM"
lance_orphelin "$T/bin/serveur-e2e" "$PORT" "$T/ns.pid" sourd
: >"$T/port-joue"; MECA_PORT_KILL_S=1 mp 2 >"$T/p2.md"; rc=$?
verifier '[ $rc -eq 0 ] && ! vivant "$P" && [ "$(joues_port)" -eq 2 ] && grep -qF "arrêté (TERM, puis KILL après 1 s)." "$T/p2.md"' \
  "orphelin sourd au TERM : KILL après le délai, commande jouée"
rm -f "$T/ns.pid"; "$T/bin/serveur-e2e" "$PORT" "$T/ns.pid" & P=$!; SERVEURS+=("$P"); ecoute
: >"$T/port-joue"; t=$SECONDS; ESSAIS=2 mp 3 >"$T/p3.md"; rc=$?; duree=$((SECONDS - t))
verifier '[ $rc -eq 3 ] && vivant "$P" && [ ! -s "$T/port-joue" ] && grep -q "Verdict : \*\*NON JOUÉ\*\*" "$T/p3.md" && ! grep -q ROUGE "$T/p3.md"' \
  "serveur de l'unité dont le parent vit : jamais arrêté, e2e non jouée, sortie 3, aucun rouge"
verifier 'grep -qF "NON JOUÉ **e2e** (" "$T/p3.md" && grep -qF "port $PORT tenu par \`serveur-e2e\` (pid $P, unité" "$T/p3.md" && grep -qF "(3 essais, 1 s d'\''écart)" "$T/p3.md" && grep -qF "sautée  **suite** : dépend de \`e2e\`, qui n'\''a pas pu tourner" "$T/p3.md"' \
  "motif au rapport (processus, essais), commande dépendante sautée non jouée"
verifier '[ "$(grep -c "nouvel essai dans 1 s" "$T/p3.err")" -eq 2 ] && [ $duree -ge 2 ] && grep -q "^e2e	non-joue	" "$T/jp3/etat.tsv"' \
  "deux nouveaux essais à 1 s d'écart avant de rendre non joué ($duree s), état non-joue noté"
MECA_ALLEGE=1 ESSAIS=0 mp 3 >"$T/p3b.md"; rc=$?
verifier '[ $rc -eq 3 ] && ! grep -qF "repris  **e2e**" "$T/p3b.md"' "passage allégé : une e2e non jouée n'est pas reprise comme verte"
kill "$P" 2>/dev/null; wait "$P" 2>/dev/null
rm -f "$T/ns.pid"; DUREE=2 "$T/bin/serveur-e2e" "$PORT" "$T/ns.pid" & SERVEURS+=($!); ecoute
: >"$T/port-joue"; ESSAIS=3 PAS=2 mp 4 >"$T/p4.md"; rc=$?
verifier '[ $rc -eq 0 ] && [ "$(joues_port)" -eq 2 ] && [ "$(grep -c "nouvel essai" "$T/p4.err")" -ge 1 ]' "port rendu pendant l'attente : jouée au nouvel essai"
wait
if systemd-run --user --scope -q true 2>/dev/null; then
  lance_orphelin systemd-run --user --scope -q "$T/bin/serveur-e2e" "$PORT" "$T/ns.pid"
  : >"$T/port-joue"; ESSAIS=0 mp 5 >"$T/p5.md"; rc=$?
  verifier '[ $rc -eq 3 ] && vivant "$P" && [ ! -s "$T/port-joue" ] && grep -qF "unité \`run-" "$T/p5.md"' \
    "orphelin d'une autre unité (scope systemd-run) : jamais arrêté, non joué"
  kill "$P" 2>/dev/null
else
  echo "  (systemd-run --user --scope indisponible : cas de l'orphelin d'une autre unité non joué)"
fi

echo
[ "$ECHECS" -eq 0 ] && echo "TOUT PASSE" || echo "$ECHECS ÉCHEC(S)"
[ "$ECHECS" -eq 0 ]
