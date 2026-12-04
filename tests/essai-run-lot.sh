#!/usr/bin/env bash
# Essai de bout en bout de run-lot.sh, sans réseau ni Claude : deux dépôts git locaux (back, front) avec leurs remotes
# nus, un faux `claude` qui fait ce que chaque étape demande, un faux `gh` qui tient les PR et la CI, un faux `curl`
# pour Trello, un faux lanceur des preuves en réel. Un premier lot à trois voies avec la fin jouée en script (relecture,
# partie mécanique rouge puis verte après une passe de correction), puis sa reprise, sans script, relue sur son seul
# diff, puis deux reprises avec script : commandes longues en forme ciblée, puis MECA_CIBLE=0 (retour arrière), l'étape
# CI face à des runs rouges scénarisés (test instable relancé une fois), les preuves en réel de fin de voie (vertes,
# rouges puis corrigées, non jouées, reportées après la FIN, désactivées, lot sans étape back) et leur rejeu final
# après la CI (vert, rouge, sauté sur CI rouge, reporté puis joué par run-reel.sh --deployer), la garde du scénario de
# rejeu (carte marquée `rejeu` dans etapes.txt), le port des e2e tenu à la fin du front (étranger : non joué, sans
# passe ; orphelin du lot : arrêté), enfin deux lots en même temps (une partie mécanique à la fois sur la machine) et
# une partie mécanique derrière un job de CI de la machine ; enfin l'étape CI relancée : run adopté (en cours, vert,
# rouge), attente prolongée tant que la CI avance.
# Durée : six minutes et demie environ (chaque étape CI du premier lot attend 60 s avant de lire un verdict).
#   bash tests/essai-run-lot.sh      (sortie 0 = tout passe)
#   RUN_LOT_ESSAI=/chemin/run-lot.sh bash tests/essai-run-lot.sh    essaie une copie d'atelier avant de l'installer
#   GARDER_ESSAI=1 bash tests/essai-run-lot.sh    garde le dossier de travail (logs de chaîne, état du faux gh)
set -uo pipefail
ICI=$(cd "$(dirname "$0")" && pwd)
RACINE=$(dirname "$ICI")
T=$(mktemp -d "${TMPDIR:-/tmp}/essai-run-lot-XXXXXX")
if [ -n "${GARDER_ESSAI:-}" ]; then echo "dossier de travail gardé : $T"; else trap 'rm -rf "$T"' EXIT; fi
ECHECS=0
verifier() {  # <condition (code de retour de la commande)> <texte>
  if eval "$1"; then echo "  ok   $2"; else echo "  ÉCHEC $2"; ECHECS=$((ECHECS + 1)); fi
}

# ---------------------------------------------------------------- dépôts, outils, lot
for app in back front; do
  git init -q --bare "$T/remote-$app.git"
  git clone -q "$T/remote-$app.git" "$T/$app" 2>/dev/null
  (cd "$T/$app" && git checkout -q -b develop && echo "# $app" >README.md && git add README.md \
    && git -c user.name=essai -c user.email=essai@example.test commit -qm init \
    && git push -q origin develop && git push -q origin develop:release/1.0.0)
