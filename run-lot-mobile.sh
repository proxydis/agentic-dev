#!/usr/bin/env bash
# run-lot-mobile.sh : lanceur des passes Claude Code d'un lot d'application mobile (lots M<x.y.z>, cycle-mobile).
# Mode d'emploi : mobile/CYCLE-MOBILE.md. Réglages de la machine : run-lot.conf à côté de ce script, le même que
# run-lot.sh (modèle : run-lot.example.conf, section « Lots mobiles »), ou le fichier désigné par RUN_LOT_CONFIG.
#
#   run-lot-mobile.sh <dossier du lot> pre|impl|fin|etat
#
# Même contrat que run-lot.sh, sans le modifier : une carte = une passe Claude, créneaux slots/creneau-{1..3}.lock
# PARTAGÉS avec lui (prise flock -n en boucle, copie de run-lot.sh:prendre_creneau et jobs_lourds_externes), SEUIL_MIO
# de mémoire disponible au départ de chaque passe, aucune CI pendant les passes (PR en brouillon + étiquette de pause,
# jamais de close/reopen), pas d'iPad, pas de build Xcode Cloud sauf si l'étape le demande. Lancé par le développeur
# dans une unit :
#   systemd-run --user --unit dev-<PREFIX>-impl -p MemoryHigh=1G --setenv=TRELLO_API_KEY --setenv=TRELLO_TOKEN \
#     -p ExecStopPost="<commande qui réveille l'agent>" bash ~/agentic-dev/run-lot-mobile.sh <dossier du lot> impl
#
# Fichiers du dossier du lot (exemple : exemple-lot-mobile/) :
#   lot.conf     VERSION=M1.2.0 REL=release/1.2.0 REPO_MOBILE=<clone du dev> PREFIX=m120 (m120r1 en reprise)
#                [DEPOT=<org/dépôt>] [MODELE=<modèle Claude>] [declare -A CARTE=([3]=<id Trello>)] [APPLI_C=android|ios]
#   etapes.txt   <id> <voie A|B|C> <carte> [apres=<id>] [xcode=<n>]   (A = ios, B = commun, C = android ou outillage)
#   step-<id>.md, card-<carte>.md, arbitrages.md, common-mobile.md (facultatifs sauf step-<id>.md)
# Sorties : <dossier>/logs/ (journaux des passes, faites.txt, ok.txt), <dossier>/pause-quota.json (limite de Claude),
# <dossier>/passe-prete (fin verte : lu par le relais pour le réveil ciblé). Ces deux marques sont aussi copiées dans le
# dossier du cycle, <CYCLE_MOBILE_BASE>/cycles/<VERSION>/, s'il existe : une passe lancée depuis un dossier de reprise
# (correction) reste vue par cycle-mobile. Dernière ligne de `fin` verte :
#   PASSE : cycle-mobile passe <v> --vers <relecteur> --message "…"
set -uo pipefail

LOT=$(realpath "${1:?dossier du lot}")
MODE=${2:?pre, impl, fin ou etat}
HERE=$(dirname "$(realpath "$0")")

# Créneaux (run-lot.sh:jobs_lourds_externes, ci-runner/debut-job.sh:jobs_lourds_externes, data-job.sh) : une unit
# dont UN processus du cgroup porte « run-lot.sh » dans sa ligne de commande n'est pas recomptée, elle tient déjà son
# créneau par flock. On se ré-exécute sous ce nom (argv[0] de bash, binaire ELF : exec -a tient) ; la passe, dans sa
# propre unit, garde un bash parent qui porte la même marque (voir passe_claude). Les parties mécaniques écrivent
# slots/{meca,ci-locale}.qui au format exact du web (« <pid> <début> partie-mecanique <PREFIX> <étape> »), pid d'un
# processus qui porte la marque : debut-job.sh:tenu_par_ci les reconnaît et attend comme pour un lot web.
if [ -z "${RUN_LOT_MOBILE_MARQUE:-}" ]; then
  export RUN_LOT_MOBILE_MARQUE=1
  exec -a "run-lot.sh(mobile)" bash "$0" "$@"
fi

