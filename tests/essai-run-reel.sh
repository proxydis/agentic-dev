#!/usr/bin/env bash
# Essai de run-reel.sh, sans Claude : un faux `claude` lit le cadre, dort 3 s et écrit sa section.
#   bash tests/essai-run-reel.sh      (sortie 0 = tout passe ; une dizaine de secondes)
set -uo pipefail
ICI=$(cd "$(dirname "$0")" && pwd)
RACINE=$(dirname "$ICI")
T=$(mktemp -d "${TMPDIR:-/tmp}/essai-run-reel-XXXXXX")
trap 'rm -rf "$T"' EXIT
ECHECS=0
verifier() { if eval "$1"; then echo "  ok   $2"; else echo "  ÉCHEC $2"; ECHECS=$((ECHECS + 1)); fi; }

mkdir -p "$T/bin" "$T/lot"
cat >"$T/bin/claude" <<'EOF'
#!/usr/bin/env bash
# faux claude : écrit « Section <titre> » dans le fichier que le cadre lui désigne ; ECHOUE dans la consigne : rc 3
p=$(cat)
grep -q ECHOUE <<<"$p" && exit 3
section=$(grep -o "N'écris ta section que dans \`[^\`]*\`" <<<"$p" | sed "s/.*\`\(.*\)\`/\1/")
titre=$(head -n 1 <<<"$p")
sleep 3
echo "## Section $titre" >"$section"
grep -q "MetGate : 10" <<<"$p" && echo "quota vu" >>"$section"
grep -q "Preuves scriptées déjà jouées par le lanceur" <<<"$p" && echo "scriptées vues" >>"$section"
echo "passe finie"
EOF
chmod +x "$T/bin/claude"
echo "back" >"$T/lot/step-REEL-back.md"
echo "front" >"$T/lot/step-REEL-front.md"
echo "# Preuves" >"$T/preuves.md"
export CLAUDE="$T/bin/claude" REEL_PARTAGE="MetGate : 10 consultations en tout"

echo "1. deux passes en parallèle, sections ajoutées aux preuves"
t0=$SECONDS
bash "$RACINE/run-reel.sh" "$T/lot" "$T/preuves.md" >/dev/null 2>&1
verifier '[ $? -eq 0 ]' "sortie 0"
verifier '[ $((SECONDS - t0)) -lt 6 ]' "passes simultanées (moins de 6 s pour deux passes de 3 s)"
verifier '[ "$(grep -c "^## Section" "$T/preuves.md")" -eq 2 ] && grep -n "" "$T/preuves.md" | grep -q "^[0-9]*:## Section back" && [ "$(grep -n "Section back" "$T/preuves.md" | cut -d: -f1)" -lt "$(grep -n "Section front" "$T/preuves.md" | cut -d: -f1)" ]' \
  "deux sections ajoutées, dans l'ordre des noms"
verifier 'grep -q "^# Preuves" "$T/preuves.md"' "le début du fichier des preuves est gardé"
verifier '[ "$(grep -c "quota vu" "$T/preuves.md")" -eq 2 ]' "ressources partagées citées dans le cadre de chaque passe"
verifier 'grep -q "step-REEL-front.md" "$T/lot/logs/reel-back.log" || grep -q "OK passe step-REEL-back.md" "$T/lot/logs/reel-chain.log"' "journal par passe et log de chaîne"

echo "2. une passe en échec : sortie 1, la section de l'autre ajoutée quand même"
echo "front ECHOUE" >"$T/lot/step-REEL-front.md"
echo "# Preuves" >"$T/preuves.md"
bash "$RACINE/run-reel.sh" "$T/lot" "$T/preuves.md" >/dev/null 2>&1
verifier '[ $? -eq 1 ]' "sortie 1"
verifier 'grep -q "ÉCHEC passe step-REEL-front.md : rc=3" "$T/lot/logs/reel-chain.log"' "échec écrit dans le log de chaîne"
verifier 'grep -q "Section back" "$T/preuves.md" && ! grep -q "Section front" "$T/preuves.md"' "section de la passe réussie ajoutée seule"