done
mkdir -p "$T/bin" "$T/lot" "$T/lot-r1" "$T/logs" "$T/cycles/1.0.0" "$T/trello"
cp "$ICI/faux-run-lot/claude" "$ICI/faux-run-lot/gh" "$ICI/faux-run-lot/curl" "$T/bin/"
chmod +x "$T/bin/claude" "$T/bin/gh" "$T/bin/curl"
# le lanceur et le script de fin sont copiés : leurs créneaux (slots/) restent dans le dossier de l'essai
cp "${RUN_LOT_ESSAI:-$RACINE/run-lot.sh}" "$T/run-lot.sh"
cp "$RACINE/fin-mecanique.sh" "$T/fin-mecanique.sh"; chmod +x "$T/fin-mecanique.sh"
cp "$RACINE/cible-tests.py" "$RACINE/reel-bilan.py" "$RACINE/run-reel.sh" "$T/"
# ports des e2e de l'essai : trois ports libres consécutifs tirés au hasard, jamais 3123-3125 (lots réels de la machine)
E2E_PORT_BASE=$(python3 -I -c 'import random, socket
while True:
    b, ok = random.randrange(40000, 60000), True
    for p in range(b, b + 3):
        s = socket.socket()
        try:
            s.bind(("127.0.0.1", p))
        except OSError:
            ok = False
        s.close()
    if ok:
        print(b)
        break')
export E2E_PORT_BASE
cp "$RACINE/garde-passe.py" "$T/garde-passe.py"
cat >"$T/run-lot.conf" <<EOF
PATH_LOT="$T/bin:/usr/local/bin:/usr/bin:/bin"
SEUIL_MIO=1
AGENTS_RE='^essai-aucun-agent-'
REGLES_ARBITRAGE="$T/regles.md"
NOM_DEV="Dev"
ATTENTE_ECHEC_S=1
TRELLO_LISTE_WIP=a1a1
TRELLO_LISTE_ATTENTE=b2b2
TRELLO_LISTE_FINIE=c3c3
CYCLES="$T/cycles"
MECA_TMP="$T/meca"
MECA_DISQUE_MIO=1
EOF
echo "1. La sécurité des utilisateurs." >"$T/regles.md"
cat >"$T/lot/lot.conf" <<EOF
VERSION=1.0.0; REL=release/1.0.0; PREFIX=essai-100
REPO_BACK=$T/back
REPO_FRONT=$T/front
LOGS=$T/logs
declare -A CARTE=([1]=k1 [2]=k2 [3]=k3 [4]=k4)
EOF
cat >"$T/lot/etapes.txt" <<'EOF'
P1 PRE back - etude/1.0.0 release/1.0.0
A1 A back 1 feat/1.0.0-lot release/1.0.0
B1 B front 2 feat/1.0.0-lot release/1.0.0
C1 C back 4 feat/1.0.0-lot-vC release/1.0.0
FUSIONC FIN back - feat/1.0.0-lot feat/1.0.0-lot-vC
R3 FIN back 3 feat/1.0.0-lot release/1.0.0
FINB FIN back - feat/1.0.0-lot release/1.0.0
FINF FIN front - feat/1.0.0-lot release/1.0.0
EOF
echo "Étape P1 : mesure, puis écris tes questions." >"$T/lot/step-P1.md"
for s in A1 B1 C1 R3; do echo "Étape $s : ajoute le fichier $s.txt. Base : release/1.0.0." >"$T/lot/step-$s.md"; done
echo "Étape FINB : relis le lot avant la fin." >"$T/lot/step-FINB.md"  # FINF n'a pas de step : partie mécanique seule
for c in 1 2 3 4; do echo "Carte $c : un fichier." >"$T/lot/card-$c.md"; done
echo "# Cadre commun (back)" >"$T/lot/common-back.md"
echo "# Cadre commun (front)" >"$T/lot/common-front.md"
export RUN_LOT_CONFIG="$T/run-lot.conf" GH_ETAT="$T/gh.json" TRELLO_ETAT="$T/trello" TRELLO_API_KEY=k TRELLO_TOKEN=t
# partie mécanique du back : rouge tant que corrige.txt manque (le faux claude le crée en lisant le rapport)
cat >"$T/lot/fin-mecanique-back.txt" <<'EOC'
# liste de l'essai
fichiers long | test -f A1.txt && test -f C1.txt && test -f R3.txt && [ "$W" = 4 ]
correction | test -f corrige.txt || { echo "Pour passer au vert : ajoute le fichier corrige.txt. Base : release/1.0.0."; exit 1; }
suite apres=correction | true
verif sortie2=non-joue | exit 2
EOC
echo 'fichiers | test -f B1.txt' >"$T/lot/fin-mecanique-front.txt"
for k in k1 k2 k3 k4; do echo d4d4 >"$T/trello/$k"; done  # cartes en Not Ready
CHAINE_PRE=$T/logs/essai-100-pre-chain.log
CHAINE=$T/logs/essai-100-impl-chain.log

# ---------------------------------------------------------------- phase PRE
echo "1. phase PRE : questions d'arbitrage, règles du projet dans le cadre"
bash "$T/run-lot.sh" "$T/lot" pre >/dev/null 2>&1
verifier '[ $? -eq 0 ]' "run-lot pre : sortie 0"
verifier 'grep -q "OK étape P1 : rien à pousser" "$CHAINE_PRE"' "étape PRE sans poussée acceptée"
verifier 'grep -q "1. La sécurité des utilisateurs." "$T/logs/essai-100-P1.prompt.md"' "règles d'arbitrage dans le cadre de la passe PRE"
verifier 'grep -q "Dev les" "$T/logs/essai-100-P1.prompt.md"' "nom de l'agent développeur pris dans la config"
verifier '[ -s "$T/lot/questions-arbitrage.md" ] && grep -q "ARBITRAGES EN ATTENTE" "$CHAINE_PRE"' "questions écrites, signalées en fin de PRE"

# ---------------------------------------------------------------- garde des arbitrages
echo "2. impl refusé : arbitrages non tranchés, puis deux voies sur la même branche"
bash "$T/run-lot.sh" "$T/lot" impl >/dev/null 2>&1
verifier '[ $? -ne 0 ]' "run-lot impl refusé"
verifier 'grep -q "ABANDON : questions-arbitrage.md sans" "$CHAINE"' "motif : décisions absentes"
printf '## Décisions de l%sagent\n1. Seuil 5 (règle 1).\n' "'" >"$T/lot/arbitrages.md"
echo "[BLOQUANTE] 2. Faut-il un compte payant ?" >>"$T/lot/questions-arbitrage.md"
bash "$T/run-lot.sh" "$T/lot" impl >/dev/null 2>&1
verifier '[ $? -ne 0 ] && grep -q "question \[BLOQUANTE\] sans" "$CHAINE"' "question bloquante sans réponse de l'humain : refusé"
printf "## Réponses de l'humain\n2. Non.\n" >>"$T/lot/arbitrages.md"
sed -i 's#^C1 C back 4 feat/1.0.0-lot-vC#C1 C back 4 feat/1.0.0-lot#' "$T/lot/etapes.txt"
bash "$T/run-lot.sh" "$T/lot" impl >/dev/null 2>&1
verifier '[ $? -ne 0 ] && grep -q "ABANDON : deux voies sur la même branche" "$CHAINE"' "voies A et C sur la même branche du back : refusé"
sed -i 's#^C1 C back 4 feat/1.0.0-lot #C1 C back 4 feat/1.0.0-lot-vC #' "$T/lot/etapes.txt"

# ---------------------------------------------------------------- lot complet
echo "3. voies A, B et C en parallèle, fusion, fin jouée en script, CI de fin de lot"
bash "$T/run-lot.sh" "$T/lot" impl >/dev/null 2>&1
verifier '[ $? -eq 0 ]' "run-lot impl : sortie 0"
for s in A1 B1 C1 R3 FINB FINB-c1; do
  verifier "grep -q 'OK étape $s : ' \"\$CHAINE\"" "étape $s : passe Claude poussée"
done
verifier 'grep -q "\[voie A\] === étape A1" "$CHAINE" && grep -q "\[voie B\] === étape B1" "$CHAINE" && grep -q "\[voie C\] === étape C1" "$CHAINE"' "A1, B1 et C1 dans leurs voies"
verifier '[ -d "$T/back-wt-essai-100-vC" ]' "voie C sur le dépôt de la voie A : worktree dédié"
verifier 'grep -q "OK FUSIONC : feat/1.0.0-lot-vC fusionnée" "$CHAINE"' "branche de la voie C fusionnée en FIN"
verifier 'grep -q "Au plus 2 workers" "$T/logs/essai-100-A1.prompt.md"' "trois voies : 2 workers de tests ciblés par voie"
verifier 'grep -q "jamais la suite complète" "$T/logs/essai-100-R3.prompt.md" && ! grep -q "Passe de fin" "$T/logs/essai-100-R3.prompt.md"' \
  "carte placée en FIN avant la fin de l'appli : tests ciblés seulement"
verifier 'grep -q "Passe de fin, relecture" "$T/logs/essai-100-FINB.prompt.md" && grep -q "ne se lancent PAS dans cette passe" "$T/logs/essai-100-FINB.prompt.md"' \
  "FINB : passe de relecture, sans la suite complète"
verifier 'grep -qF "git diff origin/release/1.0.0...HEAD" "$T/logs/essai-100-FINB.prompt.md"' "premier lot : relecture du diff complet du lot"
verifier 'grep -q "étape FINB : partie mécanique ROUGE" "$CHAINE" && grep -q "1 commande(s) sur 4 : correction" "$CHAINE"' "partie mécanique du back : rouge au premier passage"
verifier 'grep -q "Passe de fin, correction" "$T/logs/essai-100-FINB-c1.prompt.md" && grep -qF "ROUGE   **correction**" "$T/logs/essai-100-FINB-c1.prompt.md"' \
  "passe de correction : cadre et rapport du rouge en tête"
verifier 'grep -qF "sautée  **suite**" "$T/logs/essai-100-FINB-meca-1.md" && grep -qF "non joué **verif**" "$T/logs/essai-100-FINB-meca-1.md"' \
  "rapport : commande dépendante sautée, sortie 2 comptée non jouée"
verifier 'grep -q "OK étape FINB : partie mécanique verte" "$CHAINE"' "partie mécanique du back : verte après la correction"
verifier 'grep -qF "repris  **fichiers**" "$T/logs/essai-100-FINB-meca-2.md" && grep -qF "ok      **correction**" "$T/logs/essai-100-FINB-meca-2.md" && ! grep -qF "repris" "$T/logs/essai-100-FINB-meca-1.md"' \
  "passage allégé après correction : commande longue verte reprise, la rouge rejouée (piste A)"
verifier 'grep -q "phase FIN en 2 files parallèles" "$CHAINE" && grep -q "\[voie FIN-back\]" "$CHAINE" && grep -q "\[voie FIN-front\]" "$CHAINE"' \
  "phase FIN en deux files, une par dépôt (piste B)"
verifier '[ "$(grep -c "=== étape FIN.*partie mécanique sans Claude" "$CHAINE")" -ge 3 ] && python3 -I "$ICI/meca-sequentielles.py" "$CHAINE"' \
  "parties mécaniques jamais simultanées entre les deux files"
verifier '[ -n "$(git -C "$T/back" ls-tree -r --name-only origin/feat/1.0.0-lot | grep -x corrige.txt)" ]' "correction poussée sur la branche du lot"
verifier 'grep -q "pas de step-FINF.md" "$CHAINE" && grep -q "OK étape FINF : partie mécanique verte" "$CHAINE" && [ ! -e "$T/logs/essai-100-FINF.prompt.md" ]' \
  "FINF sans step et verte : aucune passe Claude"
verifier '! grep -q "reprise (" "$CHAINE"' "premier lot : pas traité comme une reprise"
verifier 'grep -qE "CI : PR [0-9]+ \(back\) : success" "$CHAINE" && grep -qE "CI : PR [0-9]+ \(front\) : success" "$CHAINE"' \
  "verdicts de CI des deux PR"
verifier 'grep -q "##### essai-100 terminé : A rc=0, B rc=0, C rc=0, FIN rc=0, CI rc=0" "$CHAINE"' "ligne de fin du lot"
verifier 'python3 -I -c "import json,sys; e=json.load(open(sys.argv[1])); sys.exit(any(p[\"labels\"] for p in e[\"prs\"]))" "$GH_ETAT"' \
  "étiquette ci-en-pause retirée à la fin"
verifier '[ "$(grep -c "rouverte sans ci-en-pause" "$CHAINE")" = 2 ]' "CI de fin : une PR par appli, la branche -vC n'en a pas"
verifier '[ -s "$T/logs/essai-100-passation-A1.md" ]' "note de passation écrite par la passe"
verifier '[ "$(cat "$T/trello/k1")" = b2b2 ] && [ "$(cat "$T/trello/k2")" = b2b2 ] && [ "$(cat "$T/trello/k3")" = b2b2 ]' \
  "Trello : cartes des voies A et B et carte de FIN en Waiting for review"
verifier '[ "$(cat "$T/trello/k4")" = b2b2 ]' "Trello : carte de la voie C en Waiting for review après la fusion"
verifier 'grep -q "ci-en-pause" "$GH_ETAT"' "étiquette bien posée à un moment"
verifier 'grep -q "celle qu.utilise le relecteur" "$T/logs/essai-100-FINB.prompt.md"' "grille de revue citée dans le cadre de la relecture"
verifier '! grep -q "Avant chaque poussée, lance" "$T/logs/essai-100-A1.prompt.md"' "sans VERIF : aucune vérification demandée"
verifier 'grep -qF "$T/garde-passe.py" "$T/logs/essai-100-A1.log" && grep -qF "$T/garde-passe.py" "$T/logs/essai-100-FINB.log"' \
  "garde des passes posé sur une passe de voie et sur la relecture de FIN"
verifier '! grep -q "^garde : " "$T/logs/essai-100-FINB-c1.log" && grep -q "jamais par motif" "$T/logs/essai-100-FINB.prompt.md"' \
  "pas de garde sur la passe de correction ; cadre de la relecture : fichiers nommés un par un"
verifier 'awk "/Trello : carte 3 \\(k3\\) en Waiting for review/ {t = NR} /phase FIN terminée/ {f = NR} END {exit !(t && t < f)}" "$CHAINE"' \
  "carte de FIN déplacée dès la fin de sa passe, avant le balayage final"

# ---------------------------------------------------------------- reprise : relecture du seul diff, sans script
echo "4. reprise après un verdict À REPRENDRE : deux voies, relecture limitée au diff de la reprise"
AVANT=$(git -C "$T/back" ls-remote origin refs/heads/feat/1.0.0-lot | cut -f1)
echo '{"aller_retours": 1, "etape": "correction"}' >"$T/cycles/1.0.0/etat.json"
sed 's/PREFIX=essai-100/PREFIX=essai-100r1/' "$T/lot/lot.conf" >"$T/lot-r1/lot.conf"
cat >"$T/lot-r1/etapes.txt" <<'EOC'
RA A back 1 feat/1.0.0-lot release/1.0.0
RB B front 2 feat/1.0.0-lot release/1.0.0
FINB FIN back - feat/1.0.0-lot release/1.0.0
EOC
for s in RA RB; do echo "Étape $s : ajoute le fichier $s.txt. Base : release/1.0.0." >"$T/lot-r1/step-$s.md"; done
echo "Étape FINB : contre-relecture de la reprise." >"$T/lot-r1/step-FINB.md"
cp "$T/lot/card-1.md" "$T/lot/card-2.md" "$T/lot/common-back.md" "$T/lot/common-front.md" "$T/lot-r1/"
CHAINE_R=$T/logs/essai-100r1-impl-chain.log
MECA="" bash "$T/run-lot.sh" "$T/lot-r1" impl >/dev/null 2>&1
verifier '[ $? -eq 0 ]' "run-lot impl de la reprise : sortie 0"
verifier 'grep -q "reprise (back) : tête d.avant ${AVANT:0:9}" "$CHAINE_R"' "reprise reconnue par l'état du cycle, tête d'avant notée"
verifier 'grep -qF "git diff $AVANT..HEAD" "$T/logs/essai-100r1-FINB.prompt.md" && ! grep -qF "git diff origin/release/1.0.0...HEAD" "$T/logs/essai-100r1-FINB.prompt.md"' \
  "relecture limitée au diff de la reprise"
verifier 'grep -q "avec au plus 4 workers" "$T/logs/essai-100r1-FINB.prompt.md" && ! grep -q "partie mécanique" "$CHAINE_R"' \
  "sans script (MECA vide) : la passe FIN lance la suite, à 4 workers"
verifier 'grep -q "Au plus 4 workers" "$T/logs/essai-100r1-RA.prompt.md"' "deux voies : 4 workers par voie"
verifier '! grep -q "^garde : " "$T/logs/essai-100r1-FINB.log"' "sans script, la passe FIN lance la suite : pas de garde"
verifier 'grep -q "##### essai-100r1 terminé : A rc=0, B rc=0, FIN rc=0, CI rc=0" "$CHAINE_R"' "ligne de fin de la reprise, sans voie C"

# ---------------------------------------------------------------- reprise avec script : forme ciblée
echo "5. reprise avec la fin en script : suite longue en forme ciblée sur le diff de la reprise"
AVANT2=$(git -C "$T/back" ls-remote origin refs/heads/feat/1.0.0-lot | cut -f1)
mkdir -p "$T/lot-r2" "$T/lot-r3"
sed 's/PREFIX=essai-100/PREFIX=essai-100r2/' "$T/lot/lot.conf" >"$T/lot-r2/lot.conf"
printf 'RA2 A back 1 feat/1.0.0-lot release/1.0.0\nFINB FIN back - feat/1.0.0-lot release/1.0.0\n' >"$T/lot-r2/etapes.txt"
echo "Étape RA2 : ajoute le fichier tests/test_r2.py. Base : release/1.0.0." >"$T/lot-r2/step-RA2.md"
cp "$T/lot/card-1.md" "$T/lot/common-back.md" "$T/lot/common-front.md" "$T/lot-r2/"
# la suite complète compte ses passages ; la forme ciblée n'est verte que si sa liste porte le test de la reprise
cat >"$T/lot-r2/fin-mecanique-back.txt" <<EOC
tests long | echo complet >>$T/r2-complet
tests-cible cible-de=tests | grep -qx tests/test_r2.py "\$CIBLE"
EOC
CHAINE_R2=$T/logs/essai-100r2-impl-chain.log
bash "$T/run-lot.sh" "$T/lot-r2" impl >/dev/null 2>&1
verifier '[ $? -eq 0 ] && grep -q "reprise (back) : tête d.avant ${AVANT2:0:9}" "$CHAINE_R2"' "run-lot impl : sortie 0, reprise reconnue"
verifier 'grep -q "partie mécanique sans Claude .*reprise depuis ${AVANT2:0:9} : commandes longues en forme ciblée" "$CHAINE_R2"' \
  "mode reprise posé pour la partie mécanique"
verifier 'grep -q "étape FINB : commandes longues : tests ciblée : 1 fichiers, 0 tests rouges" "$CHAINE_R2" && [ ! -e "$T/r2-complet" ]' \
  "log de chaîne : « ciblée : 1 fichiers, 0 tests rouges », suite complète non jouée"
verifier 'grep -q "OK étape FINB : partie mécanique verte" "$CHAINE_R2" && grep -q "##### essai-100r2 terminé : A rc=0, B rc=0, FIN rc=0, CI rc=0" "$CHAINE_R2"' \
  "partie mécanique verte, lot terminé"
echo "6. même reprise avec MECA_CIBLE=0 : suite complète, comme avant"
sed 's/PREFIX=essai-100/PREFIX=essai-100r3/' "$T/lot/lot.conf" >"$T/lot-r3/lot.conf"
echo 'FINB FIN back - feat/1.0.0-lot release/1.0.0' >"$T/lot-r3/etapes.txt"
cp "$T/lot-r2/fin-mecanique-back.txt" "$T/lot/common-back.md" "$T/lot/common-front.md" "$T/lot-r3/"
CHAINE_R3=$T/logs/essai-100r3-impl-chain.log
MECA_CIBLE=0 bash "$T/run-lot.sh" "$T/lot-r3" impl >/dev/null 2>&1
verifier '[ $? -eq 0 ] && grep -q "étape FINB : commandes longues : tests complète" "$CHAINE_R3" && [ "$(wc -l <"$T/r2-complet")" -eq 1 ] && ! grep -q "forme ciblée" "$CHAINE_R3"' \
  "retour arrière : suite complète jouée, aucune forme ciblée"

# ---------------------------------------------------------------- étape CI : test instable
echo "7. étape CI : rouge de tests relancé une fois sur une tête verte en local, lignes INSTABLE"
mkdir -p "$T/lot-ci"
sed 's/PREFIX=essai-100/PREFIX=essai-100ci/' "$T/lot/lot.conf" >"$T/lot-ci/lot.conf"
printf 'FINB FIN back - feat/1.0.0-lot release/1.0.0\nFINF FIN front - feat/1.0.0-lot release/1.0.0\n' >"$T/lot-ci/etapes.txt"
echo 'ok | true' >"$T/lot-ci/fin-mecanique-back.txt"; echo 'ok | true' >"$T/lot-ci/fin-mecanique-front.txt"
cp "$T/lot/common-back.md" "$T/lot/common-front.md" "$T/lot-ci/"
CHAINE_CI=$T/logs/essai-100ci-impl-chain.log
essai_ci() {  # <scénario JSON> [VAR=valeur…] : lance le lot (étapes déjà faites : seule l'étape CI tourne)
  echo "$1" >"$T/ci.json"; shift
  # chaque essai simule un run neuf : sans la marque de l'étape CI précédente, rien n'est adopté (section 24)
  rm -f "$T"/logs/essai-100ci-ci-*-rouverte
  DEJA=$(cat "$CHAINE_CI" 2>/dev/null | wc -l)
  env "$@" GH_CI="$T/ci.json" CI_PAS_S=1 bash "$T/run-lot.sh" "$T/lot-ci" impl >/dev/null 2>&1
  tail -n +$((DEJA + 1)) "$CHAINE_CI" >"$T/ci-chaine.log"
}
relances() {  # <dépôt> : relances du dernier run de ce dépôt
  python3 -I -c 'import json, sys; r = [x for x in json.load(open(sys.argv[1]))["runs"] if x["depot"] == sys.argv[2]]
print(" ".join(r[-1].get("reruns", [])) or "aucune")' "$GH_ETAT" "$1"
}
ROUGE_TESTS_BACK='{"conclusion": "failure", "jobs": {"tests (2)": "failure", "quality": "success"}, "log": "tests (2)\tTests unitaires (tranche)\t2026-11-28T03:00:00Z FAILED tests/unit/test_delai.py::test_delai_08 - assert 0.81 < 0.8"}'
essai_ci '{"back": ['"$ROUGE_TESTS_BACK"', {"conclusion": "success"}],
  "front": [{"conclusion": "failure", "jobs": {"quality": "failure"}, "log": "quality\tLint (eslint)\t2026Z error no-unused-vars\nquality\tTests unitaires\t2026Z  FAIL  tests/unit/carte.test.ts > zoom"}, {"conclusion": "success"}]}'