# shellcheck source=/dev/null
[ -f "${RUN_LOT_CONFIG:-$HERE/run-lot.conf}" ] && . "${RUN_LOT_CONFIG:-$HERE/run-lot.conf}"
[ -f "$LOT/lot.conf" ] || { echo "lot.conf absent dans $LOT" >&2; exit 2; }
# shellcheck disable=SC1091
. "$LOT/lot.conf"
: "${VERSION:?}" "${REL:?}" "${REPO_MOBILE:?}" "${PREFIX:?}"
declare -p CARTE >/dev/null 2>&1 || declare -A CARTE=()
[[ $VERSION =~ ^M[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "VERSION « $VERSION » : M<x.y.z>" >&2; exit 2; }
# préfixe collé (m120) si chaque composant de la version tient en un chiffre, joint par des tirets sinon
# (M1.11.1 -> m1-11-1, M1.1.11 -> m1-1-11 : plus de collision), comme cycle-mobile:prefixe_de
[[ $PREFIX =~ ^m([0-9]{3}|[0-9]+-[0-9]+-[0-9]+)(r[0-9]+)?$ ]] \
  || { echo "PREFIX « $PREFIX » : m120, m120r1, m1-11-1 ou m1-11-1r1 (minuscules)" >&2; exit 2; }
MODELE=${MODELE:-}  # vide : le modèle par défaut de Claude Code
LOGS=${LOGS:-$LOT/logs}
SLOTS=${SLOTS:-$HERE/slots}
MAX_VOIES=${MAX_VOIES:-3}
SEUIL_MIO=${SEUIL_MIO:-2560}
CLAUDE=${CLAUDE:-claude}
SYSTEMD_RUN=${SYSTEMD_RUN:-systemd-run}
SYSTEMCTL=${SYSTEMCTL:-systemctl}
GH=${GH:-gh}
CURL=${CURL:-curl}
FIN_MECA=${FIN_MECA:-${MECA:-$HERE/fin-mecanique.sh}}
LISTES_MECA=${LISTES_MECA:-$HERE/mobile}
MAX_CORRECTIONS_FIN=${MAX_CORRECTIONS_FIN:-2}
PAS_S=${PAS_S:-60}
MECA_PAS_S=${MECA_PAS_S:-10}
TRELLO_API=${TRELLO_API:-https://api.trello.com/1}
LISTE_WAITING=${TRELLO_LISTE_ATTENTE:-}  # listes Trello « Waiting for review » et « Work in progress », comme run-lot.sh
LISTE_WIP=${TRELLO_LISTE_WIP:-}
DEPOT=${DEPOT:-${DEPOT_MOBILE:-}}
[ -n "$DEPOT" ] || { echo "DEPOT (<org/dépôt> GitHub) absent : le poser dans lot.conf, ou DEPOT_MOBILE dans run-lot.conf" >&2; exit 2; }
PAUSE=${PAUSE_CI:-ci-en-pause}
# Identifiants des agents : préfixe des units des passes (celui que cherche cycle-mobile), destinataire de la main
AGENT_DEV=${AGENT_DEV:-dev}
AGENT_REV=${AGENT_REV:-relecteur}
AGENTS_RE=${AGENTS_RE:-'^(dev|relecteur)[-0-9]'}
NOM_DEV=${NOM_DEV:-"l'agent développeur"}
GRILLE=${GRILLE:-$HERE/GRILLE-REVUE.md}
GRILLE_MOBILE=${GRILLE_MOBILE:-$HERE/mobile/GRILLE-MOBILE.md}
# Consigne des tests ciblés, reprise telle quelle dans le cadre de chaque passe
TESTS_CIBLES=${TESTS_CIBLES:-"\`cargo test -p <crate> <filtre>\`, \`swift test --filter <test>\` sous Linux, tests JVM ciblés (\`gradlew :<module>:test --tests …\`)"}
export CARGO_BUILD_JOBS=${CARGO_BUILD_JOBS:-4}
export PATH="${PATH_LOT:-$PATH}"
mkdir -p "$LOGS" "$SLOTS"
CHAIN=$LOGS/$PREFIX-$MODE-chain.log
# unit du lanceur (vide hors unit) ; RUN_LOT_MOBILE_SELF la fixe pour les bancs d'essai
SELF=${RUN_LOT_MOBILE_SELF-$(sed -n 's#.*/app.slice/\([^/]*\.service\).*#\1#p' /proc/self/cgroup 2>/dev/null)}
# Motifs de limite de Claude (ex. « You've hit your weekly limit »),
# ancrés en début de ligne, et cherchés seulement après une passe en échec : une passe qui parle de quota n'arrête rien
CYCLE_DIR=${CYCLE_MOBILE_BASE:-$HERE/mobile}/cycles/$VERSION
RE_QUOTA="^[[:space:]]*(Claude AI usage limit reached|you'?ve hit your (weekly |session |daily |5-hour )?(usage )?limit|usage limit reached|(weekly|5-hour) limit (reached|exceeded))"

note() { echo "$(date -Is) $*" | tee -a "$CHAIN" >&2; }

voie_nom() { case $1 in A) echo ios ;; B) echo commun ;; C) echo "${APPLI_C:-android}" ;; *) return 1 ;; esac; }
appli_liste() { case $1 in A) echo ios ;; B) echo commun ;; C) echo "${APPLI_C:-android}" ;; esac; }
# feat/M120-lot-<voie> (un seul M, chiffres du préfixe ensuite) ; la reprise
# m120r1 garde la branche du lot ; m1-11-1 donne feat/M1-11-1-lot-<voie>
branche_de() { local p=${PREFIX%%r*}; echo "feat/M${p#m}-lot-$(voie_nom "$1")"; }
wt_de() { echo "${REPO_MOBILE}-wt-${PREFIX}-$(voie_nom "$1")"; }