echo "3. consigne sans suffixe à côté du fichier des preuves reel.md : preuves intactes"
rm "$T/lot"/step-REEL-*.md
echo "unique" >"$T/lot/step-REEL.md"
printf '# Preuves r1 à r5\nligne précieuse\n' >"$T/lot/reel.md"
bash "$RACINE/run-reel.sh" "$T/lot" "$T/lot/reel.md" >/dev/null 2>&1
verifier '[ $? -eq 0 ] && grep -q "ligne précieuse" "$T/lot/reel.md" && grep -q "Section unique" "$T/lot/reel.md"' \
  "fichier des preuves gardé, section ajoutée"
verifier '[ -s "$T/lot/reel-sections/reel.md" ]' "section écrite dans reel-sections/"
SECTIONS_LIEN=$T/lot/reel-sections
rm -rf "$SECTIONS_LIEN"; mkdir -p "$T/autre"; ln -s "$T/autre" "$SECTIONS_LIEN"; echo "# Preuves" >"$T/autre/reel.md"
bash "$RACINE/run-reel.sh" "$T/lot" "$T/autre/reel.md" >/dev/null 2>&1
verifier '[ $? -eq 1 ] && grep -q "aurait le chemin du fichier des preuves" "$T/lot/logs/reel-chain.log" && grep -q "^# Preuves" "$T/autre/reel.md"' \
  "section au chemin du fichier des preuves : refusé, rien effacé"
rm -f "$SECTIONS_LIEN"

echo "4. aucune consigne : refusé"
rm -f "$T/lot"/step-REEL*.md
bash "$RACINE/run-reel.sh" "$T/lot" >/dev/null 2>&1
verifier '[ $? -eq 1 ] && grep -q "ABANDON : aucune consigne" "$T/lot/logs/reel-chain.log"' "sortie 1, abandon écrit"

# ---------------------------------------------------------------- listes scriptées d'abord
# Dépôts git locaux ; le faux lanceur des preuves (faux-run-lot/reel-lanceur) tient le rôle de ceux des dépôts.
for app in back front; do
  git init -q "$T/$app" && git -C "$T/$app" -c user.name=e -c user.email=e@e.test commit -q --allow-empty -m init
done
B=$(git -C "$T/back" rev-parse --short=8 HEAD); F=$(git -C "$T/front" rev-parse --short=8 HEAD)
export REEL_APPELS="$T/appels.log" REEL_SCENARIO="$T/scenario"
mkdir -p "$T/scr" "$REEL_SCENARIO"
cat >"$T/scr/lot.conf" <<EOF
REPO_BACK=$T/back
REPO_FRONT=$T/front
REEL_BACK_URL=https://preprod.example
REEL_FRONT_URL=https://front-x.example
REEL_ACCES=$T/acces.env
EOF
printf 'A1 A back 37 feat/1.0.0-lot release/1.0.0\nB1 B front 9 feat/1.0.0-lot release/1.0.0\n' >"$T/scr/etapes.txt"
for app in back front; do
  printf 'deploiement sortie2=attente | python3 %s attendre %s\nreel-%s apres=deploiement sortie2=attente | python3 %s lancer %s\n' \
    "$ICI/faux-run-lot/reel-lanceur" "$app" "$app" "$ICI/faux-run-lot/reel-lanceur" "$app" >"$T/scr/reel-$app.txt"
done
echo "front-M" >"$T/scr/step-REEL-front.md"
CHAINE_S=$T/scr/logs/reel-chain.log