verifier 'grep -q "OK étape FINB : partie mécanique verte" "$T/ci-chaine.log" && [ -s "$T/logs/essai-100ci-meca-verte-back" ]' "têtes vertes en local notées"
verifier 'grep -qE "CI : PR [0-9]+ \(back\) : INSTABLE tests/unit/test_delai.py::test_delai_08 \(rouge puis vert sans changement de code, run [0-9]+\)$" "$T/ci-chaine.log"' \
  "back : ligne INSTABLE au format stable"
verifier 'grep -qE "CI : PR [0-9]+ \(back\) : success, run" "$T/ci-chaine.log" && [ "$(relances back)" = failed ]' "back : verdict success après une seule relance des jobs rouges"
verifier 'grep -qE "CI : PR [0-9]+ \(front\) : failure, run [0-9]+, jobs rouges : quality" "$T/ci-chaine.log" && [ "$(relances front)" = aucune ] && ! grep -qE "PR [0-9]+ \(front\) : INSTABLE" "$T/ci-chaine.log"' \
  "front : rouge de lint (avec un test rouge) jamais relancé, failure"
echo "8. étape CI : relance rouge (failure, une relance), tests non identifiés"
essai_ci '{"back": ['"$ROUGE_TESTS_BACK"', '"$ROUGE_TESTS_BACK"'],
  "front": [{"conclusion": "failure", "jobs": {"e2e": "failure"}, "log": "e2e\tTests navigateur (BLOQUANT)\t2026Z Le serveur lancé est mort pendant les tests."}, {"conclusion": "success"}]}'
verifier 'grep -qE "CI : PR [0-9]+ \(back\) : failure, run [0-9]+, jobs rouges : tests \(2\)" "$T/ci-chaine.log" && [ "$(relances back)" = failed ] && ! grep -qE "PR [0-9]+ \(back\) : INSTABLE" "$T/ci-chaine.log"' \
  "back : rouge aussi à la relance, failure comme avant, une seule relance"
verifier 'grep -qE "CI : PR [0-9]+ \(front\) : INSTABLE \(tests non identifiés\) \(rouge puis vert sans changement de code, run [0-9]+\)$" "$T/ci-chaine.log" && grep -qE "CI : PR [0-9]+ \(front\) : success" "$T/ci-chaine.log"' \
  "front : vert à la relance, « INSTABLE (tests non identifiés) »"
echo "9. étape CI : CI_RELANCE_INSTABLE=0 ; rouge réseau puis tests : une seule relance en tout"
RESEAU='{"conclusion": "failure", "jobs": {"e2e": "failure"}, "log": "e2e\tTests navigateur (BLOQUANT)\t2026Z ECONNRESET\ne2e\tTests navigateur (BLOQUANT)\t2026Z ✗ carte.e2e.mjs (3.0 s)"}'
essai_ci '{"back": ['"$ROUGE_TESTS_BACK"', {"conclusion": "success"}], "front": ['"$RESEAU"', '"$RESEAU"', {"conclusion": "success"}]}' CI_RELANCE_INSTABLE=0
verifier 'grep -qE "CI : PR [0-9]+ \(back\) : failure" "$T/ci-chaine.log" && [ "$(relances back)" = aucune ]' "back : retour arrière, aucune relance, failure"
verifier 'grep -qE "CI : PR [0-9]+ \(front\) : failure" "$T/ci-chaine.log" && [ "$(relances front)" = failed ] && grep -q "rouge sans rapport avec le code" "$T/ci-chaine.log"' \
  "front : relancé une fois pour le réseau, pas une seconde fois pour les tests"