# ---------------------------------------------------------------- créneaux (copie de run-lot.sh)

job_lourd() {
  local u f procs
  u=$(id -u)
  f=/sys/fs/cgroup/user.slice/user-$u.slice/user@$u.service/app.slice/$1/cgroup.procs
  [ -r "$f" ] || return 1
  procs=$(cat "$f" | xargs -r ps -o comm= -p 2>/dev/null | grep -vxE 'bash|sh|sleep|gh|systemctl|systemd-run|timeout|grep|awk|sed|jq|date|tail|cat|comm|find|sort|xargs|ls|openclaw|curl|python3|flock|git|ssh')
  [ -n "$procs" ]
}
jobs_lourds_externes() {
  local u n=0
  for u in $($SYSTEMCTL --user list-units '*.service' --state=active --no-legend --plain 2>/dev/null | awk '{print $1}' \
             | grep -E "$AGENTS_RE" | grep -vx "${SELF:-//}"); do
    cat "/sys/fs/cgroup/user.slice/user-$(id -u).slice/user@$(id -u).service/app.slice/$u/cgroup.procs" 2>/dev/null \
      | xargs -r -I{} cat /proc/{}/cmdline 2>/dev/null | tr '\0' ' ' | grep -q 'run-lot\.sh' && continue
    case $u in *-data-*) n=$((n + MAX_VOIES)); continue ;; esac
    job_lourd "$u" && n=$((n + 1))
  done
  echo "$n"
}
prendre_creneau() {
  local n=0 i ext dispo
  while :; do
    ext=$(jobs_lourds_externes)
    for ((i = 1; i <= MAX_VOIES - ext; i++)); do
      exec {FD_SLOT}>"$SLOTS/creneau-$i.lock"
      if flock -n "$FD_SLOT"; then
        dispo=$(awk '/MemAvailable/ {print int($2/1024)}' /proc/meminfo)
        if [ "$dispo" -ge "$SEUIL_MIO" ]; then note "créneau $i pris, mémoire OK : $dispo Mio"; return 0; fi
        flock -u "$FD_SLOT"; exec {FD_SLOT}>&-
        [ $((n % 10)) -eq 0 ] && note "attente mémoire : $dispo Mio (seuil $SEUIL_MIO)"
        break
      fi
      exec {FD_SLOT}>&-
    done
    n=$((n + 1))
    [ "$n" -ge 360 ] && { note "ABANDON : aucun créneau ou mémoire insuffisante depuis 6 h"; return 1; }
    [ $((n % 15)) -eq 1 ] && note "attente d'un créneau Claude ($ext job(s) lourd(s) extérieur(s), $MAX_VOIES créneaux)"
    sleep "$PAS_S"
  done
}
rendre_creneau() { [ -n "${FD_SLOT:-}" ] && { flock -u "$FD_SLOT"; exec {FD_SLOT}>&-; }; FD_SLOT=; }