echo "5. listes scriptées d'abord, puis la consigne des preuves que le script ne couvre pas"
echo "# Preuves" >"$T/preuves.md"; : >"$REEL_APPELS"
bash "$RACINE/run-reel.sh" "$T/scr" "$T/preuves.md" >/dev/null 2>&1
verifier '[ $? -eq 0 ]' "sortie 0"
verifier 'grep -qx "lancer back cartes=9,37 commit=$B commit_back=$B cible=preprod acces=$T/acces.env" "$REEL_APPELS" && grep -qx "lancer front cartes=9,37 commit=$F commit_back=$B cible=preprod acces=$T/acces.env" "$REEL_APPELS"' \
  "back puis front, cartes du dossier, commit du back = tête de REPO_BACK"
verifier 'grep -q "REEL : back : vert, tour 1, commit $B, 2 preuves, 0 rouges, 0 non jouées, rapport $T/scr/reel-scripte/back/rapport.md$" "$CHAINE_S" && grep -q "REEL : front : vert, tour 1, commit $F, 2 preuves" "$CHAINE_S"' \
  "lignes stables REEL ; rapports sous reel-scripte/ (le dossier de cycle-lot passe --reel)"
verifier '[ "$(grep -n "REEL : front : vert" "$CHAINE_S" | cut -d: -f1)" -lt "$(grep -n "passe step-REEL-front.md lancée" "$CHAINE_S" | cut -d: -f1)" ]' \
  "les listes avant la passe Claude"
verifier '[ "$(grep -n "Preuves en réel : back" "$T/preuves.md" | cut -d: -f1)" -lt "$(grep -n "Section front-M" "$T/preuves.md" | cut -d: -f1)" ]' \
  "fichier des preuves : rapports des listes, puis la section de la passe"
verifier 'grep -q "OK passe step-REEL-front.md" "$CHAINE_S" && grep -q "scriptées vues" "$T/preuves.md" && [ "$(grep -c "scriptées vues" "$T/preuves.md")" -eq 1 ]' \
  "passe Claude ensuite, son cadre nomme les preuves scriptées déjà jouées"

echo "6. liste rouge : sortie 1 ; liste non jouée : sortie 3, motif au log ; listes seules"
echo rouge >"$REEL_SCENARIO/back"; rm -f "$T/scr/step-REEL-front.md"
bash "$RACINE/run-reel.sh" "$T/scr" >/dev/null 2>&1
verifier '[ $? -eq 1 ] && grep -q "REEL : back : rouge, tour 1, commit $B, 2 preuves, 1 rouges" "$CHAINE_S"' "rouge : sortie 1, ligne REEL"
echo attente >"$REEL_SCENARIO/back"
bash "$RACINE/run-reel.sh" "$T/scr" >/dev/null 2>&1
verifier '[ $? -eq 3 ] && grep -q "REEL : back : non joué, tour 1, commit $B, 0 preuves" "$CHAINE_S" && grep -q "REEL : back : motif du non joué : attendre-commit : sortie 2, motif prealable/commit" "$CHAINE_S" && [ ! -e "$T/scr/reel-scripte/back/rapport.json" ]' \
  "non joué : sortie 3, motif, aucun rapport périmé laissé"
rm -f "$REEL_SCENARIO/back"

echo "7. front seul (pas de liste back) : commit du back lu sur /health"
mkdir -p "$T/bin2"
printf '#!/usr/bin/env bash\nprintf %s\n' "'{\"commit\":\"fedcba9876543210\"}'" >"$T/bin2/curl"; chmod +x "$T/bin2/curl"
rm -f "$T/scr/reel-back.txt"; : >"$REEL_APPELS"
PATH_LOT="$T/bin2:/usr/local/bin:/usr/bin:/bin" bash "$RACINE/run-reel.sh" "$T/scr" >/dev/null 2>&1
verifier '[ $? -eq 0 ] && grep -q "^lancer front cartes=9,37 commit=$F commit_back=fedcba98 " "$REEL_APPELS" && ! grep -q "lancer back" "$REEL_APPELS"' \
  "front joué contre le commit servi"

echo
[ "$ECHECS" -eq 0 ] && echo "TOUT PASSE" || echo "$ECHECS ÉCHEC(S)"
[ "$ECHECS" -eq 0 ]