echo "10. étape CI : tête pas vérifiée verte en local, jamais relancée ; ids e2e et vitest lus"
rm -f "$T/logs/essai-100ci-meca-verte-back"
essai_ci '{"back": ['"$ROUGE_TESTS_BACK"', {"conclusion": "success"}],
  "front": [{"conclusion": "failure", "jobs": {"e2e": "failure", "quality": "failure"}, "log": "e2e\tTests navigateur (BLOQUANT)\t2026Z ✗ carte.e2e.mjs (3.0 s)\nquality\tTests unitaires (vitest)\t2026Z  FAIL  tests/unit/carte.test.ts > Carte > zoom"}, {"conclusion": "success"}]}'
verifier 'grep -qE "CI : PR [0-9]+ \(back\) : failure" "$T/ci-chaine.log" && [ "$(relances back)" = aucune ]' "back : tête sans partie mécanique verte, pas de relance"
verifier 'grep -qE "PR [0-9]+ \(front\) : INSTABLE carte.e2e.mjs \(rouge puis" "$T/ci-chaine.log" && grep -qE "PR [0-9]+ \(front\) : INSTABLE tests/unit/carte.test.ts > Carte > zoom \(rouge puis" "$T/ci-chaine.log"' \
  "front : une ligne par test (e2e et vitest)"