# verrous de la partie mécanique, partagés avec le web (copie de run-lot.sh:prendre_meca_machine)
prendre_meca() {
  local n=0
  exec {FD_MECA}>"$SLOTS/meca.lock"
  until flock -n "$FD_MECA"; do n=$((n + 1)); [ "$n" -ge $((21600 / MECA_PAS_S)) ] && return 1; sleep "$MECA_PAS_S"; done
  echo "$BASHPID $(date +%s) partie-mecanique $PREFIX $1" >"$SLOTS/meca.qui"
  exec {FD_CI}>"$SLOTS/ci-locale.lock"
  until flock -n "$FD_CI"; do n=$((n + 1)); [ "$n" -ge $((21600 / MECA_PAS_S)) ] && { rendre_meca; return 1; }; sleep "$MECA_PAS_S"; done
  echo "$BASHPID $(date +%s) partie-mecanique $PREFIX $1" >"$SLOTS/ci-locale.qui"
}
rendre_meca() {  # copie de run-lot.sh:rendre_meca_machine : marque effacée (rm -f) seulement si elle est encore la nôtre
  local f
  for f in meca ci-locale; do
    [ "$(cut -d' ' -f1 "$SLOTS/$f.qui" 2>/dev/null)" = "$BASHPID" ] && grep -q ' partie-mecanique ' "$SLOTS/$f.qui" \
      && rm -f "$SLOTS/$f.qui"
  done
  [ -n "${FD_CI:-}" ] && { flock -u "$FD_CI"; exec {FD_CI}>&-; FD_CI=; }
  [ -n "${FD_MECA:-}" ] && { flock -u "$FD_MECA"; exec {FD_MECA}>&-; FD_MECA=; }
}

# ---------------------------------------------------------------- Trello, PR, CI en pause

trello_liste() {  # <carte> <idList>
  local id=${CARTE[$1]:-}
  [ -n "$2" ] || return 0  # liste non réglée (run-lot.conf) : aucune carte n'est déplacée
  [ -n "$id" ] || { note "Trello : carte $1 sans identifiant dans lot.conf (CARTE), non déplacée"; return 0; }
  [ -n "${TRELLO_API_KEY:-}" ] && [ -n "${TRELLO_TOKEN:-}" ] || { note "Trello : clés absentes, carte $1 non déplacée"; return 0; }
  "$CURL" -s -o /dev/null -w '%{http_code}' -m 30 -X PUT \
    "$TRELLO_API/cards/$id?idList=$2&pos=bottom&key=$TRELLO_API_KEY&token=$TRELLO_TOKEN" | grep -q '^200$' \
    || note "Trello : ÉCHEC du déplacement de la carte $1"
}

pr_de() {  # numéro de la PR ouverte de la branche vers la release, ou vide
  "$GH" pr list -R "$DEPOT" --head "$1" --base "$REL" --state open --json number --jq '.[0].number // empty' 2>/dev/null
}

ci_pause() {  # <voie> : PR en brouillon + ci-en-pause, runs en cours annulés ; jamais de close/reopen
  local br n r
  br=$(branche_de "$1"); n=$(pr_de "$br")
  [ -n "$n" ] || return 0
  "$GH" pr edit "$n" -R "$DEPOT" --add-label "$PAUSE" >/dev/null 2>&1 || note "PR $n : étiquette $PAUSE non posée"
  "$GH" pr ready "$n" -R "$DEPOT" --undo >/dev/null 2>&1 || true
  for r in $("$GH" run list -R "$DEPOT" --branch "$br" --event pull_request --json databaseId,status \
               --jq '.[] | select(.status != "completed") | .databaseId' 2>/dev/null); do
    "$GH" run cancel "$r" -R "$DEPOT" >/dev/null 2>&1 && note "PR $n : run $r annulé (pas de CI pendant les passes)"
  done
}

ouvrir_pr() {  # <voie> : une PR par voie vers la release, en brouillon, avec ci-en-pause
  local br n
  br=$(branche_de "$1"); n=$(pr_de "$br")
  if [ -z "$n" ]; then
    if "$GH" pr create -R "$DEPOT" --draft --base "$REL" --head "$br" --label "$PAUSE" \
         --title "$VERSION : voie $(voie_nom "$1")" --body "Lot mobile $VERSION, voie $(voie_nom "$1") (run-lot-mobile.sh)." \
         >>"$CHAIN" 2>&1; then
      note "PR de la voie $1 ouverte en brouillon avec $PAUSE"
    else
      note "ÉCHEC de l'ouverture de la PR de la voie $1"
    fi
  else
    ci_pause "$1"
  fi
}

# gestes git sérialisés sur le dépôt partagé par les worktrees (copie de run-lot.sh:git_seul) : deux voies qui créent
# leur worktree ou font fetch en même temps se disputent .git/config et les refs
git_seul() { flock "$LOGS/$PREFIX-git.lock" "$@"; }

preparer_wt() {  # <voie>
  local wt br
  wt=$(wt_de "$1"); br=$(branche_de "$1")
  exec {FD_GIT}>"$LOGS/$PREFIX-git.lock"; flock "$FD_GIT"
  preparer_wt_seul "$wt" "$br"; local r=$?
  flock -u "$FD_GIT"; exec {FD_GIT}>&-
  return $r
}

preparer_wt_seul() {  # <worktree> <branche>, sous le verrou git
  local wt=$1 br=$2
  git -C "$REPO_MOBILE" fetch -q origin >>"$CHAIN" 2>&1 || true
  if [ ! -d "$wt" ]; then
    if git -C "$REPO_MOBILE" rev-parse -q --verify "refs/remotes/origin/$br" >/dev/null; then
      git -C "$REPO_MOBILE" worktree add -q -B "$br" "$wt" "origin/$br" >>"$CHAIN" 2>&1
    else
      git -C "$REPO_MOBILE" worktree add -q -B "$br" "$wt" "origin/$REL" >>"$CHAIN" 2>&1
    fi
  fi
  [ -d "$wt" ] || { note "ÉCHEC : worktree $wt"; return 1; }
  git -C "$wt" checkout -q "$br" 2>>"$CHAIN" || return 1
}

# ---------------------------------------------------------------- une passe Claude

# Copie d'une marque (pause-quota.json, passe-prete) dans le dossier du cycle s'il existe ; jamais créé ici
copie_cycle() { [ -d "$CYCLE_DIR" ] && cp -f "$1" "$CYCLE_DIR/$(basename "$1").tmp" && mv -f "$CYCLE_DIR/$(basename "$1").tmp" "$CYCLE_DIR/$(basename "$1")"; return 0; }