# ---------------------------------------------------------------- preuves en réel de fin de voie
# Lots à deux voies (A : back, carte 1 ; B : front, carte 2), fin en script verte. Listes du lot : le faux lanceur
# (faux-run-lot/reel-lanceur) tient le rôle des lanceurs des dépôts ; le faux gh note le `gh workflow run`.
cp "$ICI/faux-run-lot/reel-lanceur" "$T/bin/"; chmod +x "$T/bin/reel-lanceur"
# REEL_SANTE_FICHIER : la préprod simulée, le faux gh y écrit la tête déployée et le faux curl la sert sur /health
export REEL_APPELS="$T/reel-appels.log" REEL_SCENARIO="$T/reel-scenario" REEL_SANTE_FICHIER="$T/sante"
mkdir -p "$REEL_SCENARIO"
lot_reel() {  # <suffixe> <REEL_FIN_DE_VOIE> [front seul]
  local d=$T/lot-$1 app
  mkdir -p "$d"
  sed "s/PREFIX=essai-100/PREFIX=essai-100$1/" "$T/lot/lot.conf" >"$d/lot.conf"
  cat >>"$d/lot.conf" <<EOC
REEL_FIN_DE_VOIE=$2
REEL_BACK_URL=https://preprod.example
REEL_FRONT_URL=https://front-feat-100-lot.example
REEL_ACCES=$T/acces-preprod.env
EOC
  if [ -n "${3:-}" ]; then
    printf 'B%s B front 2 feat/1.0.0-lot release/1.0.0\nFINF FIN front - feat/1.0.0-lot release/1.0.0\n' "$1" >"$d/etapes.txt"
  else
    printf 'A%s A back 1 feat/1.0.0-lot release/1.0.0\nB%s B front 2 feat/1.0.0-lot release/1.0.0\nFINB FIN back - feat/1.0.0-lot release/1.0.0\nFINF FIN front - feat/1.0.0-lot release/1.0.0\n' "$1" "$1" >"$d/etapes.txt"
  fi
  for app in A B; do echo "Étape $app$1 : ajoute le fichier $app$1.txt. Base : release/1.0.0." >"$d/step-$app$1.md"; done
  cp "$T/lot/card-1.md" "$T/lot/card-2.md" "$T/lot/common-back.md" "$T/lot/common-front.md" "$d/"
  echo 'ok | true' >"$d/fin-mecanique-back.txt"; echo 'ok | true' >"$d/fin-mecanique-front.txt"
  for app in back front; do
    printf 'deploiement sortie2=attente | reel-lanceur attendre %s\nreel-%s apres=deploiement sortie2=attente | reel-lanceur lancer %s\n' \
      "$app" "$app" "$app" >"$d/reel-$app.txt"
  done
  rm -f "$REEL_SCENARIO"/* "$REEL_SANTE_FICHIER"; : >"$REEL_APPELS"
}
deploiements() { python3 -I -c 'import json, os, sys
e = json.load(open(sys.argv[1])) if os.path.exists(sys.argv[1]) else {"appels": []}
print(sum(1 for x in e["appels"] if x == ["workflow", "run", "back.yml", "--ref", "feat/1.0.0-lot", "-f", "preuves_de_voie=true"]))' "$GH_ETAT"; }
ligne_de() { grep -n "$1" "$2" | head -n 1 | cut -d: -f1; }  # <motif> <fichier> : numéro de la première ligne
tete8() { git -C "$T/$1" ls-remote origin refs/heads/feat/1.0.0-lot | cut -c1-8; }

echo "11. preuves de fin de voie vertes : déploiement du back, back puis front, avant la FIN"
lot_reel 11 1
D0=$(deploiements)
CI_PAS_S=1 bash "$T/run-lot.sh" "$T/lot-11" impl >/dev/null 2>&1; rc=$?
C=$T/logs/essai-10011-impl-chain.log; B=$(tete8 back); F=$(tete8 front)
verifier '[ $rc -eq 0 ] && grep -q "##### essai-10011 terminé : A rc=0, B rc=0, FIN rc=0, CI rc=0" "$C"' "lot terminé, sortie 0"
verifier '[ "$(deploiements)" -eq $((D0 + 1)) ]' "gh workflow run back.yml --ref feat/1.0.0-lot -f preuves_de_voie=true, une fois"
verifier 'grep -qE "REEL : back : vert, tour 1, commit $B, 2 preuves, 0 rouges, 0 non jouées, rapport $T/logs/essai-10011-reel/1/back/rapport.md$" "$C" && grep -qE "REEL : front : vert, tour 1, commit $F, 2 preuves, 0 rouges, 0 non jouées, rapport $T/logs/essai-10011-reel/1/front/rapport.md$" "$C"' \
  "lignes stables REEL, une par côté"
verifier '[ "$(ligne_de "REEL : back : vert" "$C")" -lt "$(ligne_de "REEL : front : vert" "$C")" ] && [ "$(ligne_de "REEL : front : vert" "$C")" -lt "$(ligne_de "phase FIN" "$C")" ] && [ "$(ligne_de "voies terminées" "$C")" -lt "$(ligne_de "REEL : back : vert" "$C")" ]' \
  "après les voies, back puis front, avant la phase FIN"
verifier 'grep -qx "lancer back cartes=1,2 commit=$B commit_back=$B cible=preprod acces=$T/acces-preprod.env" "$REEL_APPELS" && grep -qx "lancer front cartes=1,2 commit=$F commit_back=$B cible=preprod acces=$T/acces-preprod.env" "$REEL_APPELS"' \
  "REEL_CARTES = toutes les cartes du lot ; le front attend le commit déployé du back ; seul le chemin de l'accès passe"
verifier '[ -s "$T/logs/essai-10011-reel/1/back/rapport.json" ] && grep -q "^## Preuves en réel : back" "$T/logs/essai-10011-reel/1/back-moteur.md" && ! ls "$T"/logs/essai-10011-REEL-* >/dev/null 2>&1' \
  "rapports sous <LOGS>/<PREFIX>-reel/<tour>/ ; aucune passe Claude"
verifier 'grep -qE "REEL : back : vert, tour final, commit $B, 2 preuves, 0 rouges, 0 non jouées, rapport $T/logs/essai-10011-reel/final/back/rapport.md$" "$C" && grep -qE "REEL : front : vert, tour final, commit $F, 2 preuves" "$C" && [ "$(ligne_de "CI : PR [0-9]* (front) : success" "$C")" -lt "$(ligne_de "tour final" "$C")" ]' \
  "rejeu final après la CI verte, back puis front, lignes stables « tour final »"
verifier 'grep -q "REEL : back : la préprod sert déjà $B (lu sur /health), pas de nouveau déploiement" "$C" && [ "$(deploiements)" -eq $((D0 + 1)) ]' \
  "tête finale déjà servie (/health) : pas de second déploiement"
verifier '[ "$(tail -n 1 "$C" | cut -d" " -f2-)" = "REEL : dossier pour cycle-lot passe --reel : $T/logs/essai-10011-reel/final" ] && grep -q "##### essai-10011 terminé : .*CI rc=0, REEL final : back vert, front vert$" "$C" && [ -s "$T/logs/essai-10011-reel/final/back/rapport.json" ] && [ -s "$T/logs/essai-10011-reel/final/front/rapport.json" ]' \
  "dernière ligne du log : le dossier pour cycle-lot passe --reel ; résumé dans la ligne de fin"

echo "12. back rouge : une passe de correction, nouveau déploiement, rejeu des seules cartes rouges"
lot_reel 12 1; echo rouge >"$REEL_SCENARIO/back"
D0=$(deploiements)
REEL_CORRIGE=corrige-reel-12.txt CI_PAS_S=1 bash "$T/run-lot.sh" "$T/lot-12" impl >/dev/null 2>&1; rc=$?
C=$T/logs/essai-10012-impl-chain.log; P=$T/logs/essai-10012-REEL-back-c1.prompt.md
verifier '[ $rc -eq 0 ] && grep -qE "REEL : back : rouge, tour 1, commit [0-9a-f]{8}, 2 preuves, 1 rouges, 0 non jouées, rapport .*/essai-10012-reel/1/back/rapport.md$" "$C" && grep -q "REEL : front : vert, tour 1" "$C"' \
  "tour 1 : back rouge (1 preuve sur 2), front vert"
verifier 'grep -q "Passe de correction des preuves en réel de fin de voie" "$P" && grep -qF "code | preuve" "$P" && grep -q "ajoute le fichier corrige-reel-12.txt" "$P" && grep -q "Pièces : .*/essai-10012-reel/1/back/pieces/" "$P" && grep -q "^Carte 1 : un fichier." "$P"' \
  "passe de correction : cadre, rapport des preuves, pièces et carte rouge en tête"
verifier 'grep -q "OK étape REEL-back-c1 : back feat/1.0.0-lot poussée" "$C" && [ "$(deploiements)" -eq $((D0 + 2)) ]' "correction poussée, puis nouveau déploiement de la nouvelle tête"
verifier 'grep -qE "REEL : back : vert, tour 2, commit $(tete8 back), 1 preuves, 0 rouges, 0 non jouées" "$C" && grep -q "^lancer back cartes=1 " "$REEL_APPELS" && [ "$(grep -c "^lancer front" "$REEL_APPELS")" -eq 2 ] && ! grep -q "REEL : front : .*tour 2" "$C"' \
  "tour 2 : seule la carte rouge du back est rejouée, le front vert ne l'est pas (il ne l'est qu'au rejeu final)"
verifier '[ "$(tail -n 4 "$REEL_APPELS" | grep -c "^lancer .* cartes=1,2 ")" -eq 2 ] && grep -qE "REEL : back : vert, tour final, commit $(tete8 back), 2 preuves" "$C" && [ "$(deploiements)" -eq $((D0 + 2)) ] && tail -n 1 "$C" | grep -q "REEL : dossier pour cycle-lot passe --reel"' \
  "rejeu final : toutes les cartes, sur la tête corrigée, déjà servie"

verifier 'grep -q "##### essai-10012 terminé : A rc=0, B rc=0, FIN rc=0, CI rc=0" "$C" && [ "$(ligne_de "REEL : back : vert, tour 2" "$C")" -lt "$(ligne_de "phase FIN" "$C")" ]' \
  "puis la FIN, le lot finit"

echo "13. non joué (commit servi différent) : jamais de passe de correction, motif au log"
lot_reel 13 1; echo attente >"$REEL_SCENARIO/back"
CI_PAS_S=1 bash "$T/run-lot.sh" "$T/lot-13" impl >/dev/null 2>&1; rc=$?
C=$T/logs/essai-10013-impl-chain.log
verifier '[ $rc -eq 0 ] && grep -qE "REEL : back : non joué, tour 1, commit $(tete8 back), 0 preuves, 0 rouges, 0 non jouées, rapport $T/logs/essai-10013-reel/1/back-moteur.md$" "$C"' \
  "ligne stable « non joué », rapport du moteur"
verifier 'grep -q "REEL : back : motif du non joué : attendre-commit : sortie 2, motif prealable/commit : https://preprod.example ne sert pas" "$C"' "motif lu en première ligne du journal"
verifier '! grep -q "^lancer back" "$REEL_APPELS" && ! ls "$T"/logs/essai-10013-REEL-* >/dev/null 2>&1 && ! grep -q "REEL : back : .*tour 2" "$C" && grep -q "REEL : front : vert, tour 1" "$C"' \
  "lanceur du back non joué, aucune passe, aucun second tour ; le front joue"
verifier 'grep -q "REEL : back : non joué, tour final" "$C" && grep -q "terminé : .*REEL final : back non joué, front vert$" "$C" && tail -n 1 "$C" | grep -q "REEL : dossier pour cycle-lot passe --reel : $T/logs/essai-10013-reel/final$"' \
  "rejeu final : non joué sans rouge, dossier quand même donné (front seul), sortie 0"

echo "14. préprod en revue pour un autre lot : preuves reportées après la FIN"
lot_reel 14 1; mkdir -p "$T/cycles/9.9.9"; echo '{"etape": "revue", "tour": "relecteur"}' >"$T/cycles/9.9.9/etat.json"
echo "libere | rm -f $T/cycles/9.9.9/etat.json" >"$T/lot-14/fin-mecanique-front.txt"  # la revue finit pendant la FIN
D0=$(deploiements)
CI_PAS_S=1 bash "$T/run-lot.sh" "$T/lot-14" impl >/dev/null 2>&1; rc=$?
C=$T/logs/essai-10014-impl-chain.log
verifier '[ $rc -eq 0 ] && grep -q "REEL : préprod occupée (9.9.9 en revue) : preuves de fin de voie reportées après la FIN" "$C" && [ "$(ligne_de "préprod occupée" "$C")" -lt "$(ligne_de "phase FIN" "$C")" ]' \
  "garde : ligne au log, le lot ne s'arrête pas"
verifier '[ "$(ligne_de "REEL : back : vert, tour 1" "$C")" -gt "$(ligne_de "phase FIN terminée" "$C")" ] && grep -q "essai-10014-reel/apres-fin-1/back/rapport.md" "$C" && [ "$(deploiements)" -eq $((D0 + 1)) ]' \
  "préprod libérée : preuves jouées après la FIN, déploiement compris"

echo "15. REEL_FIN_DE_VOIE=0 : rien ne change"
lot_reel 15 0
D0=$(deploiements)
CI_PAS_S=1 bash "$T/run-lot.sh" "$T/lot-15" impl >/dev/null 2>&1; rc=$?
C=$T/logs/essai-10015-impl-chain.log
verifier '[ $rc -eq 0 ] && ! grep -q "REEL" "$C" && [ "$(deploiements)" -eq "$D0" ] && [ ! -s "$REEL_APPELS" ] && [ ! -d "$T/logs/essai-10015-reel" ]' \
  "aucune ligne REEL, aucun déploiement, aucun lanceur"

echo "16. lot sans étape back : pas de déploiement, le front contre le commit lu sur /health"
lot_reel 16 1 front-seul
D0=$(deploiements)
REEL_SANTE_COMMIT=abcdef1234567890 CI_PAS_S=1 bash "$T/run-lot.sh" "$T/lot-16" impl >/dev/null 2>&1; rc=$?
C=$T/logs/essai-10016-impl-chain.log
verifier '[ $rc -eq 0 ] && [ "$(deploiements)" -eq "$D0" ] && grep -q "REEL : front : le lot n.a pas d.étape back : pas de déploiement, le front se joue contre le back déjà servi, commit attendu abcdef12 (lu sur /health" "$C"' \
  "aucun déploiement ; commit du back attendu dit dans le log"
verifier 'grep -q "^lancer front cartes=2 commit=$(tete8 front) commit_back=abcdef12 " "$REEL_APPELS" && ! grep -q "REEL : back" "$C" && grep -q "REEL : front : vert, tour 1" "$C"' \
  "front joué seul, cartes du lot, back attendu = /health"

# ---------------------------------------------------------------- rejeu final après la CI
avec_carte_de_fin() {  # <suffixe> : une carte placée en FIN (carte 3), jouée au seul rejeu final
  printf 'A%s A back 1 feat/1.0.0-lot release/1.0.0\nB%s B front 2 feat/1.0.0-lot release/1.0.0\nR%s FIN back 3 feat/1.0.0-lot release/1.0.0\nFINB FIN back - feat/1.0.0-lot release/1.0.0\nFINF FIN front - feat/1.0.0-lot release/1.0.0\n' "$1" "$1" "$1" >"$T/lot-$1/etapes.txt"
  echo "Étape R$1 : ajoute le fichier R$1.txt. Base : release/1.0.0." >"$T/lot-$1/step-R$1.md"
  cp "$T/lot/card-3.md" "$T/lot-$1/"
}

echo "17. rejeu final : tête changée par la FIN redéployée, toutes les cartes (FIN comprise), dossier pour passe --reel"
lot_reel 17 1; avec_carte_de_fin 17
D0=$(deploiements)
CI_PAS_S=1 bash "$T/run-lot.sh" "$T/lot-17" impl >/dev/null 2>&1; rc=$?
C=$T/logs/essai-10017-impl-chain.log; B=$(tete8 back)
verifier '[ $rc -eq 0 ] && grep -q "REEL : cartes 3 (branches -vB/-vC pas encore fusionnées, ou étapes de FIN) : pas jouées à la fin des voies, mais au rejeu final" "$C" && grep -q "^lancer back cartes=1,2 " "$REEL_APPELS"' \
  "fin des voies : carte de FIN exclue, nommée au log"
verifier '[ "$(deploiements)" -eq $((D0 + 2)) ] && [ "$(ligne_de "déploiement de feat/1.0.0-lot ($B)" "$C")" -gt "$(ligne_de "CI : PR [0-9]* (back) : success" "$C")" ]' \
  "tête finale (après R17) redéployée après la CI, avant le rejeu"
verifier 'grep -qx "lancer back cartes=1,2,3 commit=$B commit_back=$B cible=preprod acces=$T/acces-preprod.env" "$REEL_APPELS" && grep -q "^lancer front cartes=1,2,3 .*commit_back=$B " "$REEL_APPELS" && grep -qE "REEL : back : vert, tour final, commit $B, 3 preuves" "$C"' \
  "rejeu complet : cartes 1,2,3 sur la tête finale, front contre le back redéployé"
verifier '[ "$(tail -n 1 "$C" | cut -d" " -f2-)" = "REEL : dossier pour cycle-lot passe --reel : $T/logs/essai-10017-reel/final" ]' "dernière ligne : dossier pour cycle-lot passe --reel"

echo "18. rejeu final rouge : écrit tel quel, aucune passe de correction, sortie non nulle"
lot_reel 18 1; avec_carte_de_fin 18; echo "rouge-carte=3" >"$REEL_SCENARIO/back"
CI_PAS_S=1 bash "$T/run-lot.sh" "$T/lot-18" impl >/dev/null 2>&1; rc=$?
C=$T/logs/essai-10018-impl-chain.log
verifier '[ $rc -ne 0 ] && grep -qE "REEL : back : rouge, tour final, commit $(tete8 back), 3 preuves, 1 rouges, 0 non jouées, rapport $T/logs/essai-10018-reel/final/back/rapport.md$" "$C" && grep -q "REEL : back : vert, tour 1" "$C"' \
  "voies vertes (carte 3 pas encore jouée), rejeu final rouge sur la carte 3 : sortie non nulle"
verifier '! ls "$T"/logs/essai-10018-REEL-* >/dev/null 2>&1 && grep -q "terminé : .*CI rc=0, REEL final : back rouge, front vert$" "$C" && tail -n 1 "$C" | grep -q "REEL : final rouge (back) : aucune passe de correction à ce stade, la main revient à l.agent" && ! grep -q "REEL : dossier pour" "$C"' \
  "aucune passe REEL, pas de dossier pour passe --reel, dernière ligne : final rouge"

echo "19. CI de fin de lot rouge : pas de rejeu final"
lot_reel 19 1
echo '{"back": [{"conclusion": "failure", "jobs": {"quality": "failure"}, "log": "quality\tLint (ruff)\t2026Z E501"}]}' >"$T/ci19.json"
GH_CI="$T/ci19.json" CI_PAS_S=1 bash "$T/run-lot.sh" "$T/lot-19" impl >/dev/null 2>&1; rc=$?
C=$T/logs/essai-10019-impl-chain.log
verifier '[ $rc -ne 0 ] && grep -q "REEL : back : vert, tour 1" "$C" && ! grep -q "tour final" "$C" && [ "$(grep -c "^lancer back" "$REEL_APPELS")" -eq 1 ]' \
  "CI rouge : aucun rejeu final"
verifier 'tail -n 1 "$C" | grep -q "REEL : pas de rejeu final : CI de fin de lot pas verte ; une fois la CI verte : $T/run-reel.sh $T/lot-19 --deployer" && grep -q "CI rc=1, REEL final : pas joué (CI)$" "$C"' \
  "une ligne le dit, avec la commande à lancer"

echo "20. préprod occupée jusqu'au bout : rejeu final reporté, puis run-reel.sh --deployer"
lot_reel 20 1; mkdir -p "$T/cycles/9.9.9"; echo '{"etape": "validation-prod", "tour": "relecteur"}' >"$T/cycles/9.9.9/etat.json"
D0=$(deploiements)
CI_PAS_S=1 bash "$T/run-lot.sh" "$T/lot-20" impl >/dev/null 2>&1; rc=$?
C=$T/logs/essai-10020-impl-chain.log
verifier '[ $rc -eq 0 ] && [ ! -s "$REEL_APPELS" ] && [ "$(deploiements)" -eq "$D0" ] && grep -q "REEL : préprod toujours occupée après la FIN" "$C"' \
  "rien de joué ni déployé, le lot finit (sortie 0)"
verifier '[ "$(tail -n 2 "$C" | head -n 1 | cut -d" " -f2-)" = "REEL : final reporté (préprod occupée par le cycle 9.9.9, étape validation-prod)" ] && [ "$(tail -n 1 "$C" | cut -d" " -f2-)" = "REEL : commande à lancer quand la préprod sera libre : $T/run-reel.sh $T/lot-20 --deployer" ] && grep -q "REEL final : reporté$" "$C"' \
  "lignes stables : final reporté (cycle, étape), puis la commande exacte"
bash "$T/run-reel.sh" "$T/lot-20" --deployer >/dev/null 2>&1; rc=$?
verifier '[ $rc -eq 3 ] && [ ! -s "$REEL_APPELS" ] && grep -q "REEL : final reporté (préprod occupée par le cycle 9.9.9, étape validation-prod)" "$T/lot-20/logs/reel-chain.log"' \
  "--deployer, préprod encore occupée : rien de joué, sortie 3"
rm -f "$T/cycles/9.9.9/etat.json"
cp "$T/cycles/1.0.0/etat.json" "$T/etat-100.json"; echo '{"aller_retours": 1, "etape": "revue"}' >"$T/cycles/1.0.0/etat.json"
echo "# Preuves" >"$T/preuves-20.md"
bash "$T/run-reel.sh" "$T/lot-20" "$T/preuves-20.md" --deployer >/dev/null 2>&1; rc=$?
mv "$T/etat-100.json" "$T/cycles/1.0.0/etat.json"
CR=$T/logs/essai-10020-reel-final-chain.log
verifier '[ $rc -eq 0 ] && [ "$(deploiements)" -eq $((D0 + 1)) ] && grep -qx "lancer back cartes=1,2 commit=$(tete8 back) commit_back=$(tete8 back) cible=preprod acces=$T/acces-preprod.env" "$REEL_APPELS" && grep -q "^lancer front cartes=1,2 " "$REEL_APPELS"' \
  "préprod libérée (le cycle du lot lui-même en revue ne la bloque pas) : déploiement, rejeu de toutes les cartes"
verifier '[ "$(tail -n 1 "$CR" | cut -d" " -f2-)" = "REEL : dossier pour cycle-lot passe --reel : $T/logs/essai-10020-reel/final" ] && grep -q "REEL : dossier pour cycle-lot passe --reel : $T/logs/essai-10020-reel/final" "$T/lot-20/logs/reel-chain.log" && [ -s "$T/logs/essai-10020-reel/final/back/rapport.json" ]' \
  "même dossier et même ligne stable qu'en fin d'impl (log de run-lot et de run-reel)"
verifier 'grep -q "^## Preuves en réel : back" "$T/preuves-20.md" && grep -q "^## Preuves en réel : front" "$T/preuves-20.md"' "rapports ajoutés au fichier des preuves"

# ---------------------------------------------------------------- scénario de rejeu
echo "21. cartes marquées rejeu : PRE les nomme, impl refusé sans scénario (absent, vide), lancé avec ; « rejeu opt »"
d=$T/lot-21; mkdir -p "$d/etudes"
sed 's/PREFIX=essai-100/PREFIX=essai-10021/' "$T/lot/lot.conf" >"$d/lot.conf"
printf 'P21 PRE back - etude/1.0.0 release/1.0.0\nA21 A back 1 feat/1.0.0-lot release/1.0.0 rejeu\nB21 B front 2 feat/1.0.0-opt release/1.0.0 rejeu opt\nFINB FIN back - feat/1.0.0-lot release/1.0.0\n' >"$d/etapes.txt"
echo "Étape P21 : mesure." >"$d/step-P21.md"
echo "Étape A21 : ajoute le fichier A21.txt. Base : release/1.0.0." >"$d/step-A21.md"
echo "Étape B21 : vérifie seulement, rien à pousser." >"$d/step-B21.md"
cp "$T/lot/card-1.md" "$T/lot/card-2.md" "$T/lot/common-back.md" "$T/lot/common-front.md" "$d/"
echo 'ok | true' >"$d/fin-mecanique-back.txt"
C=$T/logs/essai-10021-impl-chain.log
bash "$T/run-lot.sh" "$d" pre >/dev/null 2>&1
verifier 'grep -qF "Cartes marquées \`rejeu\` dans \`etapes.txt\` : 1, 2. Pour chacune, écris son scénario de rejeu dans" "$T/logs/essai-10021-P21.prompt.md" && grep -qF "$d/etudes/rejeu-<carte>.md" "$T/logs/essai-10021-P21.prompt.md"' \
  "cadre de la passe PRE : cartes marquées nommées, chemin du scénario"
echo "Session enregistrée n° 1, source B décalée de 3 h 48 ; doit rougir sur la tête actuelle." >"$d/etudes/rejeu-1.md"
CI_PAS_S=1 bash "$T/run-lot.sh" "$d" impl >/dev/null 2>&1; rc=$?
verifier '[ $rc -ne 0 ] && grep -qF "ABANDON : scénario de rejeu absent : carte 2 (étape B21) ; attendu : $d/etudes/rejeu-<carte>.md non vide, écrit en PRE" "$C" && ! grep -q "carte 1 (étape" "$C" && ! grep -q "=== étape A21" "$C"' \
  "scénario de la carte 2 absent : impl refusé, la carte nommée, aucune étape lancée"
: >"$d/etudes/rejeu-2.md"
CI_PAS_S=1 bash "$T/run-lot.sh" "$d" impl >/dev/null 2>&1; rc=$?
verifier '[ $rc -ne 0 ] && [ "$(grep -c "ABANDON : scénario de rejeu absent : carte 2 (étape B21)" "$C")" -eq 2 ]' "scénario vide : refusé aussi"
echo "Session enregistrée n° 2, flux figé pendant 30 min." >"$d/etudes/rejeu-2.md"
CI_PAS_S=1 bash "$T/run-lot.sh" "$d" impl >/dev/null 2>&1; rc=$?
verifier '[ $rc -eq 0 ] && grep -q "OK étape A21 : back feat/1.0.0-lot poussée" "$C" && grep -q "OK étape B21 : rien à pousser sur front" "$C" && ! grep -q "ÉCHEC étape B21" "$C"' \
  "scénarios présents : impl lancé ; « rejeu opt » : l'option opt tient (rien à pousser accepté)"
verifier 'grep -qF "## Scénario de rejeu de la carte 1 (\`$d/etudes/rejeu-1.md\`, écrit en PRE)" "$T/logs/essai-10021-A21.prompt.md" && grep -q "source B décalée" "$T/logs/essai-10021-A21.prompt.md" && grep -q "cas du banc de rejeu du dépôt (.tests/rejeu/test_rejeu.py" "$T/logs/essai-10021-A21.prompt.md" && ! grep -q "Scénario de rejeu" "$T/logs/essai-10021-FINB.prompt.md" 2>/dev/null' \
  "prompt de la carte : son scénario et la consigne (cas du banc de rejeu)"

# ---------------------------------------------------------------- port des e2e tenu
echo "22. port des e2e du front tenu : par un étranger, non joué sans passe de correction ; par un orphelin du lot, arrêté"
d=$T/lot-22; mkdir -p "$d"
sed 's/PREFIX=essai-100/PREFIX=essai-10022/' "$T/lot/lot.conf" >"$d/lot.conf"
printf 'FINB FIN back - feat/1.0.0-lot release/1.0.0\nFINF FIN front - feat/1.0.0-lot release/1.0.0\n' >"$d/etapes.txt"
echo "Étape FINF : relis le lot avant la fin." >"$d/step-FINF.md"
cp "$T/lot/common-back.md" "$T/lot/common-front.md" "$d/"
echo 'ok | true' >"$d/fin-mecanique-back.txt"
echo "e2e long port=E2E_PORT | echo \$E2E_PORT >>$T/e2e-22" >"$d/fin-mecanique-front.txt"
cat >"$T/bin/serveur-e2e" <<'FIN'
#!/usr/bin/python3
import os, socket, sys, time
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", int(sys.argv[1])))
s.listen()
open(sys.argv[2], "w").write(str(os.getpid()))
time.sleep(120)
FIN
chmod +x "$T/bin/serveur-e2e"
PORT_F=$((E2E_PORT_BASE + 1))  # FIN en deux files : back sur la base, front sur la base + 1
ecoute_f() { local n=0; until [ -s "$T/ns22.pid" ] && ss -Hltn "sport = :$PORT_F" | grep -q .; do sleep 0.1; n=$((n + 1)); [ $n -lt 50 ] || return 1; done; }
C=$T/logs/essai-10022-impl-chain.log
rm -f "$T/ns22.pid"; "$T/bin/serveur-e2e" "$PORT_F" "$T/ns22.pid" & ETR=$!; ecoute_f  # enfant vivant de l'essai
MECA_PORT_ESSAIS=1 MECA_PORT_PAS_S=1 CI_PAS_S=1 bash "$T/run-lot.sh" "$d" impl >/dev/null 2>&1; rc=$?
verifier '[ $rc -ne 0 ] && kill -0 "$ETR" 2>/dev/null && [ ! -e "$T/e2e-22" ] && grep -q "étape FINF : partie mécanique NON JOUÉE en [0-9]*s, \*\*NON JOUÉ\*\*, 1 commande(s) sur 1 n.ont pas pu tourner : e2e (ni vert ni rouge). motif : port $PORT_F tenu par .serveur-e2e. (pid $ETR" "$C"' \
  "étranger : jamais arrêté, e2e pas lancée, ligne NON JOUÉE avec le motif"
verifier '! ls "$T"/logs/essai-10022-FINF-c* >/dev/null 2>&1 && ! grep -q "FINF-c1" "$C" && ! grep -q "ÉCHEC étape FINF" "$C" && grep -q "phase FIN-front arrêtée à FINF" "$C"' \
  "aucune passe de correction, pas un échec : phase arrêtée"
verifier '! grep -qx FINF "$T/logs/essai-10022-faites.txt" && grep -qx FINB "$T/logs/essai-10022-faites.txt" && ! grep -qE "CI : PR [0-9]+ \((back|front)\) : " "$C"' \
  "FINF pas notée faite (la relance la rejoue), pas de CI"
kill "$ETR"; wait "$ETR" 2>/dev/null
rm -f "$T/ns22.pid"; ( "$T/bin/serveur-e2e" "$PORT_F" "$T/ns22.pid" & ); ecoute_f; ORPH=$(cat "$T/ns22.pid")
DEJA=$(wc -l <"$C")
MECA_PORT_ESSAIS=1 MECA_PORT_PAS_S=1 CI_PAS_S=1 bash "$T/run-lot.sh" "$d" impl >/dev/null 2>&1; rc=$?
tail -n +$((DEJA + 1)) "$C" >"$T/c22.log"
verifier '[ $rc -eq 0 ] && ! kill -0 "$ORPH" 2>/dev/null && [ "$(cat "$T/e2e-22")" = "$PORT_F" ] && grep -q "étape FINF : port libéré : port $PORT_F de .e2e. tenu par .serveur-e2e. (pid $ORPH, unité .*orphelin de l.unité du lot (parent disparu) : arrêté (TERM)$" "$T/c22.log"' \
  "relance, orphelin du lot sur le port : arrêté, dit au log de chaîne, e2e jouée sur E2E_PORT"
verifier 'grep -q "étape FINF : relecture déjà faite à un lancement précédent, partie mécanique seule" "$T/c22.log" && [ "$(grep -c "=== étape FINF : run Claude" "$C")" -eq 1 ]' \
  "relecture pas rejouée à la relance"
verifier 'grep -q "OK étape FINF : partie mécanique verte" "$T/c22.log" && grep -qE "CI : PR [0-9]+ \(front\) : success" "$T/c22.log"' "partie mécanique verte, puis la CI"

# ---------------------------------------------------------------- verrou de machine
echo "23. deux lots en même temps : une partie mécanique à la fois sur la machine ; jamais pendant un job de CI de la machine"
lot_meca() {  # <suffixe> <lignes d'etapes.txt> : la commande note son début et sa fin, et ce qu'elle voit des verrous
  local d=$T/lot-$1
  mkdir -p "$d"
  sed "s/PREFIX=essai-100/PREFIX=essai-100$1/" "$T/lot/lot.conf" >"$d/lot.conf"
  printf '%b' "$2" >"$d/etapes.txt"
  cp "$T/lot/common-back.md" "$T/lot/common-front.md" "$d/"
  for app in back front; do
    echo "lente | echo \"debut $1\" >>$T/meca-23; flock -n $T/slots/ci-locale.lock true && echo \"$1 ci-locale libre\" >>$T/vu-23 || echo \"$1 ci-locale tenu\" >>$T/vu-23; flock -n $T/slots/meca.lock true || echo \"$1 meca tenu\" >>$T/vu-23; cut -d' ' -f3- $T/slots/ci-locale.qui >>$T/vu-23; sleep 3; echo \"fin $1\" >>$T/meca-23" >"$d/fin-mecanique-$app.txt"
  done
}
lot_meca 23a 'FINB FIN back - feat/1.0.0-lot release/1.0.0\n'
lot_meca 23b 'FINF FIN front - feat/1.0.0-lot release/1.0.0\n'
rm -f "$T/meca-23" "$T/vu-23"
MECA_MACHINE_PAS_S=1 CI_PAS_S=1 bash "$T/run-lot.sh" "$T/lot-23a" impl >/dev/null 2>&1 & LA=$!
MECA_MACHINE_PAS_S=1 CI_PAS_S=1 bash "$T/run-lot.sh" "$T/lot-23b" impl >/dev/null 2>&1 & LB=$!
wait "$LA"; ra=$?; wait "$LB"; rb=$?
CA=$T/logs/essai-10023a-impl-chain.log CB=$T/logs/essai-10023b-impl-chain.log
verifier '[ $ra -eq 0 ] && [ $rb -eq 0 ] && grep -q "OK étape FINB : partie mécanique verte" "$CA" && grep -q "OK étape FINF : partie mécanique verte" "$CB"' "les deux lots finis, parties mécaniques vertes"
verifier '[ "$(tr "\n" " " <"$T/meca-23" | sed -E "s/debut (23[ab]) fin \1 //g")" = "" ] && [ "$(wc -l <"$T/meca-23")" -eq 4 ]' \
  "jamais deux à la fois : $(tr "\n" " " <"$T/meca-23")"
verifier '[ "$(cat "$CA" "$CB" | grep -c "partie mécanique en attente de celle d.un autre lot sur la machine (essai-10023[ab] FIN[BF] ; $T/slots/meca.lock)")" -eq 1 ] && [ "$(cat "$CA" "$CB" | grep -c "verrous de la machine pris après")" -eq 1 ]' \
  "une seule ligne d'attente (au changement d'état), détenteur nommé, puis la prise"
verifier '[ "$(grep -c "ci-locale tenu" "$T/vu-23")" -eq 2 ] && [ "$(grep -c "meca tenu" "$T/vu-23")" -eq 2 ] && grep -qx "partie-mecanique essai-10023a FINB" "$T/vu-23" && grep -qx "partie-mecanique essai-10023b FINF" "$T/vu-23"' \
  "pendant la partie mécanique : verrous de la machine et de la CI locale tenus, marque partie-mecanique dans ci-locale.qui"
verifier '[ ! -e "$T/slots/ci-locale.qui" ] && [ ! -e "$T/slots/meca.qui" ] && flock -n "$T/slots/ci-locale.lock" true && flock -n "$T/slots/meca.lock" true' \
  "après : verrous rendus, marques effacées"
lot_meca 23c 'FINB FIN back - feat/1.0.0-lot release/1.0.0\n'
rm -f "$T/meca-23" "$T/vu-23"
( exec 9>"$T/slots/ci-locale.lock"; flock 9; echo "$BASHPID $(date +%s) exemple/app-back tests run 9" >"$T/slots/ci-locale.qui"; exec sleep 5 ) & JOB=$!
until [ -s "$T/slots/ci-locale.qui" ]; do sleep 0.1; done
MECA_MACHINE_PAS_S=1 CI_PAS_S=1 bash "$T/run-lot.sh" "$T/lot-23c" impl >/dev/null 2>&1; rc=$?
wait "$JOB"
CC=$T/logs/essai-10023c-impl-chain.log
verifier '[ $rc -eq 0 ] && [ "$(grep -c "FINB : partie mécanique en attente du job de CI de la machine (exemple/app-back tests run 9 ; $T/slots/ci-locale.lock)" "$CC")" -eq 1 ]' \
  "job de CI en cours : la partie mécanique l'attend, une ligne au log"
verifier 'grep -qE "FINB : verrous de la machine pris après [3-9] s" "$CC" && [ "$(ligne_de "verrous de la machine pris" "$CC")" -lt "$(ligne_de "partie mécanique sans Claude" "$CC")" ] && grep -q "OK étape FINB : partie mécanique verte" "$CC"' \
  "jouée après la fin du job de CI"

# ---------------------------------------------------------------- étape CI : adoption et prolongation
echo "24. étape CI : arrêt sans progrès, puis relances qui adoptent le run (en cours, vert, rouge), prolongation, plafond"
d=$T/lot-24; mkdir -p "$d"
sed 's/PREFIX=essai-100/PREFIX=essai-10024/' "$T/lot/lot.conf" >"$d/lot.conf"
printf 'FINB FIN back - feat/1.0.0-lot release/1.0.0\nFINF FIN front - feat/1.0.0-lot release/1.0.0\n' >"$d/etapes.txt"
echo 'ok | true' >"$d/fin-mecanique-back.txt"; echo 'ok | true' >"$d/fin-mecanique-front.txt"
cp "$T/lot/common-back.md" "$T/lot/common-front.md" "$d/"
C=$T/logs/essai-10024-impl-chain.log
regler_run() {  # <dépôt> <essais JSON> : le dernier run du dépôt suit ces essais à partir de maintenant
  python3 -I - "$GH_ETAT" "$1" "$2" <<'FIN'
import json, sys, time
e = json.load(open(sys.argv[1]))
r = [x for x in e["runs"] if x["depot"] == sys.argv[2]][-1]
r.update({"essais": json.loads(sys.argv[3]), "essai": 0, "essai_t0": time.time(), "annule": False, "reruns": [],
          "vues": 0, "listes": 0, "fini_t": None})
json.dump(e, open(sys.argv[1], "w"), indent=1)
FIN
}
nb_runs() { python3 -I -c 'import json, sys; print(len(json.load(open(sys.argv[1]))["runs"]))' "$GH_ETAT"; }
dernier_run() { python3 -I -c 'import json, sys; r = [x for x in json.load(open(sys.argv[1]))["runs"] if x["depot"] == sys.argv[2]][-1]
print(r["id"], "annule" if r.get("annule") else "vivant")' "$GH_ETAT" "$1"; }
reouvertures() { python3 -I -c 'import json, sys; print(sum(1 for a in json.load(open(sys.argv[1]))["appels"] if a[:2] == ["pr", "reopen"]))' "$GH_ETAT"; }
lance_24() {  # [VAR=valeur…] : relance du lot, sa part du log de chaîne dans $T/c24.log
  local deja; deja=$(cat "$C" 2>/dev/null | wc -l)
  env CI_PAS_S=1 CI_PROGRES_S=60 "$@" bash "$T/run-lot.sh" "$d" impl >/dev/null 2>&1; rc=$?
  tail -n +$((deja + 1)) "$C" >"$T/c24.log"
}
EN_FILE='{"status": "in_progress", "jobs_detail": [{"name": "tests (1)", "status": "completed", "conclusion": "success", "fin_il_y_a_s": 7200}, {"name": "quality", "status": "queued"}]}'
echo "{\"back\": [$EN_FILE], \"front\": [{\"conclusion\": \"success\"}]}" >"$T/ci24.json"
lance_24 GH_CI="$T/ci24.json" CI_ATTENTE_MAX_S=3 CI_PROLONGATION_S=2 CI_ATTENTE_PLAFOND_S=8
read -r RUN_B _ <<<"$(dernier_run back)"
verifier '[ $rc -ne 0 ] && grep -qE "CI : PR [0-9]+ \(front\) : success" "$T/c24.log" && grep -q "CI : pas de verdict en 3 s pour toutes les PR (aucun job en cours ni terminé depuis 1 min) ; relancer impl adopte les runs en cours" "$T/c24.log" && ! grep -q "prolongée" "$T/c24.log"' \
  "back : job en file, dernier job fini il y a 2 h : pas de prolongation, « pas de verdict » à 3 s"
# fin du run sur un état, pas sur une durée : la 1re lecture de progrès le voit en cours (une
# prolongation), il finit juste avant la 2e, entre deux lectures du verdict ; c'est l'instant où le faux gh rendait
# une liste de jobs vide, lue « aucun job en cours ni terminé » : « pas de verdict » sur un run vert
regler_run back '[{"status": "in_progress", "fini_a_la_vue": 2, "conclusion": "success", "jobs_detail": [{"name": "quality", "status": "in_progress"}]}]'
R0=$(nb_runs); O0=$(reouvertures)
lance_24 CI_ATTENTE_MAX_S=1 CI_PROLONGATION_S=2 CI_ATTENTE_PLAFOND_S=30
verifier '[ $rc -eq 0 ] && [ "$(nb_runs)" -eq "$R0" ] && [ "$(reouvertures)" -eq "$O0" ] && ! grep -q "rouverte" "$T/c24.log"' \
  "relance d'impl : aucune réouverture, aucun run nouveau"
verifier 'grep -qE "CI : PR [0-9]+ \(back\) : tête [0-9a-f]{8} inchangée depuis l.étape CI précédente, ni étiquette ni annulation" "$T/c24.log" && [ "$(dernier_run back)" = "$RUN_B vivant" ]' \
  "au lancement, ci_pause n'annule pas le run de la tête inchangée"
verifier 'grep -qE "CI : PR [0-9]+ : run $RUN_B déjà en cours sur la tête, adopté$" "$T/c24.log" && grep -qE "CI : PR [0-9]+ : run [0-9]+ déjà vert sur la tête, adopté$" "$T/c24.log"' \
  "back : run en cours adopté ; front : run vert adopté"
verifier 'grep -qE "CI : pas encore de verdict après [0-9]+ s, la CI avance \(PR [0-9]+ run $RUN_B : 1 job\(s\) en cours, 0 terminé\(s\) depuis 1 min\) : attente prolongée jusqu.à [0-9]+ s en tout" "$T/c24.log" && grep -qE "CI : PR [0-9]+ \(back\) : success, run $RUN_B$" "$T/c24.log"' \
  "job en cours : attente prolongée (ligne au log), puis verdict du run adopté"
verifier 'grep -qE "la CI avance \(PR [0-9]+ run $RUN_B : 0 job\(s\) en cours, 1 terminé\(s\) depuis 1 min\) : attente prolongée" "$T/c24.log" && ! grep -q "pas de verdict" "$T/c24.log"' \
  "run fini juste avant la lecture de progrès : compté comme terminé, attente prolongée, pas « pas de verdict »"
regler_run back '[{"status": "in_progress", "jobs_detail": [{"name": "quality", "status": "in_progress"}]}]'
lance_24 CI_ATTENTE_MAX_S=1 CI_PROLONGATION_S=1 CI_ATTENTE_PLAFOND_S=4
verifier '[ $rc -ne 0 ] && [ "$(grep -c "attente prolongée" "$T/c24.log")" -ge 2 ] && grep -q "CI : pas de verdict en 4 s pour toutes les PR (plafond de 4 s atteint)" "$T/c24.log"' \
  "CI qui avance sans finir : prolongée jusqu'au plafond, puis « pas de verdict »"
regler_run back '[{"conclusion": "failure", "jobs": {"quality": "failure"}, "log": "quality\tLint (ruff)\t2026Z E501"}, {"conclusion": "success"}]'
R0=$(nb_runs)
lance_24 CI_ADOPTER_ROUGE=1
verifier '[ $rc -eq 0 ] && grep -qE "CI : PR [0-9]+ : run $RUN_B déjà rouge sur la tête, adopté$" "$T/c24.log" && grep -q "run $RUN_B : jobs rouges relancés (CI_ADOPTER_ROUGE=1)" "$T/c24.log" && [ "$(relances back)" = failed ] && [ "$(nb_runs)" -eq "$R0" ] && grep -qE "CI : PR [0-9]+ \(back\) : success, run $RUN_B$" "$T/c24.log"' \
  "CI_ADOPTER_ROUGE=1 : run rouge adopté, jobs rouges relancés, vert"
regler_run back '[{"conclusion": "failure", "jobs": {"quality": "failure"}, "log": "quality\tLint (ruff)\t2026Z E501"}]'
echo '{"back": [{"conclusion": "failure", "jobs": {"quality": "failure"}, "log": "quality\tAnalyse Sonar\t2026Z ERROR Node.js process running out of memory"}, {"conclusion": "success"}]}' >"$T/ci24.json"
R0=$(nb_runs)
lance_24 GH_CI="$T/ci24.json"
verifier 'grep -qE "CI : PR [0-9]+ : run $RUN_B completed/failure sur la tête, pas adopté : réouverture" "$T/c24.log" && grep -qE "CI : PR [0-9]+ \(back\) rouverte sans ci-en-pause" "$T/c24.log" && [ "$(nb_runs)" -eq $((R0 + 1)) ] && grep -qE "run [0-9]+ déjà vert sur la tête, adopté" "$T/c24.log"' \
  "run rouge sans CI_ADOPTER_ROUGE : réouverture comme avant (le front vert reste adopté)"
verifier '[ $rc -eq 0 ] && grep -q "rouge sans rapport avec le code (run [0-9]* : Sonar côté serveur ou à court de mémoire" "$T/c24.log" && [ "$(relances back)" = failed ]' \
  "« Node.js process running out of memory » : rouge sans rapport avec le code, relancé une fois"
regler_run back '[{"conclusion": "failure", "jobs": {"quality": "failure"}, "log": "quality\tAnalyse Sonar\t2026Z ERROR Received Goaway"}, {"conclusion": "success"}]'
lance_24 CI_ADOPTER_ROUGE=1
verifier '[ $rc -eq 0 ] && grep -q "jobs rouges relancés (CI_ADOPTER_ROUGE=1)" "$T/c24.log" && [ "$(relances back)" = failed ]' \
  "run rouge adopté : une seule relance (la sienne), même pour un motif sans rapport avec le code"
regler_run back '[{"conclusion": "failure", "jobs": {"quality": "failure"}, "log": "quality\tAnalyse Sonar\t2026Z ERROR Received Goaway"}]'
echo '{"back": [{"conclusion": "failure", "jobs": {"quality": "failure"}, "log": "quality\tAnalyse Sonar\t2026Z ERROR Received Goaway"}, {"conclusion": "success"}]}' >"$T/ci24.json"
lance_24 GH_CI="$T/ci24.json"
verifier '[ $rc -eq 0 ] && grep -q "rouge sans rapport avec le code" "$T/c24.log" && [ "$(relances back)" = failed ]' "« Received Goaway » : rouge sans rapport avec le code, relancé une fois"
regler_run back '[{"status": "in_progress", "fini_a_la_liste": 2, "conclusion": "failure", "jobs": {"quality": "failure"}, "log": "quality\tSet up job\t2026Z CI-LOCALE-LOT-EN-COURS : feat/1.0.0-lot est une branche d un lot en cours"}, {"conclusion": "success"}]'
lance_24
verifier '[ $rc -eq 0 ] && grep -q "déjà en cours sur la tête, adopté" "$T/c24.log" && grep -q "rouge sans rapport avec le code" "$T/c24.log" && [ "$(relances back)" = failed ]' \
  "run adopté dont un job a été refusé pendant le démarrage de la relance (CI-LOCALE-LOT-EN-COURS) : relancé une fois"

echo
if [ "$ECHECS" -eq 0 ]; then echo "TOUT PASSE"; else echo "$ECHECS échec(s) ; journaux :"; tail -n 40 "$CHAINE" 2>/dev/null; tail -n 15 "${CHAINE_R:-/dev/null}" 2>/dev/null; tail -n 15 "${CHAINE_R2:-/dev/null}" 2>/dev/null; tail -n 30 "${CHAINE_CI:-/dev/null}" 2>/dev/null; fi
[ "$ECHECS" -eq 0 ]