quota_vu() {  # <log> <étape> : la passe a buté sur une limite de Claude ; écrit pause-quota.json
  local ligne reprise
  ligne=$(grep -iEm1 "$RE_QUOTA" "$1" 2>/dev/null) || return 1
  # un seul analyseur de l'heure de reprise, celui de cycle-mobile (heure_reprise), chargé depuis le
  # fichier voisin ; absent ou en erreur : reprise null, que cycle-mobile relit dans le motif
  reprise=$(python3 -I -c '
import datetime as dt, importlib.machinery, importlib.util, sys
ld = importlib.machinery.SourceFileLoader("cycle_mobile", sys.argv[1])
s = importlib.util.spec_from_loader("cycle_mobile", ld); m = importlib.util.module_from_spec(s); ld.exec_module(m)
t = m.heure_reprise(sys.argv[2], dt.datetime.now().astimezone())
print(t.isoformat(timespec="seconds") if t else "")' "$HERE/cycle-mobile" "$ligne" 2>/dev/null)
  python3 -I -c 'import json, sys; open(sys.argv[1] + ".tmp", "w").write(json.dumps({"reprise": sys.argv[2] or None, "motif": sys.argv[3][:300], "etape": sys.argv[4], "id": sys.argv[5]}, ensure_ascii=False))' \
    "$LOT/pause-quota.json" "$reprise" "$ligne" "$2" "$PREFIX-$2-$(date +%s%N)" && mv -f "$LOT/pause-quota.json.tmp" "$LOT/pause-quota.json"
  copie_cycle "$LOT/pause-quota.json"
  note "PAUSE-QUOTA : étape $2 non notée faite, arrêt propre ; reprise ${reprise:-illisible} ; motif : $ligne"
  return 0
}

cadre() {  # <mode> <voie> <xcode>
  cat <<EOF

## Cadre d'exécution (run-lot-mobile.sh, lot $VERSION) — prime sur tout le reste
- Une carte = une passe. Travaille dans ce worktree, sur la branche \`$(branche_de "$2")\`, PR vers \`$REL\`.
- Tests CIBLÉS seulement : $TESTS_CIBLES ; CARGO_BUILD_JOBS=$CARGO_BUILD_JOBS.
- AUCUNE CI : la PR est en brouillon avec \`$PAUSE\` ; ne la rends pas prête, ne retire pas l'étiquette, jamais de
  close/reopen, pas de \`gh workflow run\`. Le relais libère la CI au \`cycle-mobile passe\`.
- Xcode Cloud : $( [ "${3:-0}" -gt 0 ] && echo "au plus $3 build(s), par l'outil du dépôt, et seulement si un test ne se joue pas sous Linux" || echo "AUCUN build dans cette passe" ).
- iPad : interdit (ni commande USB, ni son verrou, ni la file du veilleur). Le relais met le banc en file.
- Aucun sous-agent ni processus en arrière-plan qui survive à la passe. Commit et push avant de finir.
EOF
  [ "$1" = RELECTURE ] && cat <<EOF
- Passe de RELECTURE : relis le diff de la voie depuis \`origin/$REL\` avec $GRILLE
  et $GRILLE_MOBILE ; corrige ce que tu trouves, pousse.
EOF
  [ "$1" = CORRECTION ] && cat <<EOF
- Passe de CORRECTION de la partie mécanique : corrige les rouges du rapport ci-dessous à la racine, sans assouplir
  aucun test, aucune règle de lint ou de qualité.
EOF
  return 0
}

passe_claude() {  # <id> <voie> <prompt> <log> : une unit <dev>-<PREFIX>-p-<id> par passe (units_actives du relais)
  local id=$1 wt rc unit
  # « -p- » sépare les passes du lanceur (<dev>-<PREFIX>-impl, -fin, -pre) : une étape nommée impl ne donne pas une
  # unit déjà prise
  wt=$(wt_de "$2"); unit="$AGENT_DEV-$PREFIX-p-$(echo "$id" | tr 'A-Z_' 'a-z-')"
  # la passe vit dans sa propre unit ; liée à l'unit du lanceur (BindsTo, After), elle est arrêtée avec
  # lui (systemctl stop, MemoryMax, arrêt du lot) au lieu de survivre orpheline, sans créneau, invisible du web.
  # Lanceur hors unit (SELF vide) : sans ces propriétés.
  local lien=()
  [ -n "${SELF:-}" ] && lien=(-p "BindsTo=$SELF" -p "After=$SELF")
  echo "=== début $(date -Is) $unit ===" >>"$4"
  # le bash de l'unit ne fait PAS exec ; il reste le parent de claude avec « run-lot.sh:mobile-passe »
  # dans sa ligne de commande ($0). jobs_lourds_externes (run-lot.sh, debut-job.sh, data-job.sh) lit les lignes de
  # commande de TOUS les processus du cgroup : la passe ne compte pas en plus du créneau flock que tient le lanceur.
  # (exec -a sur claude ne suffirait pas : claude réécrit son titre de processus.) Chemins passés en arguments.
  # shellcheck disable=SC2016  # le script de bash -c est entre apostrophes exprès : ses $1… sont ceux de bash -c
  "$SYSTEMD_RUN" --user --unit "$unit" --collect --wait --quiet -p MemoryHigh=6G -p MemoryMax=7G "${lien[@]}" \
    --working-directory "$wt" --setenv "PATH=$PATH" --setenv "CARGO_BUILD_JOBS=$CARGO_BUILD_JOBS" \
    --setenv "CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS=0" \
    /bin/bash -c 'm=(); [ "$2" = - ] || m=(--model "$2"); "$1" --permission-mode bypassPermissions --print "${m[@]}" <"$3" >>"$4" 2>&1; r=$?; exit "$r"' \
    run-lot.sh:mobile-passe "$CLAUDE" "${MODELE:--}" "$3" "$4"
  rc=$?
  echo "=== fin $(date -Is) rc=$rc ===" >>"$4"
  return $rc
}

etape() {  # <id> <voie> <carte> <mode> <xcode> [rapport]
  local id=$1 voie=$2 carte=$3 mode=$4 xcode=$5 rapport=${6:-} wt br prompt log rc loc dist essai
  wt=$(wt_de "$voie"); br=$(branche_de "$voie")
  prompt=$LOGS/$PREFIX-$id.prompt.md; log=$LOGS/$PREFIX-$id.log
  {
    cat "$LOT/step-$id.md" 2>/dev/null || { [ "$mode" != IMPL ] && echo "# Étape $id ($mode), voie $(voie_nom "$voie")"; }
    [ "$carte" != - ] && cat "$LOT/card-$carte.md" 2>/dev/null
    cat "$LOT/arbitrages.md" "$LOT/common-mobile.md" 2>/dev/null
    [ -n "$rapport" ] && { echo; echo "## Rapport de la partie mécanique"; cat "$rapport"; }
    cadre "$mode" "$voie" "$xcode"
  } >"$prompt"
  [ -s "$LOT/step-$id.md" ] || [ "$mode" != IMPL ] || { note "ÉCHEC $id : step-$id.md absent"; return 1; }
  prendre_creneau || return 2
  for essai in 1 2; do
    preparer_wt "$voie" || { rendre_creneau; return 1; }
    passe_claude "$id" "$voie" "$prompt" "$log"; rc=$?
    if [ "$rc" -ne 0 ] && quota_vu "$log" "$id"; then rendre_creneau; return 3; fi
    git_seul git -C "$wt" fetch -q origin 2>>"$CHAIN"
    loc=$(git -C "$wt" rev-parse "refs/heads/$br" 2>/dev/null); dist=$(git -C "$wt" rev-parse "refs/remotes/origin/$br" 2>/dev/null)
    if [ "$rc" -eq 0 ] && [ -n "$dist" ] && [ "$loc" = "$dist" ]; then
      rendre_creneau
      note "OK étape $id : $br poussée en ${dist:0:7}"
      echo "$id" >>"$LOGS/$PREFIX-ok.txt"
      ouvrir_pr "$voie"
      [ "$carte" != - ] && [ "$mode" = IMPL ] && trello_liste "$carte" "$LISTE_WAITING"
      return 0
    fi
    note "ÉCHEC étape $id essai $essai : rc=$rc local=${loc:0:7} origin=${dist:0:7}"
  done
  rendre_creneau; return 1
}

# ---------------------------------------------------------------- modes

lignes_etapes() { grep -vE '^[[:space:]]*(#|$)' "$LOT/etapes.txt"; }

voie_impl() {  # <voie> : étapes de la voie dans l'ordre, apres=<id> attendu
  local v=$1 id voie carte opts apres xcode r
  while read -r id voie carte opts; do
    [ "$voie" = "$v" ] || continue
    grep -qx "$id" "$LOGS/$PREFIX-ok.txt" 2>/dev/null && continue
    [ -f "$LOT/NE-PAS-LANCER" ] && { note "NE-PAS-LANCER : arrêt avant $id"; return 1; }
    apres=$(sed -n 's/.*apres=\([^ ]*\).*/\1/p' <<<"$opts"); xcode=$(sed -n 's/.*xcode=\([0-9]*\).*/\1/p' <<<"$opts")
    if [ -n "$apres" ]; then
      until grep -qx "$apres" "$LOGS/$PREFIX-ok.txt" 2>/dev/null; do
        grep -qx "$apres" "$LOGS/$PREFIX-faites.txt" 2>/dev/null && { note "$id sautée : $apres en échec"; continue 2; }
        sleep "$PAS_S"
      done
    fi
    [ "$carte" != - ] && trello_liste "$carte" "$LISTE_WIP"
    etape "$id" "$v" "$carte" IMPL "${xcode:-0}"; r=$?
    [ "$r" -eq 3 ] && return 3
    [ "$r" -eq 2 ] && return 2
    echo "$id" >>"$LOGS/$PREFIX-faites.txt"
    [ "$r" -eq 0 ] || return 1
  done < <(lignes_etapes)
  return 0
}

voies_du_lot() { lignes_etapes | awk '{print $2}' | sort -u | grep -E '^[ABC]$'; }

mode_impl() {
  local v pids=() rcs=0 r
  for v in $(voies_du_lot); do ci_pause "$v"; done
  for v in $(voies_du_lot); do voie_impl "$v" & pids+=($!); done
  for r in "${pids[@]}"; do wait "$r" || rcs=$?; done
  note "##### $PREFIX impl terminé : rc=$rcs"
  [ "$rcs" -eq 0 ] && note "Ensuite : run-lot-mobile.sh $LOT fin"
  return "$rcs"
}

fin_voie() {  # <voie> : relecture, partie mécanique, corrections ciblées (2 au plus)
  local v=$1 wt liste j rapport r tour
  wt=$(wt_de "$v")
  liste=$LISTES_MECA/fin-mecanique-$(appli_liste "$v").txt
  [ -f "$liste" ] || { note "ÉCHEC FIN-$v : liste $liste absente"; return 1; }
  if ! grep -qx "FIN-$v" "$LOGS/$PREFIX-ok.txt" 2>/dev/null; then
    etape "FIN-$v" "$v" - RELECTURE 0; r=$?
    [ "$r" -eq 0 ] || return "$r"
  fi
  for tour in $(seq 1 $((MAX_CORRECTIONS_FIN + 1))); do
    j=$LOGS/$PREFIX-FIN-$v-meca-$tour; rapport=$j.md
    prendre_meca "FIN-$v" || { note "FIN-$v : verrous mécaniques indisponibles depuis 6 h"; return 2; }
    prendre_creneau || { rendre_meca; return 2; }
    preparer_wt "$v" || { rendre_creneau; rendre_meca; return 1; }
    "$FIN_MECA" "mobile-$(appli_liste "$v")" "$wt" "origin/$REL" "$j" "$liste" >"$rapport" 2>>"$CHAIN"; r=$?
    rendre_creneau; rendre_meca
    case $r in
      0) note "FIN-$v : partie mécanique VERTE ($rapport)"; return 0 ;;
      2|3|4) note "FIN-$v : partie mécanique non jouée ou délai (code $r, $rapport)"; return 1 ;;
    esac
    [ "$tour" -gt "$MAX_CORRECTIONS_FIN" ] && break
    note "FIN-$v : ROUGE ($rapport), passe de correction $tour/$MAX_CORRECTIONS_FIN"
    etape "FIN-$v-c$tour" "$v" - CORRECTION 0 "$rapport"; r=$?
    [ "$r" -eq 3 ] && return 3
    [ "$r" -eq 0 ] || return 1
  done
  note "FIN-$v : encore ROUGE après $MAX_CORRECTIONS_FIN corrections : la main reste à $NOM_DEV"
  return 1
}

mode_fin() {
  local v pids=() rcs=0 r
  rm -f "$LOT/passe-prete" "$CYCLE_DIR/passe-prete"
  for v in $(voies_du_lot); do fin_voie "$v" & pids+=($!); done
  for r in "${pids[@]}"; do wait "$r" || rcs=$?; done
  if [ "$rcs" -eq 0 ]; then
    date -Is >"$LOT/passe-prete"
    copie_cycle "$LOT/passe-prete"
    note "##### $PREFIX fin VERTE"
    echo "PASSE : cycle-mobile passe $VERSION --vers $AGENT_REV --message \"<bilan du lot : cartes, arbitrages, preuves>\""
  else
    note "##### $PREFIX fin : rc=$rcs (voir $CHAIN)"
  fi
  return "$rcs"
}

mode_pre() {
  [ -s "$LOT/step-pre.md" ] || { note "pre : step-pre.md absent"; return 1; }
  local v
  v=$(voies_du_lot | head -1); v=${v:-A}
  etape pre "$v" - PRE 0
}

mode_etat() {
  local v
  echo "Lot $VERSION ($PREFIX), release $REL"
  for v in $(voies_du_lot); do
    echo "Voie $v ($(voie_nom "$v")) : branche $(branche_de "$v"), worktree $(wt_de "$v"), PR $(pr_de "$(branche_de "$v")" || echo '?')"
  done
  echo "Étapes réussies : $(tr '\n' ' ' 2>/dev/null <"$LOGS/$PREFIX-ok.txt")"
  [ -f "$LOT/pause-quota.json" ] && echo "Pause-quota : $(cat "$LOT/pause-quota.json")"
  [ -f "$LOT/passe-prete" ] && echo "fin verte le $(cat "$LOT/passe-prete")"
  return 0
}

rm -f "$LOT/pause-quota.json.tmp"
case $MODE in
  pre) mode_pre ;;
  impl) mode_impl ;;
  fin) mode_fin ;;
  etat) mode_etat ;;
  *) echo "mode « $MODE » : pre, impl, fin ou etat" >&2; exit 2 ;;
esac
r=$?
[ "$r" -eq 3 ] && { note "##### $PREFIX arrêté proprement : pause-quota"; exit 0; }
exit "$r"
