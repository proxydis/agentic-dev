#!/usr/bin/env bash
# run-lot.sh : lanceur d'un lot de cartes pour un agent de développement, en passes Claude Code non interactives.
# Mode d'emploi : README.md. Réglages de la machine : run-lot.conf à côté de ce script (modèle : run-lot.example.conf),
# ou le fichier désigné par RUN_LOT_CONFIG.
#
#   run-lot.sh <dossier-du-lot> pre    phase PRE seule (études, mesures, questions d'arbitrage), puis s'arrête
#   run-lot.sh <dossier-du-lot> impl   voies A, B et C en parallèle, preuves en réel de fin de voie si le lot les
#                                      demande (REEL_FIN_DE_VOIE=1), phase FIN (fusion, relecture, puis suite
#                                      complète et contrôles joués en script, sans Claude), puis CI des PR du
#                                      lot, une fois, sur leurs têtes finales, puis, CI verte et REEL_FIN_DE_VOIE=1,
#                                      rejeu final de toutes les preuves en réel sur ces têtes (sans correction)
#   run-lot.sh <dossier-du-lot> reel-final   ce rejeu final seul, à la demande (run-reel.sh --deployer : rejeu
#                                      reporté faute de préprod libre, ou demandé pour une revue)
#
# Le dossier du lot contient lot.conf, etapes.txt, step-<nom>.md, card-<nn>.md, arbitrages.md,
# common-back.md, common-front.md (et common-<suffixe de branche>.md s'il le faut).
# Ligne d'etapes.txt :  <nom> <phase> <repo> <cartes|-> <branche> <base> [opt] [rejeu]   (options dans n'importe quel ordre)
#   opt   : une passe qui ne pousse rien est acceptée ; rejeu : carte soumise à la règle « scénario de rejeu »
#   (README) : `impl` refuse de démarrer sans <lot>/etudes/rejeu-<carte>.md non vide, écrit en PRE.
#   phase = PRE | A | B | C | FIN ; une étape FUSION (nom commençant par FUSION) fusionne la branche d'une voie
#   (-vB, -vC) dans celle du lot, la résolution des conflits passant par Claude si git n'y arrive pas seul.
#   Une étape FIN sans carte est la fin d'une application : relecture par Claude si step-<nom>.md existe, puis
#   partie mécanique (fin-mecanique.sh), puis une passe de correction seulement s'il y a du rouge.
set -uo pipefail

LOT=$(realpath "${1:?dossier du lot}")
MODE=${2:?pre, impl ou reel-final}
HERE=$(dirname "$(realpath "$0")")
# shellcheck source=/dev/null
[ -f "${RUN_LOT_CONFIG:-$HERE/run-lot.conf}" ] && source "${RUN_LOT_CONFIG:-$HERE/run-lot.conf}"
# shellcheck source=/dev/null
source "$LOT/lot.conf"
: "${VERSION:?}" "${REL:?}" "${PREFIX:?}" "${REPO_BACK:?}" "${REPO_FRONT:?}" "${LOGS:?}"
declare -p CARTE >/dev/null 2>&1 || declare -A CARTE=()
# Au plus MAX_VOIES passes Claude Code à la fois, SEUIL_MIO de mémoire disponible exigés au démarrage de chaque passe.
# À trois voies, chaque voie n'a que WORKERS_3VOIES workers de tests ciblés.
MAX_VOIES=${MAX_VOIES:-3}
SEUIL_MIO=${SEUIL_MIO:-2560}
WORKERS_VOIE=${WORKERS_VOIE:-4}
WORKERS_3VOIES=${WORKERS_3VOIES:-2}
# Fin de lot : WORKERS_FIN workers pour la suite complète (trop de workers font passer la machine en swap, et la suite
# dure plus longtemps qu'avec moins) ; partie mécanique jouée en script par MECA (MECA vide : la passe Claude de fin
# lance elle-même la suite) ; au plus MAX_TOURS_FIN passages de cette partie.
WORKERS_FIN=${WORKERS_FIN:-4}
MECA=${MECA-$HERE/fin-mecanique.sh}
MAX_TOURS_FIN=${MAX_TOURS_FIN:-3}
# Fin de lot plus courte :
# A. après une passe de correction, la partie mécanique ne rejoue pas les commandes longues déjà vertes (MECA_ALLEGE,
#    option `long` de fin-mecanique-<app>.txt) ; la CI de fin de lot les rejoue de toute façon.
# B. la phase FIN suit deux files en parallèle, une par dépôt (FUSION, cartes et FINB côté back ; FINF côté front) :
#    les passes Claude se chevauchent, les parties mécaniques passent une à la fois (verrou du lot), parce que la
#    suite complète d'une appli et les e2e de l'autre, ensemble, dépassent vite la mémoire d'une petite machine.
#    FIN_PARALLELE=0 : une seule file, comme avant.
FIN_PARALLELE=${FIN_PARALLELE:-1}
# Reprise allégée : en reprise, la partie mécanique joue les commandes longues dans leur forme ciblée (tests touchés
# depuis la tête d'avant la reprise, tests rouges du passage précédent), à chaque passage ; la suite complète n'est jouée
# qu'une fois, par la CI de fin de reprise. Sur un lot réel, une reprise d'un seul défaut a rejoué trois fois la suite
# complète (plus de 65 min chacune) pour 2 rouges connus dès le premier passage. MECA_CIBLE=0 : comportement d'avant.
MECA_CIBLE=${MECA_CIBLE:-1}
MECA_CIBLE_MAX=${MECA_CIBLE_MAX:-400}
# En reprise, une sélection trop large n'est plus remplacée par la suite complète locale : sélection réduite (rouges,
# tests modifiés, importeurs par profondeur entière sous MECA_CIBLE_MAX), la suite complète est laissée à la CI
# (dès qu'un module atteint depuis le point d'entrée de l'application change, la fermeture donne vite plus de la moitié
# des fichiers de test).
# MECA_REPRISE_COMPLETE=1 : ancien repli sur la suite complète en reprise.
MECA_REPRISE_COMPLETE=${MECA_REPRISE_COMPLETE:-}
# Dossiers lus par cible-tests.py (son en-tête), passés à fin-mecanique.sh s'ils sont réglés.
for v in CIBLE_SOURCES CIBLE_E2E_DOSSIER CIBLE_E2E_LANCEUR CIBLE_E2E_SUFFIXE CIBLE_E2E_NEUTRES; do
  [ -n "${!v:-}" ] && export "${v?}"
done
# Reprise : tête de la branche du lot avant la reprise (la relecture de fin se limite au diff depuis cette tête).
# Dans un cycle de lot, elle est notée toute seule au premier lancement d'un PREFIX quand le cycle est en correction
# (un verdict À REPRENDRE a été rendu) ; hors cycle, la donner dans lot.conf. « - » force la relecture du lot entier.
CYCLES=${CYCLES:-$HERE/cycles}
REPRISE_DEPUIS_BACK=${REPRISE_DEPUIS_BACK:-}
REPRISE_DEPUIS_FRONT=${REPRISE_DEPUIS_FRONT:-}
CLAUDE=${CLAUDE:-claude}
# Garde des passes de voie et de relecture de FIN (hook PreToolUse de Claude Code, garde-passe.py) : refuse les suites
# larges de tests (sans fichier, par motif, sur un dossier, sur plus de GARDE_MAX_FICHIERS fichiers) et toute tâche de
# fond. La passe de correction n'a pas le garde (elle rejoue les commandes rouges du rapport). GARDE_PASSE=0 l'ôte.
GARDE_PASSE=${GARDE_PASSE:-1}
export GARDE_MAX_FICHIERS=${GARDE_MAX_FICHIERS:-25}
GARDE_SETTINGS='{"hooks":{"PreToolUse":[{"matcher":"*","hooks":[{"type":"command","command":"python3 \"'"$HERE"'/garde-passe.py\""}]}]}}'
export PATH="${PATH_LOT:-$PATH}"
export CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS=0
mkdir -p "$LOGS"
CHAIN=$LOGS/$PREFIX-$MODE-chain.log
FAITES=$LOGS/$PREFIX-faites.txt
ETAPES=$LOT/etapes.txt
SLOTS=$HERE/slots; mkdir -p "$SLOTS"
SELF=$(cat /proc/self/cgroup 2>/dev/null | sed -n 's#.*/app.slice/\([^/]*\.service\).*#\1#p')
APP_SLICE=/sys/fs/cgroup/user.slice/user-$(id -u).slice/user@$(id -u).service/app.slice
# Units systemd des agents (préfixe <agent>-) comptées comme jobs lourds extérieurs quand elles chargent la machine.
AGENTS_RE=${AGENTS_RE:-'^(dev|relecteur)[-0-9]'}
# CI pendant un lot : la CI des PR reste en pause (étiquette) jusqu'à la fin du lot, puis tourne une fois. Les passes
# peuvent lancer une vérification avant de pousser (VERIF pendant les voies, VERIF_FIN en passe FIN), appelée avec
# le dossier du dépôt et la base de comparaison : sortie 0 rien à corriger, 1 à corriger, 2 n'a pas pu tourner.
VERIF=${VERIF:-}
VERIF_FIN=${VERIF_FIN:-$VERIF}
PAUSE=${PAUSE_CI:-ci-en-pause}
WORKFLOW_BACK=${WORKFLOW_BACK:-back.yml}
WORKFLOW_FRONT=${WORKFLOW_FRONT:-front.yml}
# Rouge sans rapport avec le code (Sonar côté serveur ou à court de mémoire, coupure réseau, job refusé par le hook de
# début de job d'un runner auto-hébergé : ci-runner/debut-job.sh) : jobs rouges relancés une fois en fin de lot.
MOTIFS_NON_CODE=${MOTIFS_NON_CODE:-'CE Task finished abnormally|ECONNRESET|ETIMEDOUT|EAI_AGAIN|ENOTFOUND|ERR_PNPM_META_FETCH_FAIL|ERR_PNPM_FETCH_|ERR_SOCKET_TIMEOUT|UND_ERR_CONNECT_TIMEOUT|socket hang up|self-installer exits with code|HttpClient\.Timeout|Node\.js process running out of memory|Received Goaway|CI-LOCALE-RESSOURCES|CI-LOCALE-LOT-EN-COURS'}
INSTALL_BACK=${INSTALL_BACK:-uv sync -q --all-groups}
INSTALL_FRONT=${INSTALL_FRONT:-pnpm install -s --frozen-lockfile}
SUITE_FIN=${SUITE_FIN:-"tests, lint, typage, build et e2e complets de chaque application touchée"}
GRILLE=${GRILLE:-$HERE/GRILLE-REVUE.md}
REGLES_ARBITRAGE=${REGLES_ARBITRAGE:-$HERE/regles-arbitrage.md}
NOM_DEV=${NOM_DEV:-"l'agent développeur"}
NOM_REV=${NOM_REV:-"le relecteur"}
NOM_HUMAIN=${NOM_HUMAIN:-"l'humain"}
TITRE_DECISIONS=${TITRE_DECISIONS:-"Décisions de l'agent"}
TITRE_REPONSES=${TITRE_REPONSES:-"Réponses de l'humain"}
# Ports des e2e : voies A, B, C (et files de la FIN, dans le même ordre) sur E2E_PORT_A, _B, _C, par défaut
# E2E_PORT_BASE, +1, +2 (les essais tirent une autre base, pour ne pas tenir les ports des lots réels de la machine).
E2E_PORT_BASE=${E2E_PORT_BASE:-3123}
E2E_PORT_A=${E2E_PORT_A:-$E2E_PORT_BASE}
E2E_PORT_B=${E2E_PORT_B:-$((E2E_PORT_BASE + 1))}
E2E_PORT_C=${E2E_PORT_C:-$((E2E_PORT_BASE + 2))}
# Attente avant de rejouer une passe qui a échoué en moins de 10 min (panne de quota, réseau…).
ATTENTE_ECHEC_S=${ATTENTE_ECHEC_S:-1200}
# Test instable en CI de fin de lot. Sur un lot réel, près d'un tiers des CI de PR ont rougi, plusieurs à cause de tests
# qui passent à la relance sans changement de code, que l'agent relançait à la main, parfois après 45 min. Un run rouge
# sur des tests seulement, sur une tête dont la partie mécanique locale était verte, est relancé une fois (jobs rouges) ;
# vert à la relance, chaque test est nommé INSTABLE dans le log de chaîne, pour sa quarantaine. CI_RELANCE_INSTABLE=0 :
# comportement d'avant.
CI_RELANCE_INSTABLE=${CI_RELANCE_INSTABLE:-1}
CI_PAS_S=${CI_PAS_S:-60}  # intervalle de lecture des verdicts (réglage d'essai)
# Attente des verdicts. Sur une machine partagée, le run back d'un lot avait ses tranches de tests vertes et son job
# quality en file derrière la CI d'un autre lot ; à 3 h l'étape a rendu « pas de verdict », et la seule reprise (relancer
# impl) rouvrait la PR, ce qui annulait ce run : 1 h 30 de tests perdue. Désormais une relance adopte le run de l'étape
# CI précédente sur la même tête (en cours, en file ou vert ; rouge seulement avec CI_ADOPTER_ROUGE=1, qui relance ses
# jobs rouges), et l'attente de CI_ATTENTE_MAX_S est prolongée de CI_PROLONGATION_S à la fois, jusqu'à
# CI_ATTENTE_PLAFOND_S en tout, tant qu'un job est en cours ou qu'un job s'est terminé dans les CI_PROGRES_S dernières
# secondes.
CI_ATTENTE_MAX_S=${CI_ATTENTE_MAX_S:-10800}
CI_PROLONGATION_S=${CI_PROLONGATION_S:-3600}
CI_ATTENTE_PLAFOND_S=${CI_ATTENTE_PLAFOND_S:-21600}
CI_PROGRES_S=${CI_PROGRES_S:-3600}
CI_ADOPTER_ROUGE=${CI_ADOPTER_ROUGE:-0}
# Étapes (ou jobs) de tests, et celles qui jugent le code autrement (lint, typage, gardes, audit, Sonar, build) : un
# rouge de ces dernières n'est jamais instable (expressions régulières étendues, sans casse, sur les noms d'étapes).
CI_ETAPES_TESTS=${CI_ETAPES_TESTS:-'test|e2e|vitest|pytest|jest|playwright'}
CI_ETAPES_AUTRES=${CI_ETAPES_AUTRES:-'lint|ruff|eslint|typage|mypy|tsc|garde|audit|sonar|build|bundle'}
# Preuves en réel de fin de voie. Sur un lot réel, les premières preuves en réel du back ont tourné 11 h après la fin de
# la voie (FIN, CI, puis déploiement), et la plupart des défauts qu'elles ont trouvés relevaient de preuves scriptables,
# au prix de trois reprises. Avec REEL_FIN_DE_VOIE=1 dans lot.conf, quand les voies sont finies et avant la FIN : la
# branche back du lot est déployée sur la préprod (REEL_DEPLOIEMENT_WORKFLOW, entrée REEL_DEPLOIEMENT_ENTREE), puis les
# listes reel-back.txt et reel-front.txt sont jouées par le moteur de la partie mécanique, sans Claude ; une passe de
# correction n'est lancée que pour un côté rouge. Défaut 0 : rien ne change pour un lot qui ne le demande pas.
REEL_FIN_DE_VOIE=${REEL_FIN_DE_VOIE:-0}
REEL_CIBLE=${REEL_CIBLE:-preprod}
REEL_BACK_URL=${REEL_BACK_URL:-}
REEL_FRONT_URL=${REEL_FRONT_URL:-}
# le chemin seul : le fichier d'accès n'est lu que par les lanceurs des dépôts, jamais ici ni par une passe Claude
REEL_ACCES=${REEL_ACCES:-${XDG_CONFIG_HOME:-$HOME/.config}/run-lot/reel-acces.env}
# Variables de lot.conf exportées aux lanceurs des preuves (comptes de test : des adresses, pas des secrets ; un lanceur
# qui les lit dans son environnement). Sans elles, un lanceur sort « non joué, prealable/acces » : sur un lot réel, la
# plupart des preuves du back sont restées non jouées pour cette seule raison.
REEL_EXPORTS=${REEL_EXPORTS:-REEL_COMPTE_A REEL_COMPTE_B}
for v in $REEL_EXPORTS; do [ -n "${!v:-}" ] && export "${v?}"; done
MAX_TOURS_REEL=${MAX_TOURS_REEL:-2}
REEL_MOTEUR=${REEL_MOTEUR:-$HERE/fin-mecanique.sh}
REEL_DISQUE_MIO=${REEL_DISQUE_MIO:-1024}  # les preuves n'ont pas besoin du disque de la suite complète
REEL_DELAI_S=${REEL_DELAI_S:-900}         # attente du commit servi par la préprod après un déploiement
# Déploiement de la branche back du lot sur la préprod : workflow du dépôt back lancé par `gh workflow run <workflow>
# --ref <branche> -f <entrée>=true`, pour les seules branches qui répondent à REEL_BRANCHES_ADMISES (jamais develop,
# master ni une release). Commit servi lu sur <REEL_BACK_URL><REEL_SANTE> (route publique, JSON avec une clé `commit`).
REEL_DEPLOIEMENT_WORKFLOW=${REEL_DEPLOIEMENT_WORKFLOW:-$WORKFLOW_BACK}
REEL_DEPLOIEMENT_ENTREE=${REEL_DEPLOIEMENT_ENTREE:-preuves_de_voie}
REEL_BRANCHES_ADMISES=${REEL_BRANCHES_ADMISES:-'^feat/[^/]+-lot$'}
REEL_SANTE=${REEL_SANTE:-/health}
# Banc de rejeu du dépôt (règle « scénario de rejeu » : cartes marquées `rejeu` dans etapes.txt), nommé dans le prompt
# de leurs passes.
REJEU_BANC=${REJEU_BANC:-tests/rejeu/test_rejeu.py}
# Dossier des preuves scriptées dans chaque dépôt (cadre de la passe de correction des preuves).
REEL_PREUVES_DOSSIER=${REEL_PREUVES_DOSSIER:-tests/reel}
# Rejeu final : les preuves de fin de voie ne suffisent pas pour la revue, parce que la FIN et les corrections changent
# les têtes et qu'un second tour ne rejoue que les cartes rouges. Sans lui, l'agent redéployait et relançait
# run-reel.sh à la main (sur un lot réel, une douzaine de rejeux lancés à la main, des preuves jouées sur une tête
# antérieure). Après une étape CI verte des deux côtés, le lanceur redéploie lui-même la tête finale du back et rejoue
# toutes les cartes du lot, sous <LOGS>/<PREFIX>-reel/final/.
declare -A REEL_VERDICTS=()  # verdict de chaque côté au dernier tour joué (vert, rouge, non joué)

note() { echo "$(date -Is) ${VOIE:+[voie $VOIE] }$*" | tee -a "$CHAIN"; }

[ -f "$LOT/NE-PAS-LANCER" ] && { note "ABANDON : $LOT/NE-PAS-LANCER présent"; exit 1; }
for d in "$REPO_BACK" "$REPO_FRONT"; do
  git -C "$d" ls-remote --exit-code --heads origin "$REL" >/dev/null || { note "ABANDON : $REL absente de $d"; exit 1; }
done

# Job lourd = unit dont le cgroup contient autre chose que des veilleurs (bash, sleep, gh…) : filtrer par nom seul
# attrapait aussi les lanceurs en attente des autres agents, qui ne chargent rien. ssh compte comme veilleur : un tunnel
# ne charge pas cette machine.
job_lourd() {
  local f=$APP_SLICE/$1/cgroup.procs procs
  [ -r "$f" ] || return 1
  procs=$(/usr/bin/cat "$f" | xargs -r ps -o comm= -p 2>/dev/null | grep -vxE 'bash|sh|sleep|gh|systemctl|timeout|grep|awk|sed|jq|date|tail|cat|comm|find|sort|xargs|ls|openclaw|curl|python3|flock|git|ssh')
  [ -n "$procs" ]
}
jobs_lourds_externes() {
  local u n=0
  for u in $(systemctl --user list-units '*.service' --state=active --no-legend --plain 2>/dev/null | awk '{print $1}' \
             | grep -E "$AGENTS_RE" | grep -vx "${SELF:-//}"); do
    # une autre instance de ce lanceur tient déjà ses créneaux flock : ne pas la compter deux fois
    /usr/bin/cat "$APP_SLICE/$u/cgroup.procs" 2>/dev/null \
      | xargs -r -I{} /usr/bin/cat /proc/{}/cmdline 2>/dev/null | tr '\0' ' ' | grep -q run-lot.sh && continue
    # job de données (<agent>-data-*) : il tourne seul, il prend tous les créneaux dès qu'il est actif,
    # même pendant son attente, pour qu'aucune passe neuve ne démarre et ne l'affame
    case $u in *-data-*) n=$((n + MAX_VOIES)); continue ;; esac
    job_lourd "$u" && n=$((n + 1))
  done
  echo "$n"
}

# Créneau Claude : au plus MAX_VOIES passes Claude à la fois sur la machine, tous lots et agents confondus
# (verrous flock partagés dans slots/). Un job lourd extérieur occupe un créneau. Puis seuil mémoire par passe.
prendre_creneau() {
  local n=0 i ext
  while :; do
    ext=$(jobs_lourds_externes)
    for ((i = 1; i <= MAX_VOIES - ext; i++)); do
      exec {FD_SLOT}>"$SLOTS/creneau-$i.lock"
      if flock -n "$FD_SLOT"; then
        CRENEAU=$i
        local dispo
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
    sleep 60
  done
}
rendre_creneau() { [ -n "${FD_SLOT:-}" ] && { flock -u "$FD_SLOT"; exec {FD_SLOT}>&-; }; FD_SLOT=; }

workflow_de() { if [ "$1" = front ]; then echo "$WORKFLOW_FRONT"; else echo "$WORKFLOW_BACK"; fi; }

# PR du lot : une par application, de la branche des étapes A, B, C et FIN vers $REL (une branche -vB ou -vC n'en
# a pas, son contenu arrive par FUSION). Une ligne par PR ouverte : <dossier du dépôt> <numéro> <branche> <workflow>.
prs_du_lot() {
  local repo br dir n
  grep -vE '^[[:space:]]*(#|$)' "$ETAPES" | awk '$2 ~ /^(A|B|C|FIN)$/ {print $3, $5}' | sort -u \
    | while read -r repo br; do
        case $br in *-v[B-Z]) continue ;; esac
        dir=$REPO_BACK; [ "$repo" = front ] && dir=$REPO_FRONT
        n=$(cd "$dir" && gh pr list --head "$br" --base "$REL" --state open --json number --jq '.[0].number // empty' 2>/dev/null)
        if [ -n "$n" ]; then echo "$dir $n $br $(workflow_de "$repo")"; fi
      done
}

# Marque de l'étape CI d'une PR, propre au lot : « <tête> <date ISO> » au moment où le lanceur a retiré l'étiquette pour
# la rouvrir. Un run de cette tête créé depuis est celui de l'étape CI (jamais un run parti sous l'étiquette, aux jobs
# sautés, qui n'a rien testé).
ci_marque() { echo "$LOGS/$PREFIX-ci-$(basename "$1")-pr$2-rouverte"; }
# CI en pause pendant le lot : l'étiquette fait sauter les jobs de PR de la CI (leur `if:` la teste), et un run
# parti avant elle, à l'ouverture de la PR par une passe, est annulé. Sauf si la tête de la PR est encore celle de la
# dernière étape CI : son run est laissé à l'étape CI, qui l'adoptera (relance d'impl après « pas de verdict »). Dès
# qu'une passe a poussé, la tête change et la pause reprend.
ci_pause() {  # [debut : ligne au log pour chaque run gardé]
  local dir n br wf id m sha
  prs_du_lot | while read -r dir n br wf; do
    m=$(ci_marque "$dir" "$n")
    if [ -s "$m" ]; then
      sha=$(cd "$dir" && gh pr view "$n" --json headRefOid --jq .headRefOid 2>/dev/null)
      if [ -n "$sha" ] && [ "$sha" = "$(cut -d' ' -f1 "$m")" ]; then
        [ "${1:-}" = debut ] && note "CI : PR $n ($(basename "$dir")) : tête ${sha:0:8} inchangée depuis l'étape CI précédente, ni étiquette ni annulation (son run sera adopté)"
        continue
      fi
      rm -f "$m"
    fi
    (cd "$dir" && gh pr edit "$n" --add-label "$PAUSE" >/dev/null 2>&1) || note "CI : étiquette $PAUSE non posée sur la PR $n ($dir)"
    for id in $(cd "$dir" && gh run list --workflow "$wf" --branch "$br" --event pull_request --limit 20 \
                  --json databaseId,status --jq '.[] | select(.status != "completed") | .databaseId' 2>/dev/null); do
      (cd "$dir" && gh run cancel "$id" >/dev/null 2>&1) && note "CI : run $id de la PR $n annulé (lot en cours)"
    done
  done
}

# Fin de lot : la CI des PR tourne une fois, sur leurs têtes finales, et aucune passe Claude ne
# l'attend. Le lanceur retire l'étiquette, rouvre les PR (le back n'écoute pas `synchronize`, et la tête du
# front a été poussée sous l'étiquette), attend les verdicts et les écrit dans le log de chaîne : le hook
# job-done les remet à l'agent. Une tâche Sonar tombée côté serveur est relancée une fois.
# Run `pull_request` le plus récent de la tête <sha>, créé depuis <date> : « <id> <status> <conclusion> <createdAt> ».
run_de_tete() {  # <dir> <wf> <branche> <sha> <date ISO>
  (cd "$1" && gh run list --workflow "$2" --branch "$3" --event pull_request --limit 10 \
     --json databaseId,headSha,status,conclusion,createdAt \
     --jq "map(select(.headSha == \"$4\" and .createdAt >= \"$5\")) | first | \"\(.databaseId) \(.status) \(.conclusion // \"-\") \(.createdAt)\"" 2>/dev/null)
}
duree_txt() { if [ $(($1 % 3600)) -eq 0 ]; then echo "$(($1 / 3600)) h"; elif [ $(($1 % 60)) -eq 0 ]; then echo "$(($1 / 60)) min"; else echo "$1 s"; fi; }
# La CI avance-t-elle ? Pour chaque run attendu (« <PR> <dir> <run> »), un job en cours ou un job terminé depuis moins de
# CI_PROGRES_S. Écrit ce qui avance, rend 1 si rien.
ci_avance() {
  local n dir id seuil quoi en_cours finis
  seuil=$(date -u -d "@$(($(date +%s) - CI_PROGRES_S))" +%Y-%m-%dT%H:%M:%SZ)
  quoi=$(while read -r n dir id; do
           [ -n "$id" ] || continue
           en_cours=0 finis=0
           read -r en_cours finis < <(cd "$dir" && gh run view "$id" --json jobs \
             --jq "\"\([.jobs[] | select(.status == \"in_progress\")] | length) \([.jobs[] | select(.status == \"completed\" and (.completedAt // \"\") >= \"$seuil\")] | length)\"" </dev/null 2>/dev/null)
           [ "${en_cours:-0}" -gt 0 ] || [ "${finis:-0}" -gt 0 ] && echo "PR $n run $id : ${en_cours:-0} job(s) en cours, ${finis:-0} terminé(s) depuis $(duree_txt "$CI_PROGRES_S")"
         done | paste -sd';' - | sed 's/;/ ; /g')
  [ -n "$quoi" ] && echo "$quoi"
}
ci_fin() {
  local lignes l dir n br wf sha run id statut concl cree rouges t0 rc=0 journal t instables m etat_run
  mapfile -t lignes < <(prs_du_lot)
  [ ${#lignes[@]} -eq 0 ] && { note "CI : aucune PR ouverte vers $REL pour ce lot, rien à lancer"; return 0; }
  # marqueur pour d'éventuels hooks de runner auto-hébergé : ils peuvent refuser les runs d'un lot en cours, sauf
  # pendant cette étape
  : >"$LOT/.ci-fin"
  t0=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  local -A verdict=() relance=() depuis=() runid=()
  for l in "${lignes[@]}"; do
    read -r dir n br wf <<<"$l"
    # relance de l'étape (« pas de verdict », lanceur arrêté) : le run de l'étape précédente sur cette tête est adopté,
    # pas annulé par une nouvelle réouverture
    m=$(ci_marque "$dir" "$n"); id="" statut="" concl="" cree=""
    sha=$(cd "$dir" && gh pr view "$n" --json headRefOid --jq .headRefOid 2>/dev/null)
    if [ -n "$sha" ] && [ -s "$m" ] && [ "$(cut -d' ' -f1 "$m")" = "$sha" ]; then
      read -r id statut concl cree <<<"$(run_de_tete "$dir" "$wf" "$br" "$sha" "$(cut -d' ' -f2 "$m")")"
    fi
    etat_run=""
    case ${id:-null}/$statut/$concl in
      null/*) ;;
      */completed/success) etat_run=vert ;;
      */completed/failure) [ "$CI_ADOPTER_ROUGE" = 1 ] && etat_run=rouge ;;
      */completed/*) ;;  # annulé, sauté… : rien de jugé, réouverture
      */queued/*|*/waiting/*|*/pending/*|*/requested/*) etat_run="en file" ;;
      *) etat_run="en cours" ;;
    esac
    if [ -n "$etat_run" ]; then
      depuis[$n]=$cree; runid[$n]=$id
      note "CI : PR $n : run $id déjà $etat_run sur la tête, adopté"
      if [ "$etat_run" = rouge ]; then
        relance[$n]=1  # la relance unique de ce run est celle-ci
        (cd "$dir" && gh run rerun "$id" --failed >/dev/null 2>&1) && note "CI : PR $n, run $id : jobs rouges relancés (CI_ADOPTER_ROUGE=1)"
      fi
      continue
    fi
    [ -n "$id" ] && [ "$id" != null ] && note "CI : PR $n : run $id $statut/$concl sur la tête, pas adopté : réouverture"
    depuis[$n]=$t0
    (cd "$dir" && gh pr edit "$n" --remove-label "$PAUSE" >/dev/null 2>&1)
    [ -n "$sha" ] && echo "$sha $t0" >"$m"
    if (cd "$dir" && gh pr close "$n" >/dev/null 2>&1 && gh pr reopen "$n" >/dev/null 2>&1); then
      note "CI : PR $n ($(basename "$dir")) rouverte sans $PAUSE, run attendu"
    else
      note "CI : réouverture de la PR $n impossible ($dir)"; rc=1
    fi
  done
  local debut=$SECONDS fin=$((SECONDS + CI_ATTENTE_MAX_S)) avance="" arret="" dernier=""
  while [ "${#verdict[@]}" -lt "${#lignes[@]}" ]; do
    if [ "$SECONDS" -ge "$fin" ]; then
      # Avant de renoncer, une dernière lecture des verdicts (`dernier`) : un run qui finit entre la lecture du verdict
      # et celle des jobs, ou une liste de jobs rendue vide par l'API, ne doit pas donner « pas de verdict » sur un run
      # fini.
      if [ $((fin - debut)) -ge "$CI_ATTENTE_PLAFOND_S" ]; then arret="plafond de $(duree_txt "$CI_ATTENTE_PLAFOND_S") atteint"; dernier=1
      else
        avance=$(for l in "${lignes[@]}"; do read -r dir n br wf <<<"$l"; [ -n "${verdict[$n]:-}" ] || echo "$n $dir ${runid[$n]:-}"; done | ci_avance)
        if [ -z "$avance" ]; then arret="aucun job en cours ni terminé depuis $(duree_txt "$CI_PROGRES_S")"; dernier=1
        else
          fin=$((fin + CI_PROLONGATION_S)); [ $((fin - debut)) -gt "$CI_ATTENTE_PLAFOND_S" ] && fin=$((debut + CI_ATTENTE_PLAFOND_S))
          note "CI : pas encore de verdict après $(duree_txt $((SECONDS - debut))), la CI avance ($avance) : attente prolongée jusqu'à $(duree_txt $((fin - debut))) en tout"
        fi
      fi
    fi
    sleep "$CI_PAS_S"
    for l in "${lignes[@]}"; do
      read -r dir n br wf <<<"$l"
      [ -n "${verdict[$n]:-}" ] && continue
      sha=$(cd "$dir" && gh pr view "$n" --json headRefOid --jq .headRefOid 2>/dev/null) || continue
      run=$(run_de_tete "$dir" "$wf" "$br" "$sha" "${depuis[$n]}")
      read -r id statut concl cree <<<"$run"
      [ "${id:-null}" != null ] && runid[$n]=$id
      # PR en conflit avec la release : GitHub ne crée pas de run `pull_request`, inutile d'attendre 3 h
      if [ "${id:-null}" = null ]; then
        if [ "$(cd "$dir" && gh pr view "$n" --json mergeable --jq .mergeable 2>/dev/null)" = CONFLICTING ]; then
          verdict[$n]=conflit
          note "CI : PR $n ($(basename "$dir")) en conflit avec $REL, aucun run ne part : mettre $br à jour avec origin/$REL, puis relancer l'étape CI (reprise du lot)"
          rc=1
        fi
        continue
      fi
      [ "$statut" = completed ] || continue
      # Une seule relance par run, quel que soit le motif. Journal des étapes rouges du premier essai, gardé : les
      # identifiants des tests instables s'y lisent si la relance est verte.
      if [ "$concl" = failure ] && [ -z "${relance[$n]:-}" ]; then
        journal=$LOGS/$PREFIX-ci-pr$n-run$id-essai1.log
        (cd "$dir" && gh run view "$id" --log-failed >"$journal" 2>/dev/null)
        # rouge qui ne juge pas le code : tâche Sonar tombée côté serveur ou analyseur à court de mémoire, runner à court
        # de ressources (marques d'un hook de début de job : ci-runner/debut-job.sh), job d'un run adopté refusé par ce
        # hook pendant le démarrage de la relance d'impl, ou coupure réseau pendant un téléchargement
        if grep -qE "$MOTIFS_NON_CODE" "$journal"; then
          relance[$n]=1
          (cd "$dir" && gh run rerun "$id" --failed >/dev/null 2>&1) && note "CI : PR $n, rouge sans rapport avec le code (run $id : Sonar côté serveur ou à court de mémoire, ressources ou réseau), jobs rouges relancés une fois"
          continue
        fi
        # test instable : rouge sur des tests seulement, sur une tête dont la partie mécanique locale était verte
        if [ "$CI_RELANCE_INSTABLE" != 0 ] && grep -qxF "$sha" "$LOGS/$PREFIX-meca-verte-${wf%.yml}" 2>/dev/null \
           && rouge_de_tests "$journal" "$(cd "$dir" && gh run view "$id" --json jobs --jq '[.jobs[] | select(.conclusion == "failure") | .name] | join(",")' 2>/dev/null)"; then
          relance[$n]=instable
          (cd "$dir" && gh run rerun "$id" --failed >/dev/null 2>&1) && note "CI : PR $n, run $id rouge sur des tests seulement, sur une tête dont la partie mécanique locale était verte : jobs rouges relancés une fois (test instable ?)"
          continue
        fi
      fi
      [ "$concl" = cancelled ] && continue  # remplacé par un run plus récent sur la même tête
      verdict[$n]=$concl
      # rouge puis vert sans changement de code : une ligne par test, format stable (lue pour la quarantaine)
      if [ "$concl" = success ] && [ "${relance[$n]:-}" = instable ]; then
        mapfile -t instables < <(tests_rouges_ci "$LOGS/$PREFIX-ci-pr$n-run$id-essai1.log")
        [ ${#instables[@]} -gt 0 ] || instables=("(tests non identifiés)")
        for t in "${instables[@]}"; do
          note "CI : PR $n ($(basename "$dir")) : INSTABLE $t (rouge puis vert sans changement de code, run $id)"
        done
      fi
      rouges=""
      [ "$concl" = success ] || rouges=$(cd "$dir" && gh run view "$id" --json jobs --jq '[.jobs[] | select(.conclusion == "failure") | .name] | join(", ")' 2>/dev/null)
      # run aux jobs sautés : il n'a rien testé (étiquette remise entre-temps ?), ce n'est jamais un vert
      [ "$concl" = skipped ] && rouges="aucun, jobs sautés : la PR porte-t-elle encore $PAUSE ?"
      note "CI : PR $n ($(basename "$dir")) : $concl, run $id${rouges:+, jobs rouges : $rouges}"
      [ "$concl" = success ] || rc=1
    done
    [ -n "$dernier" ] && break
  done
  if [ "${#verdict[@]}" -lt "${#lignes[@]}" ]; then
    note "CI : pas de verdict en $(duree_txt $((fin - debut))) pour toutes les PR ($arret) ; relancer impl adopte les runs en cours sur ces têtes, sans réouverture"
    rc=1
  fi
  rm -f "$LOT/.ci-fin"
  return $rc
}

# Le run rouge ne l'est-il que sur des tests ? <journal --log-failed> <jobs rouges, séparés par des virgules>. Les lignes
# de `gh run view --log-failed` commencent par « <job>\t<étape>\t » : on juge les étapes rouges, à défaut les jobs.
rouge_de_tests() {
  local etapes
  etapes=$(awk -F'\t' 'NF >= 3 {print $1 " / " $2}' "$1" 2>/dev/null | sort -u)
  [ -n "$etapes" ] || etapes=$(tr ',' '\n' <<<"$2" | sed 's/^ *//; /^$/d')
  [ -n "$etapes" ] || return 1
  grep -qiE "$CI_ETAPES_AUTRES" <<<"$etapes" && return 1
  ! grep -viE "$CI_ETAPES_TESTS" <<<"$etapes" | grep -q .
}
# Identifiants des tests rouges d'un journal de CI : pytest (FAILED/ERROR chemin::test), vitest (FAIL chemin > nom),
# e2e du front (✗ nom.e2e.mjs). Un par ligne, sans doublon.
tests_rouges_ci() {
  {
    grep -oE '(FAILED|ERROR) [^ ]+::[^ ]+' "$1" | cut -d' ' -f2-
    grep -oE 'FAIL +[^ ]+\.(test|spec)\.[cm]?[jt]sx?( > .*)?$' "$1" | sed -E 's/^FAIL +//; s/[[:space:]]+$//'
    grep -oE '✗ [^ ]+\.e2e\.mjs' "$1" | sed 's/^✗ //'
  } 2>/dev/null | awk '!vu[$0]++'
}

# Lot interrompu avant sa fin : la CI ne reste pas en pause, mais rien n'est relancé (l'agent décide).
ci_reprise() {
  local dir n br wf
  prs_du_lot | while read -r dir n br wf; do
    (cd "$dir" && gh pr edit "$n" --remove-label "$PAUSE" >/dev/null 2>&1) && note "CI : étiquette $PAUSE retirée de la PR $n, sans relance"
  done
}

# Trello (facultatif : listes vides = aucun déplacement) : toutes les cartes en Work in progress au démarrage, chacune
# en Waiting for review dès que sa passe est poussée dans la PR du lot. Une carte en Finished (validée par le
# relecteur) ne bouge plus : une reprise ne la rouvre pas.
LISTE_WIP=${TRELLO_LISTE_WIP:-}
LISTE_ATTENTE=${TRELLO_LISTE_ATTENTE:-}
LISTE_FINIE=${TRELLO_LISTE_FINIE:-}
trello_vers() {  # <clé de carte> <id de liste> <nom de liste>
  local id=${CARTE[$1]:-} actuelle
  [ -n "$id" ] && [ -n "$2" ] || return 0
  # sans les --setenv=TRELLO_* du lancement, le déplacement sautait sans laisser de trace
  [ -n "${TRELLO_API_KEY:-}" ] && [ -n "${TRELLO_TOKEN:-}" ] || { note "Trello : clés absentes de l'environnement (--setenv=TRELLO_*), carte $1 non déplacée"; return 0; }
  actuelle=$(curl -s "https://api.trello.com/1/cards/$id?key=$TRELLO_API_KEY&token=$TRELLO_TOKEN&fields=idList" | sed -n 's/.*"idList":"\([0-9a-f]*\)".*/\1/p')
  [ "$actuelle" = "$2" ] || [ "$actuelle" = "$LISTE_FINIE" ] && return 0
  curl -s -o /dev/null -w "%{http_code}" -X PUT "https://api.trello.com/1/cards/$id?key=$TRELLO_API_KEY&token=$TRELLO_TOKEN&idList=$2&pos=bottom" \
    | grep -q 200 && note "Trello : carte $1 ($id) en $3" || note "Trello : échec du déplacement de la carte $1 en $3"
}
trello_wip() { trello_vers "$1" "$LISTE_WIP" "Work in progress"; }
# Cartes d'une étape poussée : en Waiting for review si leur travail est déjà dans une PR ouverte vers $REL.
# Une branche -vB n'a pas de PR : ses cartes attendent le balayage d'après la FUSION.
trello_attente() {  # <cartes> <repo> <branche>
  local dir=$REPO_BACK n c
  case $3 in *-v[B-Z]) return 0 ;; esac
  [ "$1" = - ] && return 0  # étape de FIN sans carte (fusion, suites complètes) : rien à déplacer
  [ "$2" = front ] && dir=$REPO_FRONT
  n=$(cd "$dir" && gh pr list --head "$3" --base "$REL" --state open --json number --jq '.[0].number // empty' 2>/dev/null)
  [ -n "$n" ] || return 0
  for c in ${1//,/ }; do [ "$c" = "-" ] || trello_vers "$c" "$LISTE_ATTENTE" "Waiting for review"; done
}
# Balayage après la FIN : les cartes de toutes les étapes A, B et FIN réussies, -vB comprises (fusionnées), passent en
# Waiting for review si l'appli a sa PR de lot. Rattrape aussi une étape poussée avant l'ouverture de la PR. Une carte
# placée en FIN (un renommage général fait après la fusion, par exemple) restait sinon en Work in progress.
balayer_cartes() {
  local nom phase repo cartes br reste avec
  avec=$(prs_du_lot | awk '{print $4}')
  grep -vE '^[[:space:]]*(#|$)' "$ETAPES" | while read -r nom phase repo cartes br reste; do
    case $phase in A|B|C|FIN) ;; *) continue ;; esac
    [ "$cartes" != "-" ] || continue
    grep -qx "$nom" "$LOGS/$PREFIX-ok.txt" 2>/dev/null || continue
    grep -qx "$(workflow_de "$repo")" <<<"$avec" || continue
    for c in ${cartes//,/ }; do trello_vers "$c" "$LISTE_ATTENTE" "Waiting for review"; done
  done
}

# Les voies partagent le .git de chaque dépôt : deux `git fetch` ou `worktree add` au même instant butent sur les
# verrous de références. Les gestes git du lanceur passent donc un par un, par dépôt.
git_seul() {  # <repo> <commande…>
  local repo=$1 rc; shift
  (
    exec 8>"$LOGS/$PREFIX-git-$repo.lock"
    flock 8
    "$@"
  ); rc=$?
  return $rc
}

# Répertoire de travail d'une étape : quand une voie d'avant (A pour B, A ou B pour C) a aussi des étapes sur ce
# dépôt, la voie travaille dans son propre worktree pour ne jamais partager l'arbre d'une autre.
dossier() {
  local repo=$1 phase=$2 base_dir
  base_dir=$REPO_BACK; [ "$repo" = front ] && base_dir=$REPO_FRONT
  if { [ "$phase" = B ] || [ "$phase" = C ]; } && grep -vE '^[[:space:]]*(#|$)' "$ETAPES" \
       | awk -v r="$repo" -v p="$phase" '$2 ~ /^[ABC]$/ && $2 < p && $3 == r {f = 1} END {exit !f}'; then
    local wt="$base_dir-wt-$PREFIX-v$phase"
    if [ ! -d "$wt" ]; then
      git_seul "$repo" git -C "$base_dir" fetch -q origin
      git_seul "$repo" git -C "$base_dir" worktree add -q --detach "$wt" "refs/remotes/origin/$REL" >>"$CHAIN" 2>&1 || return 1
      note "worktree $wt créé" >/dev/null
      if [ "$repo" = back ]; then (cd "$wt" && bash -c "$INSTALL_BACK" >>"$CHAIN" 2>&1); else (cd "$wt" && bash -c "$INSTALL_FRONT" >>"$CHAIN" 2>&1); fi
    fi
    echo "$wt"
  else
    echo "$base_dir"
  fi
}

preparer() {
  local dir=$1 nom=$2 br=$3 base=$4
  cd "$dir" || return 1
  if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
    git stash push -q -m "$PREFIX-avant-$nom" && note "working tree sale stashé avant $nom ($dir)"
  fi
  git fetch -q origin || return 1
  if git ls-remote --exit-code --heads origin "$br" >/dev/null 2>&1; then
    if git show-ref -q --verify "refs/heads/$br"; then
      git checkout -q "$br" || return 1
      if ! git merge -q --ff-only "refs/remotes/origin/$br" 2>/dev/null; then
        git branch -f "backup/$PREFIX-$nom-$(date +%H%M)" HEAD
        git reset -q --hard "refs/remotes/origin/$br"
        note "branche locale divergente avant $nom : sauvegardée en backup/$PREFIX-$nom-*, remise sur origin"
      fi
    else
      git checkout -q -b "$br" "refs/remotes/origin/$br" || return 1
    fi
  else
    local ref="refs/remotes/origin/$base"
    git show-ref -q --verify "$ref" || ref="refs/remotes/origin/$REL"
    git checkout -q -B "$br" "$ref" || return 1
    note "branche $br créée localement depuis ${ref#refs/remotes/} ($dir)"
  fi
}

# Fin de lot jouée en script ? (MECA vide ou absent : comme avant, la passe FIN lance elle-même la suite complète.)
meca_active() { [ -n "$MECA" ] && [ -x "$MECA" ]; }
# Une étape FIN sans carte (la fin de l'application) vient-elle après l'étape <nom> pour ce dépôt ?
fin_appli_suit() {  # <repo> <nom>
  grep -vE '^[[:space:]]*(#|$)' "$ETAPES" \
    | awk -v r="$1" -v n="$2" '$1 == n {vu = 1; next} vu && $2 == "FIN" && $3 == r && $4 == "-" && $1 !~ /^FUSION/ {f = 1} END {exit !f}'
}
nb_voies() { grep -vE '^[[:space:]]*(#|$)' "$ETAPES" | awk '$2 ~ /^[ABC]$/ {print $2}' | sort -u | wc -l; }

# Tête de la branche du lot avant ce lancement si le lot est une reprise, vide sinon.
depart_de() {  # <repo>
  local v=$REPRISE_DEPUIS_BACK
  [ "$1" = front ] && v=$REPRISE_DEPUIS_FRONT
  [ -n "$v" ] || v=$(cat "$LOGS/$PREFIX-depart-$1" 2>/dev/null)
  [ "$v" = - ] && v=
  echo "$v"
}
# Le cycle de cette version a-t-il déjà reçu un verdict À REPRENDRE ? (Sans cycle : non, la reprise se déclare.)
cycle_en_reprise() {
  local f=$CYCLES/$VERSION/etat.json
  [ -f "$f" ] || return 1
  python3 -I -c 'import json, sys
e = json.load(open(sys.argv[1]))
sys.exit(0 if e.get("aller_retours", 0) >= 1 or e.get("etape") == "correction" else 1)' "$f" 2>/dev/null
}
# Au premier lancement d'un PREFIX, si le cycle est en reprise : la tête de la branche du lot, celle que la revue a
# vue, est notée (une relance du même PREFIX ne la réécrit pas). Un premier lot relit toujours tout son diff.
noter_departs() {
  local repo br dir sha f
  grep -vE '^[[:space:]]*(#|$)' "$ETAPES" | awk '$2 ~ /^(A|B|C|FIN)$/ {print $3, $5}' | sort -u \
    | while read -r repo br; do
        case $br in *-v[B-Z]) continue ;; esac
        f=$LOGS/$PREFIX-depart-$repo
        [ -s "$f" ] && continue
        dir=$REPO_BACK; [ "$repo" = front ] && dir=$REPO_FRONT
        sha=""
        cycle_en_reprise && sha=$(git -C "$dir" ls-remote --heads origin "$br" 2>/dev/null | head -n 1 | cut -f1)
        echo "${sha:--}" >"$f"
      done
  for repo in back front; do
    sha=$(depart_de "$repo")
    [ -n "$sha" ] && note "reprise ($repo) : tête d'avant ${sha:0:9}, la relecture de fin se limite au diff depuis cette tête (REPRISE_DEPUIS_${repo^^}=- dans lot.conf pour relire tout le lot)"
  done
  return 0
}

# Relecture demandée à la passe de fin : le lot entier la première fois, le diff de la reprise ensuite (relire tout
# le lot pour corriger quelques cartes coûte cher et disperse la relecture).
relecture() {  # <repo>
  local depart; depart=$(depart_de "$1")
  if [ -n "$depart" ]; then cat <<EOF
Ce lot est une reprise de correction : la tête d'avant la reprise est \`${depart:0:12}\`. Avant ta dernière poussée,
relis le diff de la reprise, et lui seul (\`git diff $depart..HEAD\`), avec la grille de revue, \`$GRILLE\`,
celle qu'utilise $NOM_REV, section « Corriger la famille, pas le cas » : pour chaque point corrigé, la table des
variantes voisines et son test paramétré existent, les appelants des fonctions modifiées sont vérifiés, et une seule
question guide la relecture : « qu'est-ce que cette correction casse, oublie ou laisse passer ? ». Ne relis pas le
reste du lot : les cartes que la reprise ne touche pas ont déjà été relues, et tu ne sors de ce diff que pour suivre
un appelant ou une variante de la même famille. Corrige ce que tu trouves.
EOF
  else cat <<EOF
Avant ta dernière poussée, relis le diff complet du lot sur cette appli (\`git diff origin/$REL...HEAD\`) avec la
grille de revue, \`$GRILLE\`, celle qu'utilise $NOM_REV : chaque carte conforme à son texte et aux arbitrages, un test qui
échoue sans chaque correction et le test du cas voisin, les appelants vérifiés, rien hors du périmètre. Corrige ce que
tu trouves : chaque point que $NOM_REV relèvera coûte un aller-retour complet.
EOF
  fi
}

# Cadre ajouté à chaque prompt : il prime sur common-*.md pour les tests et le parallélisme.
# <mode> = PRE | VOIE (une carte : voies A, B, C, carte ou fusion placée en FIN avant la fin de l'application) |
#          FIN (fin d'application sans script : la passe lance la suite) | RELECTURE | CORRECTION (fin en script) |
#          REEL (correction d'un côté rouge des preuves en réel de fin de voie)
cadre() {
  local phase=$1 repo=$2 workers=$3 verif="" regles
  echo; echo "## Cadre d'exécution de cette passe (prime sur toute consigne de test ou de CI contraire plus haut)"; echo
  regles=$(cat "$REGLES_ARBITRAGE" 2>/dev/null || echo "(fichier des règles absent : $REGLES_ARBITRAGE)")
  if [ "$phase" = FIN ] && [ -n "$VERIF_FIN" ]; then
    verif="Avant ta dernière poussée, lance \`$VERIF_FIN \"\$PWD\" origin/$REL\`. Sortie 1 : corrige tout ce qu'il liste, puis
relance-le. Sortie 2 : il n'a pas pu tourner, note-le et continue.
"
  elif [ "$phase" != FIN ] && [ -n "$VERIF" ]; then
    verif="Avant chaque poussée, lance \`$VERIF \"\$PWD\" origin/$REL\`. Sortie 1 : corrige tout ce qu'il liste, puis
relance-le. Sortie 2 : il n'a pas pu tourner, note-le dans la passation et continue.
"
  fi
  case $phase in
    PRE) cat <<EOF
Passe d'étude et de mesure, en tête de lot : aucune implémentation de carte ici. Mesure ce qui doit l'être
(seuils, taux de rejet, écarts de modèles, volumétrie…) sur des données réelles, et écris chaque question
d'arbitrage dans \`$LOT/questions-arbitrage.md\` (numérotée, options chiffrées, recommandation). $NOM_DEV les
tranche lui-même avec les règles d'arbitrage du projet, dans leur ordre de priorité :

$regles

Marque \`[BLOQUANTE]\` une question que ces règles ne suffisent pas à trancher (choix de produit, dépense, accès ou
action de $NOM_HUMAIN) : le lot s'arrêtera pour elle. Mieux vaut une question de trop maintenant qu'une reprise de 10 h
après la passe FIN.
EOF
      local marquees; marquees=$(cartes_rejeu | paste -sd, - | sed 's/,/, /g')
      [ -n "$marquees" ] && cat <<EOF

Cartes marquées \`rejeu\` dans \`etapes.txt\` : $marquees. Pour chacune, écris son scénario de rejeu dans
\`$LOT/etudes/rejeu-<carte>.md\` : les données enregistrées à rejouer (une journée, une session, un flux), les
événements ajoutés (décalage, panne, redémarrage), le critère qui doit passer à chaque pas, et la tête actuelle sur
laquelle il doit rougir si la carte corrige un défaut. Sans ce fichier, \`impl\` refuse de démarrer.
EOF
      ;;
    FIN) cat <<EOF
Passe de fin : c'est ici, et seulement ici, que tourne la suite complète de chaque application touchée, comme
la CI ($SUITE_FIN), avec au plus $workers workers. Corrige tout ce qui rougit avant de conclure.

${verif}Vérifie aussi que la PR n'est pas en conflit avec \`origin/$REL\` (\`gh pr view --json mergeable\`) : en conflit, aucune
CI ne part en fin de lot. Mets alors ta branche à jour avec \`origin/$REL\` et rejoue les tests touchés avant de pousser.

$(relecture "$repo")

CI : pousse, puis termine. Ne la déclenche pas, ne l'attends pas, ne relance aucun run, même si l'étape le demande
plus haut : la PR porte l'étiquette \`$PAUSE\` jusqu'à la fin du lot, puis le lanceur lance la CI des PR sur leurs
têtes finales, attend les verdicts et les remet à l'agent.
EOF
      ;;
    RELECTURE) cat <<EOF
Passe de fin, relecture. La suite complète, le lint, le typage, le build, les e2e complets et les autres contrôles
de la liste de fin (vérification avant poussée, audit des dépendances) ne se lancent PAS dans cette passe : le
lanceur les joue lui-même, en script, juste après elle, sur la tête que tu auras poussée, et ne rappelle une passe
que s'il y a du rouge, avec son rapport. Si l'étape te les demande plus haut, ne les lance pas : c'est fait après toi.
Dans cette passe : uniquement les tests ciblés de ce que tu modifies (fichiers de test des modules touchés, et ceux
qui les importent), au plus $workers workers (\`-n $workers\` pour pytest, \`--maxWorkers=$workers\` pour vitest).
Ces fichiers se nomment un par un (au plus $GARDE_MAX_FICHIERS), jamais par motif (\`test_calcul*.py\`) ni par dossier :
un garde du lanceur refuse ces commandes, comme toute commande ou tâche en arrière-plan. Les mutants manuels se jouent
contre le seul fichier de test de ta passe et ceux du module muté, jamais contre une suite large.

$(relecture "$repo")

Vérifie aussi que la PR n'est pas en conflit avec \`origin/$REL\` (\`gh pr view --json mergeable\`) : en conflit, aucune
CI ne part en fin de lot. Mets alors ta branche à jour avec \`origin/$REL\` et rejoue les tests touchés avant de pousser.

CI : pousse, puis termine. Ne la déclenche pas, ne l'attends pas, ne relance aucun run, même si l'étape le demande
plus haut : la PR porte l'étiquette \`$PAUSE\` jusqu'à la fin du lot, puis le lanceur lance la CI des PR sur leurs
têtes finales, attend les verdicts et les remet à l'agent.
EOF
      ;;
    CORRECTION) cat <<EOF
Passe de fin, correction. Le lanceur vient de jouer en script, sans Claude, la partie mécanique de la fin de lot
(suite complète, lint, typage, build, e2e, contrôles de la liste de fin) : son rapport est en tête de ce prompt, avec le
journal de chaque commande rouge. Corrige chaque rouge à la racine, sans affaiblir un test ni une règle. Ne rejoue
que les commandes rouges, telles que le rapport les écrit, et les tests ciblés de ce que tu touches, au plus
$workers workers : le lanceur rejoue la partie mécanique après ta poussée, sauf les commandes longues déjà vertes ;
une commande longue rouge (suite du back, e2e) n'y est rejouée que sur ses tests rouges et les tests que tu touches
(passage ${FIN_TOUR:-1} sur $MAX_TOURS_FIN, le dernier rouge arrête le lot). Ne touche donc pas, sans nécessité, à ce que
couvrent les commandes vertes du rapport : seule la CI de fin de lot les rejouera. Un rouge qui ne vient pas du code (machine chargée, test instable, service injoignable) :
rejoue la commande seule une fois ; si elle passe, ne change rien et dis-le en une ligne dans ta conclusion.
Ne relis pas le lot : la relecture est faite, tu ne touches qu'à ce que le rapport montre rouge.

CI : pousse, puis termine. Ne la déclenche pas, ne l'attends pas, ne relance aucun run : la PR porte l'étiquette
\`$PAUSE\` jusqu'à la fin du lot, puis le lanceur lance la CI des PR sur leurs têtes finales.
EOF
      ;;
    REEL) cat <<EOF
Passe de correction des preuves en réel de fin de voie. Le lanceur vient de jouer en script, sans Claude, les preuves
en réel de cette application contre la préprod (\`$REEL_CIBLE\`), sur la tête de la branche du lot : le rapport du
moteur, le rapport des preuves (\`rapport.md\`) et le chemin des pièces sont en tête de ce prompt. Pour chaque preuve
rouge, établis d'abord, pièces à l'appui, si le défaut est dans le code ou dans la preuve (un script qui ne prouve pas
son critère, une référence périmée, un parcours fragile), puis corrige l'un ou l'autre à la racine, sans jamais
affaiblir le critère de la carte ni le seuil d'une preuve. Une preuve se corrige dans \`$REEL_PREUVES_DOSSIER/\` du
dépôt, avec la carte. Tests ciblés seulement (tests hors ligne de ce que tu touches, au plus $workers workers) ; ne joue pas les
preuves en réel toi-même : après ta poussée, le lanceur redéploie et rejoue les seules cartes rouges (tour
$((${REEL_TOUR:-1} + 1)) sur $MAX_TOURS_REEL ; au-delà, le lot continue vers la FIN avec ses preuves rouges, et
\`cycle-lot passe\` les refusera). Ne lis jamais le fichier d'accès de la préprod.

${verif}Termine ta conclusion par une ligne par preuve rouge : \`<critère> : code | preuve : ce qui est corrigé\`.

CI : pousse, puis termine. Ne la déclenche pas, ne l'attends pas, ne relance aucun run : la PR porte l'étiquette
\`$PAUSE\` jusqu'à la fin du lot.
EOF
      ;;
    *) cat <<EOF
Tests pendant cette passe : uniquement les tests ciblés de ce que tu touches (fichiers de test des modules
modifiés, et ceux qui les importent) plus le lint et le typage, jamais la suite complète : elle tourne une seule
fois par application, en fin de lot. Au plus $workers workers (\`-n $workers\` pour pytest, \`--maxWorkers=$workers\`
pour vitest). Une autre voie peut travailler en même temps sur la machine.${E2E_PORT:+ Si tu lances des e2e ciblés, avec \`E2E_PORT=$E2E_PORT\`.}

${verif}CI : ne la déclenche pas et ne l'attends pas. Ni fermeture-réouverture de la PR, ni \`gh run rerun\`, ni attente d'un
run après ta poussée : la PR porte l'étiquette \`$PAUSE\` jusqu'à la fin du lot, et le lanceur lance la CI une seule
fois, après la dernière passe.

Cette passe ne porte qu'une carte. Termine-la entièrement (poussée, tests ciblés verts), puis écris avant de
conclure une note de passation courte (30 lignes au plus) dans \`$PASSATION\`, hors du dépôt : ce qui est fait,
les décisions prises, les pièges rencontrés, les tests ciblés joués. La passe suivante de ta voie la recevra.
EOF
      ;;
  esac
}

claude_passe() {
  local dir=$1 prompt=$2 log=$3 essai=$4
  (
    cd "$dir" || exit 1
    echo "=== début $(date -Is) essai $essai, branche $(git rev-parse --abbrev-ref HEAD) ==="
    if [ "$essai" -eq 1 ]; then
      $CLAUDE --permission-mode bypassPermissions ${GARDE:+--settings "$GARDE_SETTINGS"} --print <"$prompt"
    else
      $CLAUDE --permission-mode bypassPermissions ${GARDE:+--settings "$GARDE_SETTINGS"} --print <<<"$(cat "$prompt"; echo; echo "Reprise : une passe précédente sur cette même étape s'est interrompue (essai $((essai - 1))). Relis la branche et la PR, reprends là où elle s'est arrêtée, ne refais pas ce qui est déjà poussé.")"
    fi
    rc=$?
    echo; echo "=== fin $(date -Is) rc=$rc ==="
    exit $rc
  ) >>"$log" 2>&1
}

etape() {
  local nom=$1 phase=$2 repo=$3 carte=$4 br=$5 base=$6 opt="" rejeu="" o
  # options de fin de ligne, dans n'importe quel ordre (opt, rejeu)
  for o in "${@:7}"; do case $o in opt) opt=opt ;; rejeu) rejeu=1 ;; esac; done
  local dir log=$LOGS/$PREFIX-$nom.log prompt=$LOGS/$PREFIX-$nom.prompt.md workers=$WORKERS_FIN common mode=$phase
  dir=$(dossier "$repo" "$phase") || { note "ÉCHEC worktree $nom"; return 1; }
  if [ "$MODE" = impl ] && [ "$phase" != FIN ]; then
    workers=$WORKERS_VOIE
    [ "$(nb_voies)" -ge 3 ] && [ "$workers" -gt "$WORKERS_3VOIES" ] && workers=$WORKERS_3VOIES
  fi
  case $phase in
    A|B|C) mode=VOIE ;;
    FIN) if [ -n "${FIN_MODE:-}" ]; then mode=$FIN_MODE
         elif meca_active && fin_appli_suit "$repo" "$nom"; then mode=VOIE; fi ;;
  esac
  local garde=
  case $mode in VOIE|RELECTURE|REEL) [ "$GARDE_PASSE" = 1 ] && garde=1 ;; esac
  common=$LOT/common-$repo.md
  [ "${nom#FIN}" != "$nom" ] && common="$LOT/common-back.md $LOT/common-front.md"
  [ -f "$LOT/common-${br##*-}.md" ] && common="$common $LOT/common-${br##*-}.md"
  { if [ -n "${FIN_RAPPORT:-}" ]; then cat "$FIN_RAPPORT"; else cat "$LOT/step-$nom.md"; fi; echo
    for c in ${carte//,/ }; do [ "$c" = "-" ] || cat "$LOT/card-$c.md"; done
    # carte marquée rejeu : son scénario, écrit en PRE, est ce que la passe doit faire tenir
    if [ -n "$rejeu" ] && [ -z "${FIN_RAPPORT:-}" ]; then
      for c in ${carte//,/ }; do
        [ -s "$LOT/etudes/rejeu-$c.md" ] || continue
        echo; echo "## Scénario de rejeu de la carte $c (\`$LOT/etudes/rejeu-$c.md\`, écrit en PRE)"; echo
        cat "$LOT/etudes/rejeu-$c.md"; echo
        echo "Le scénario devient un cas du banc de rejeu du dépôt (\`$REJEU_BANC\` : donnée ou événement de plus), jamais"
        echo "un nouveau banc à mondes écrits à la main ; aucune tolérance ajoutée sans carte nommée. Joue son seul cas (fichier"
        echo "nommé) sur ta tête avant de pousser ; si la carte corrige un défaut, joue-le aussi sur la base, où il doit rougir,"
        echo "à graine égale (la graine de référence du banc, s'il en a une). Note les deux résultats et les chemins des rapports"
        echo "dans la passation. Le rejeu complet est joué en fin de lot."
      done
    fi
    [ -f "$LOT/arbitrages.md" ] && cat "$LOT/arbitrages.md"; echo
    for f in $common; do [ -f "$f" ] && cat "$f"; done
    # une carte = une passe : le contexte de la carte précédente de la voie n'arrive que par sa note de passation
    local prec; prec=$(cat "$LOGS/$PREFIX-derniere-${VOIE:-$phase}" 2>/dev/null)
    if [ -n "$prec" ] && [ -s "$LOGS/$PREFIX-passation-$prec.md" ]; then
      echo; echo "## Note de passation de l'étape précédente de ta voie ($prec)"; echo
      cat "$LOGS/$PREFIX-passation-$prec.md"
    fi
    PASSATION=$LOGS/$PREFIX-passation-$nom.md cadre "$mode" "$repo" "$workers"; } >"$prompt"
  prendre_creneau || return 2
  for c in ${carte//,/ }; do [ "$c" = "-" ] || trello_wip "$c"; done
  local essai rc
  for essai in 1 2 3; do
    note "=== étape $nom ($phase, $repo, $br) : préparation (essai $essai)"
    if ! git_seul "$repo" preparer "$dir" "$nom" "$br" "$base" >>"$CHAIN" 2>&1; then note "ÉCHEC préparation $nom"; rendre_creneau; return 1; fi
    note "=== étape $nom : run Claude Code, créneau $CRENEAU, $workers workers (log $log)"
    local t0=$SECONDS
    GARDE=$garde claude_passe "$dir" "$prompt" "$log" "$essai"; rc=$?
    local duree=$((SECONDS - t0)) loc dist
    cd "$dir" && git_seul "$repo" git fetch -q origin
    loc=$(git rev-parse "refs/heads/$br" 2>/dev/null); dist=$(git rev-parse "refs/remotes/origin/$br" 2>/dev/null)
    if [ "$rc" -eq 0 ] && [ -n "$dist" ] && [ "$loc" = "$dist" ]; then
      note "OK étape $nom : $repo $br poussée en ${dist:0:7} (${duree}s)"; rendre_creneau
      echo "$nom" >"$LOGS/$PREFIX-derniere-${VOIE:-$phase}"
      echo "$nom" >>"$LOGS/$PREFIX-ok.txt"
      case $phase in A|B|C|FIN) trello_attente "$carte" "$repo" "$br" ;; esac
      case $phase in A|B|C) [ -s "$LOGS/$PREFIX-passation-$nom.md" ] || note "$nom : pas de note de passation écrite" ;; esac
      return 0
    fi
    if [ "$rc" -eq 0 ] && { [ "$opt" = opt ] || [ "$phase" = PRE ]; }; then
      note "OK étape $nom : rien à pousser sur $repo (${duree}s)"; rendre_creneau
      echo "$nom" >>"$LOGS/$PREFIX-ok.txt"; return 0
    fi
    note "ÉCHEC étape $nom essai $essai : rc=$rc local=${loc:0:7} origin=${dist:0:7} durée=${duree}s"
    [ "$duree" -lt 600 ] && [ "$essai" -lt 3 ] && { note "échec rapide, attente de ${ATTENTE_ECHEC_S} s avant reprise"; sleep "$ATTENTE_ECHEC_S"; }
  done
  rendre_creneau
  return 1
}

# Une partie mécanique à la fois sur la machine, tous lots et agents confondus, et jamais pendant un job de CI d'un
# runner auto-hébergé de la machine. Motif : sur une machine partagée, deux lots ont joué leur partie mécanique en même
# temps (suite du back à 4 workers d'un côté, e2e du front de l'autre) ; un e2e vert seul 40 min plus tôt a rougi au
# dernier passage permis, lot arrêté avant la CI. Le verrou du lot (<LOGS>/<PREFIX>-meca.lock) ne vaut que dans un lot. Ordre des
# verrous : celui du lot, slots/meca.lock (machine), slots/ci-locale.lock (celui que prend le hook de début de job
# ci-runner/debut-job.sh, même ordre : CI locale puis créneau), puis le créneau. Les marques slots/meca.qui et slots/ci-locale.qui (« <pid> <début>
# partie-mecanique <PREFIX> <étape> ») nomment le détenteur : le hook de début de job reconnaît ainsi une partie
# mécanique vivante et l'attend comme un job de CI, au lieu de refuser au bout de 40 min. Rend 1 après
# MECA_MACHINE_ATTENTE_S (6 h) sans les deux verrous, comme prendre_creneau.
MECA_MACHINE_ATTENTE_S=${MECA_MACHINE_ATTENTE_S:-21600}
MECA_MACHINE_PAS_S=${MECA_MACHINE_PAS_S:-10}
FD_MECA_M="" FD_CI_M=""
prendre_meca_machine() {  # <nom de l'étape>
  local nom=$1 t0=$SECONDS etat="" qui marque
  marque="$BASHPID $(date +%s) partie-mecanique $PREFIX $nom"
  exec {FD_MECA_M}>"$SLOTS/meca.lock"
  until flock -n "$FD_MECA_M"; do
    qui=$(cut -d' ' -f3- "$SLOTS/meca.qui" 2>/dev/null | sed 's/^partie-mecanique //')
    [ "$etat" = "meca:$qui" ] || { etat="meca:$qui"; note "$nom : partie mécanique en attente de celle d'un autre lot sur la machine (${qui:-détenteur non identifié} ; $SLOTS/meca.lock)"; }
    [ $((SECONDS - t0)) -lt "$MECA_MACHINE_ATTENTE_S" ] || { note "ABANDON : $nom : verrou des parties mécaniques de la machine pas obtenu en $((SECONDS - t0)) s"; rendre_meca_machine; return 1; }
    sleep "$MECA_MACHINE_PAS_S"
  done
  echo "$marque" >"$SLOTS/meca.qui"
  exec {FD_CI_M}>"$SLOTS/ci-locale.lock"
  until flock -n "$FD_CI_M"; do
    qui=$(cut -d' ' -f3- "$SLOTS/ci-locale.qui" 2>/dev/null)
    [ "$etat" = "ci:$qui" ] || { etat="ci:$qui"; note "$nom : partie mécanique en attente du job de CI de la machine (${qui:-détenteur non identifié} ; $SLOTS/ci-locale.lock)"; }
    [ $((SECONDS - t0)) -lt "$MECA_MACHINE_ATTENTE_S" ] || { note "ABANDON : $nom : verrou de la CI locale pas obtenu en $((SECONDS - t0)) s"; rendre_meca_machine; return 1; }
    sleep "$MECA_MACHINE_PAS_S"
  done
  echo "$marque" >"$SLOTS/ci-locale.qui"
  [ -n "$etat" ] && note "$nom : verrous de la machine pris après $((SECONDS - t0)) s (parties mécaniques, CI locale)"
  return 0
}
rendre_meca_machine() {  # les marques ne sont effacées que si elles sont encore les nôtres
  local f
  for f in meca ci-locale; do
    [ "$(cut -d' ' -f1 "$SLOTS/$f.qui" 2>/dev/null)" = "$BASHPID" ] && grep -q ' partie-mecanique ' "$SLOTS/$f.qui" && rm -f "$SLOTS/$f.qui"
  done
  [ -n "$FD_CI_M" ] && { flock -u "$FD_CI_M"; exec {FD_CI_M}>&-; }
  [ -n "$FD_MECA_M" ] && { flock -u "$FD_MECA_M"; exec {FD_MECA_M}>&-; }
  FD_CI_M="" FD_MECA_M=""
}

# Partie mécanique de la fin d'une application, jouée par $MECA sans Claude : suite complète, lint, typage, build,
# e2e, audit, contrôles de la liste, puis l'état de la PR face à la release. Le rapport va dans <rapport>.
# Retour : 0 vert, 1 rouge, 2 ni créneau ni mémoire, 3 n'a pas pu tourner (préparation, script), 4 non joué (une
# commande n'a pas pu tourner, sortie 3 du moteur : port des e2e tenu par un processus étranger au lot).
mecanique() {  # <nom> <repo> <branche> <base> <rapport> <passage>
  local nom=$1 repo=$2 br=$3 base=$4 rapport=$5 tour=${6:-1} dir liste j rc n t0 allege="" fd reprise="" longues
  dir=$(dossier "$repo" FIN) || return 3
  # une partie mécanique à la fois dans le lot : l'autre file de FIN attend ici, sans créneau pris
  exec {fd}>"$LOGS/$PREFIX-meca.lock"
  flock -n "$fd" || { note "$nom : partie mécanique en attente de celle de l'autre file"; flock "$fd"; }
  prendre_meca_machine "$nom" || { exec {fd}>&-; return 2; }
  prendre_creneau || { rendre_meca_machine; exec {fd}>&-; return 2; }
  # aucun processus lancé d'ici ne doit hériter des verrous (un serveur resté en vie les garderait)
  if ! git_seul "$repo" preparer "$dir" "$nom" "$br" "$base" >>"$CHAIN" 2>&1 {fd}>&- {FD_MECA_M}>&- {FD_CI_M}>&-; then
    note "ÉCHEC préparation $nom (partie mécanique)"; rendre_creneau; rendre_meca_machine; exec {fd}>&-; return 3
  fi
  [ "$tour" -gt 1 ] && allege=1
  liste=$LOT/fin-mecanique-$repo.txt; [ -f "$liste" ] || liste=""
  j=$LOGS/$PREFIX-$nom-meca
  # reprise reconnue (REPRISE_DEPUIS_* ou tête de départ notée) : forme ciblée des commandes longues, à tous les passages
  [ "$MECA_CIBLE" != 0 ] && reprise=$(depart_de "$repo")
  note "=== étape $nom : partie mécanique sans Claude ($repo, $br, $WORKERS_FIN workers, créneau $CRENEAU, passage $tour${allege:+, allégé : commandes longues déjà vertes non rejouées, rouges rejouées en forme ciblée}${reprise:+, reprise depuis ${reprise:0:9} : commandes longues en forme ciblée}, journaux $j)"
  t0=$SECONDS
  MECA_ALLEGE=$allege MECA_REPRISE=$reprise MECA_CIBLE=$MECA_CIBLE MECA_CIBLE_MAX=$MECA_CIBLE_MAX \
    MECA_REPRISE_COMPLETE=$MECA_REPRISE_COMPLETE WORKERS=$WORKERS_FIN VERIF=$VERIF_FIN \
    "$MECA" "$repo" "$dir" "origin/$REL" "$j" ${liste:+"$liste"} >"$rapport" 2>>"$CHAIN" {fd}>&- {FD_MECA_M}>&- {FD_CI_M}>&- {FD_SLOT}>&-; rc=$?
  rendre_meca_machine
  # ce qui a été joué des commandes longues, en une ligne (« ciblée : N fichiers, M tests rouges », « ciblée réduite :
  # N fichiers (…) », « complète », « rouges rejoués seuls : … »)
  longues=$(sed -n 's/^Commandes longues : //p' "$rapport" | head -n 1)
  [ -n "$longues" ] && note "étape $nom : commandes longues : $longues"
  # serveur d'e2e orphelin du lot arrêté par le moteur (port=E2E_PORT) : dit aussi au log de chaîne
  sed -n 's/^\*\*Port libéré\*\* : \(.*\)\.$/\1/p' "$rapport" | while IFS= read -r l; do note "étape $nom : port libéré : $l"; done
  # PR en conflit avec la release : aucun run de PR ne partirait en fin de lot
  n=$(cd "$dir" && gh pr list --head "$br" --base "$REL" --state open --json number --jq '.[0].number // empty' 2>/dev/null)
  if [ "$rc" -le 1 ] && [ -n "$n" ] && [ "$(cd "$dir" && gh pr view "$n" --json mergeable --jq .mergeable 2>/dev/null)" = CONFLICTING ]; then
    { echo; echo "- ROUGE   **conflit** : la PR $n est en conflit avec \`origin/$REL\`, aucune CI ne partirait en fin de lot. Mets \`$br\` à jour avec \`origin/$REL\`, résous les conflits, rejoue les tests des fichiers touchés et pousse."; } >>"$rapport"
    rc=1
  fi
  rendre_creneau; exec {fd}>&-
  case $rc in
    0) note "OK étape $nom : partie mécanique verte sur $(git -C "$dir" rev-parse --short HEAD) ($((SECONDS - t0))s)"
       # têtes vertes en local : l'étape CI ne relance un rouge de tests (instable) que sur l'une d'elles
       git -C "$dir" rev-parse HEAD >>"$LOGS/$PREFIX-meca-verte-$(basename "$(workflow_de "$repo")" .yml)" ;;
    1) note "étape $nom : partie mécanique ROUGE en $((SECONDS - t0))s, $(sed -n 's/^Verdict : //p' "$rapport" | head -n 1) (rapport $rapport)" ;;
    3) note "étape $nom : partie mécanique NON JOUÉE en $((SECONDS - t0))s, $(sed -n 's/^Verdict : //p' "$rapport" | head -n 1) $(sed -n 's/^Motif ([^)]*) : //p' "$rapport" | head -n 1 | sed 's/^./motif : &/') (rapport $rapport)"
       rc=4 ;;
    *) note "ÉCHEC étape $nom : la partie mécanique n'a pas pu tourner (rc=$rc, voir $CHAIN)"; rc=3 ;;
  esac
  return $rc
}

# Fin d'une application (étape FIN sans carte) quand la partie mécanique se joue en script : relecture par Claude si
# l'étape a son step-<nom>.md, puis le script, puis une passe de correction seulement s'il y a du rouge, et le
# script de nouveau. La relecture vient d'abord : la suite complète ne tourne ainsi qu'une fois quand tout est vert.
fin_appli() {  # <nom> FIN <repo> - <branche> <base> [opt]
  local nom=$1 repo=$3 br=$5 base=$6 tour r rapport
  if [ -f "$LOT/step-$nom.md" ] && grep -qx "$nom" "$LOGS/$PREFIX-ok.txt" 2>/dev/null; then
    # relance après une partie mécanique qui n'a pas tourné (rc 2 ou 4) : la relecture est déjà poussée
    note "étape $nom : relecture déjà faite à un lancement précédent, partie mécanique seule"
  elif [ -f "$LOT/step-$nom.md" ]; then
    FIN_MODE=RELECTURE etape "$@" || return $?
  else
    note "étape $nom : pas de step-$nom.md, donc pas de passe de relecture ; partie mécanique seule"
  fi
  for ((tour = 1; tour <= MAX_TOURS_FIN; tour++)); do
    rapport=$LOGS/$PREFIX-$nom-meca-$tour.md
    mecanique "$nom" "$repo" "$br" "$base" "$rapport" "$tour"; r=$?
    # 4 : non joué (port des e2e tenu par un étranger, après trois nouveaux essais du moteur) : ni rouge ni passe de
    # correction, et pas un passage de moins ; l'étape n'est pas notée faite, une relance la rejoue
    case $r in 0) return 0 ;; 2|4) return 2 ;; 3) return 1 ;; esac
    [ "$tour" -lt "$MAX_TOURS_FIN" ] || break
    FIN_MODE=CORRECTION FIN_RAPPORT=$rapport FIN_TOUR=$((tour + 1)) etape "$nom-c$tour" FIN "$repo" - "$br" "$base" || return $?
  done
  note "ÉCHEC étape $nom : partie mécanique encore rouge après $MAX_TOURS_FIN passage(s), dernier rapport $rapport"
  return 1
}

# FUSION <phase FIN> <repo> - <branche cible (celle du lot)> <branche source (-vB ou -vC)>
fusion() {
  local nom=$1 repo=$3 cible=$5 source=$6 dir
  dir=$(dossier "$repo" A)
  git_seul "$repo" preparer "$dir" "$nom" "$cible" "$REL" >>"$CHAIN" 2>&1 || { note "ÉCHEC préparation $nom"; return 1; }
  git -C "$dir" ls-remote --exit-code --heads origin "$source" >/dev/null 2>&1 || { note "OK $nom : $source absente, rien à fusionner"; return 0; }
  if git -C "$dir" merge -q --no-ff --no-edit "refs/remotes/origin/$source" >>"$CHAIN" 2>&1; then
    git -C "$dir" push -q origin "$cible" >>"$CHAIN" 2>&1 && { note "OK $nom : $source fusionnée dans $cible sans conflit"; return 0; }
    note "ÉCHEC $nom : push de $cible refusé"; return 1
  fi
  local conflits; conflits=$(git -C "$dir" diff --name-only --diff-filter=U | tr '\n' ' ')
  git -C "$dir" merge --abort
  note "$nom : conflits sur $conflits, résolution confiée à Claude"
  [ -f "$LOT/step-$nom.md" ] || cat >"$LOT/step-$nom.md" <<EOF
# $nom : fusion de deux voies

Fusionne \`origin/$source\` (l'autre voie) dans \`$cible\` (la branche du lot) : \`git merge --no-ff origin/$source\`.
Fichiers en conflit au premier essai : $conflits
Résous chaque conflit en gardant le comportement voulu par les DEUX voies (relis leurs commits et leurs cartes),
jamais en écrasant l'une par l'autre. Lance les tests ciblés des fichiers en conflit, commite la fusion et pousse
\`$cible\`. N'ouvre pas de PR pour \`$source\` : son contenu arrive par cette fusion.
EOF
  etape "$nom" FIN "$repo" - "$cible" "$REL"
}

# ---------------------------------------------------------------- preuves en réel de fin de voie
# Garde « préprod libre » : la préprod sert aussi la revue des autres lots. Un cycle à
# l'étape deploiement-revue, revue ou validation-prod la lit ; redéployer dessous fausserait ses parcours. Le cycle du
# lot lui-même ne compte pas : en revue, la préprod sert déjà sa branche, et le rejeu demandé pour sa revue
# (run-reel.sh --deployer) la remet sur la tête de sa PR, celle que lit le relecteur.
preprod_occupee() {  # écrit « <version> en <étape> » par cycle qui la lit, rien si elle est libre
  python3 -I - "$CYCLES" "$VERSION" <<'EOF'
import json, sys
from pathlib import Path
for f in sorted(Path(sys.argv[1]).glob("*/etat.json")):
    if f.parent.name == sys.argv[2]:
        continue
    try:
        e = json.loads(f.read_text())
    except (OSError, ValueError):
        continue
    if isinstance(e, dict) and e.get("etape") in ("deploiement-revue", "revue", "validation-prod"):
        print(f"{f.parent.name} en {e['etape']}")
EOF
}
# Cartes des étapes du lot, triées : <phases (regex)> <1 : avec celles des branches -vB/-vC>
cartes_du_lot() {
  grep -vE '^[[:space:]]*(#|$)' "$ETAPES" \
    | awk -v ph="$1" -v v="$2" '$2 ~ ph && $4 != "-" && $1 !~ /^FUSION/ && (v == 1 || $5 !~ /-v[B-Z]$/) {print $4}' \
    | tr ',' '\n' | awk 'NF && $0 != "-" && !vu[$0]++' | sort -n | paste -sd, -
}
# Cartes des lignes d'etapes.txt marquées `rejeu` (règle « scénario de rejeu ») : « <carte> <étape> », une par ligne ;
# « - <étape> » pour une étape marquée sans carte.
cartes_rejeu_etapes() {
  grep -vE '^[[:space:]]*(#|$)' "$ETAPES" \
    | awk '{for (i = 7; i <= NF; i++) if ($i == "rejeu") {n = split($4, c, ","); for (k = 1; k <= n; k++) print c[k], $1; break}}'
}
cartes_rejeu() { cartes_rejeu_etapes | awk '$1 != "-" && !vu[$1]++ {print $1}'; }
lot_a_cote() { grep -vE '^[[:space:]]*(#|$)' "$ETAPES" | awk -v r="$1" '$2 ~ /^(A|B|C|FIN)$/ && $3 == r && $1 !~ /^FUSION/ {f = 1} END {exit !f}'; }
branche_du_lot() { grep -vE '^[[:space:]]*(#|$)' "$ETAPES" | awk -v r="$1" '$2 ~ /^(A|B|C|FIN)$/ && $3 == r && $1 !~ /^FUSION/ && $5 !~ /-v[B-Z]$/ {print $5; exit}'; }
# Commit que sert le back visé, lu sur sa route de santé (publique, aucun secret) ; vide s'il est illisible.
commit_du_back_servi() {
  curl -fsS --max-time 15 "${REEL_BACK_URL%/}$REEL_SANTE" 2>/dev/null | python3 -I -c 'import json, sys
try:
    print(json.load(sys.stdin).get("commit") or "")
except Exception:
    pass'
}
# Les preuves du front sont sensibles à la charge de la machine (navigateur) : elles ne partent que quand un créneau
# Claude est libre, sans le prendre (le créneau est relâché aussitôt : les preuves ne sont pas une passe Claude).
attendre_creneau_libre() {
  local n=0 i ext fd
  while :; do
    ext=$(jobs_lourds_externes)
    for ((i = 1; i <= MAX_VOIES - ext; i++)); do
      exec {fd}>"$SLOTS/creneau-$i.lock"
      if flock -n "$fd"; then flock -u "$fd"; exec {fd}>&-; return 0; fi
      exec {fd}>&-
    done
    n=$((n + 1))
    [ "$n" -ge "${REEL_ATTENTE_CRENEAU_MIN:-360}" ] && return 1
    [ $((n % 15)) -eq 1 ] && note "REEL : front : attente d'un créneau libre avant de jouer les preuves ($ext job(s) lourd(s) extérieur(s))"
    sleep 60
  done
}
# Déploiement de la branche back du lot sur la préprod, une fois par tête (REEL_DEPLOIEMENT_WORKFLOW, entrée
# REEL_DEPLOIEMENT_ENTREE ; branches REEL_BRANCHES_ADMISES seulement). Rend 1 et pose REEL_MOTIF si le déploiement n'a
# pas pu être demandé. Sauté quand la route de santé sert déjà cette tête. Au rejeu final, seule la route de santé
# compte : entre la fin des voies et la fin de la CI, un autre déploiement (develop) a pu passer dessus.
deployer_back() {  # <dépôt> <branche> <sha> [final]
  local dir=$1 br=$2 sha=$3 final=${4:-} f=$LOGS/$PREFIX-reel-deploye servi
  servi=$(commit_du_back_servi)
  if [ ${#servi} -ge 7 ] && { [[ $sha == "$servi"* ]] || [[ $servi == "$sha"* ]]; }; then
    echo "$sha" >"$f"
    note "REEL : back : la préprod sert déjà ${sha:0:8} (lu sur $REEL_SANTE), pas de nouveau déploiement"
    return 0
  fi
  if [ -z "$final" ] && [ "$(cat "$f" 2>/dev/null)" = "$sha" ]; then
    note "REEL : back : tête ${sha:0:8} déjà déployée sur la préprod, pas de nouveau déploiement (une fois par tête)"
    return 0
  fi
  if ! [[ $br =~ $REEL_BRANCHES_ADMISES ]]; then
    REEL_MOTIF="prealable/deploiement : la branche $br n'est pas admise au déploiement des preuves (REEL_BRANCHES_ADMISES : $REEL_BRANCHES_ADMISES)"
    return 1
  fi
  local cmd="gh workflow run $REEL_DEPLOIEMENT_WORKFLOW --ref $br -f $REEL_DEPLOIEMENT_ENTREE=true"
  if (cd "$dir" && gh workflow run "$REEL_DEPLOIEMENT_WORKFLOW" --ref "$br" -f "$REEL_DEPLOIEMENT_ENTREE=true" >>"$CHAIN" 2>&1); then
    echo "$sha" >"$f"
    note "REEL : back : déploiement de $br (${sha:0:8}) sur la préprod demandé ($cmd)"
    return 0
  fi
  REEL_MOTIF="prealable/deploiement : $cmd a échoué (voir le log de chaîne)"
  return 1
}
# Un côté, un tour : préparation du dépôt à la tête de la branche du lot, déploiement (back), puis la liste
# reel-<app>.txt jouée par le moteur. Journaux et rapports dans <dossier du tour>/<app>/, rapport du moteur dans
# <dossier du tour>/<app>-moteur.md. Pose REEL_VERDICT (vert, rouge, non joué) et REEL_ROUGES (cartes rouges, ou
# vide), écrit la ligne stable du log de chaîne. Jamais en même temps qu'une partie mécanique (verrou du lot).
reel_cote() {  # <app> <tour> <cartes> <dossier du tour>
  local app=$1 tour=$2 cartes=$3 R=$4 dir br j liste rapport rc=3 fd sha="" servi k r nj rouges md commit_back
  dir=$(dossier "$app" A) || return 1
  br=$(branche_du_lot "$app")
  j=$R/$app; rapport=$R/$app-moteur.md
  rm -rf "${j:?}"; mkdir -p "$j"
  liste=$LOT/reel-$app.txt; [ -f "$liste" ] || liste=$HERE/reel-$app.txt
  REEL_MOTIF=""; REEL_ROUGES=""
  exec {fd}>"$LOGS/$PREFIX-meca.lock"
  flock -n "$fd" || { note "REEL : $app : en attente de la partie mécanique en cours"; flock "$fd"; }
  if ! git_seul "$app" preparer "$dir" "reel-$app" "$br" "$REL" >>"$CHAIN" 2>&1; then
    REEL_MOTIF="préparation du dépôt impossible ($dir, $br)"
  else
    sha=$(git -C "$dir" rev-parse HEAD)
  fi
  if [ -z "$REEL_MOTIF" ] && [ "$app" = back ]; then
    deployer_back "$dir" "$br" "$sha" "$([ "$tour" = final ] && echo final)" && REEL_COMMIT_BACK_SERVI=$sha
  fi
  commit_back=${REEL_COMMIT_BACK_SERVI:-}
  if [ -z "$REEL_MOTIF" ] && [ "$app" = front ] && [ -z "$commit_back" ]; then
    commit_back=$(commit_du_back_servi)
    if [ -n "$commit_back" ]; then
      local quoi="le lot n'a pas d'étape back : pas de déploiement"
      lot_a_cote back && quoi="le back du lot n'a pas été déployé"
      note "REEL : front : $quoi, le front se joue contre le back déjà servi, commit attendu ${commit_back:0:8} (lu sur $REEL_SANTE de $REEL_BACK_URL)"
    else
      REEL_MOTIF="prealable/commit : commit du back servi inconnu ($REEL_SANTE de $REEL_BACK_URL illisible)"
    fi
  fi
  if [ -z "$REEL_MOTIF" ] && [ "$app" = front ] && ! attendre_creneau_libre; then
    REEL_MOTIF="charge : aucun créneau libre depuis ${REEL_ATTENTE_CRENEAU_MIN:-360} min, preuves du front non jouées"
  fi
  if [ -z "$REEL_MOTIF" ]; then
    note "REEL : $app : tour $tour, cartes $cartes, liste $liste, commit ${sha:0:8}${commit_back:+, back attendu ${commit_back:0:8}} (rapport $rapport)"
    # dossier temporaire propre au lot et au tour : le moteur le nomme d'après $J (« back », « front »), commun à tous
    local mt="${MECA_TMP:-${XDG_CACHE_HOME:-$HOME/.cache}/run-lot/meca}/$PREFIX-reel-$tour"
    MECA_TITRE="Preuves en réel" MECA_DISQUE_MIO=$REEL_DISQUE_MIO MECA_CIBLE=0 MECA_ALLEGE= MECA_REPRISE= \
      MECA_TMP="$mt" WORKERS=2 VERIF=$VERIF_FIN \
      REEL_CIBLE=$REEL_CIBLE REEL_BACK_URL=$REEL_BACK_URL REEL_FRONT_URL=$REEL_FRONT_URL REEL_ACCES=$REEL_ACCES \
      REEL_COMMIT_BACK=$commit_back REEL_CARTES=$cartes REEL_DELAI_S=$REEL_DELAI_S \
      "$REEL_MOTEUR" "$app" "$dir" "origin/$REL" "$j" "$liste" >"$rapport" 2>>"$CHAIN" {fd}>&-; rc=$?
    rmdir "$mt" 2>/dev/null
    case $rc in
      0|1|3) [ "$rc" -eq 3 ] && REEL_MOTIF=$(sed -n 's/^Motif ([^)]*) : //p' "$rapport" | head -n 1) ;;
      *) REEL_MOTIF="le moteur n'a rien pu jouer (sortie $rc, voir le log de chaîne)" ;;
    esac
  else
    printf '## Preuves en réel : %s, non jouées\n\nMotif : %s\n' "$app" "$REEL_MOTIF" >"$rapport"
  fi
  exec {fd}>&-
  IFS=$'\t' read -r servi k r nj rouges md < <(python3 -I "$HERE/reel-bilan.py" "$j" "$sha")
  [ "$md" = - ] && md=$rapport
  case $rc in
    0) REEL_VERDICT=vert ;;
    1) REEL_VERDICT=rouge; [ "$rouges" = - ] || REEL_ROUGES=$rouges ;;
    *) REEL_VERDICT="non joué" ;;
  esac
  # ligne stable, une par côté et par tour (lue par l'agent et les moniteurs : ne pas en changer la forme)
  note "REEL : $app : $REEL_VERDICT, tour $tour, commit $servi, $k preuves, $r rouges, $nj non jouées, rapport $md"
  [ "$REEL_VERDICT" = "non joué" ] && note "REEL : $app : motif du non joué : ${REEL_MOTIF:-non écrit au journal (voir $rapport)}"
  return 0
}
# Passe de correction d'un côté rouge, comme la passe de correction de la FIN : rapport du moteur, rapport des
# preuves, pièces et cartes rouges en tête du prompt. Rend le code de retour de l'étape (2 : ni créneau ni mémoire).
reel_correction() {  # <app> <tour> <dossier du tour> <cartes rouges>
  local app=$1 tour=$2 R=$3 rouges=$4 br prompt c
  br=$(branche_du_lot "$app")
  prompt=$LOGS/$PREFIX-REEL-$app-c$tour.rapport.md
  { echo "# Preuves en réel de fin de voie : $app ROUGE au tour $tour"; echo
    cat "$R/$app-moteur.md"; echo
    if [ -f "$R/$app/rapport.md" ]; then
      echo "## Rapport des preuves (\`$R/$app/rapport.md\`)"; echo; cat "$R/$app/rapport.md"; echo
    fi
    echo "Pièces : \`$R/$app/pieces/\` ; rapport pour l'outillage : \`$R/$app/rapport.json\` ; journaux des commandes : \`$R/$app/\`."
    for c in ${rouges//,/ }; do [ -f "$LOT/card-$c.md" ] && { echo; cat "$LOT/card-$c.md"; }; done
  } >"$prompt"
  FIN_MODE=REEL FIN_RAPPORT=$prompt REEL_TOUR=$tour etape "REEL-$app-c$tour" FIN "$app" - "$br" "$REL" opt
}
# Preuves en réel de fin de voie : back puis front, au plus MAX_TOURS_REEL tours ; un rouge donne une passe de
# correction par côté rouge, puis un nouveau déploiement et le rejeu des seules cartes rouges. Un non joué ne donne
# jamais de passe. Le lot continue toujours : des preuves encore rouges referont refuser `cycle-lot passe`.
# Moment `final` (après la CI verte) : un seul tour, toutes les cartes, aucune passe de correction ; rend 1 sur un rouge.
preuves_de_voie() {  # <moment : voies | apres-fin | final>
  local moment=$1 cartes exclues apps=() app tour R r cotes_rouges tours=$MAX_TOURS_REEL libelle
  local -A cartes_cote=()
  REEL_VERDICTS=()
  if [ "$moment" = voies ]; then
    # le code des branches -vB/-vC n'est sur la branche du lot qu'après la FUSION, et les cartes de FIN pas encore
    # écrites : leurs preuves seraient rouges à tort
    cartes=$(cartes_du_lot '^[ABC]$' 0)
    exclues=$(comm -13 <(tr ',' '\n' <<<"$cartes" | sort) <(cartes_du_lot '^(A|B|C|FIN)$' 1 | tr ',' '\n' | sort) | sort -n | paste -sd, -)
    [ -n "$exclues" ] && note "REEL : cartes $exclues (branches -vB/-vC pas encore fusionnées, ou étapes de FIN) : pas jouées à la fin des voies, mais au rejeu final"
  else
    cartes=$(cartes_du_lot '^(A|B|C|FIN)$' 1)
  fi
  [ "$moment" = final ] && tours=1
  [ -n "$cartes" ] || { note "REEL : aucune carte dans les étapes du lot : pas de preuves de fin de voie"; return 0; }
  for app in back front; do lot_a_cote "$app" && { apps+=("$app"); cartes_cote[$app]=$cartes; }; done
  local manque=""
  [ -z "$REEL_BACK_URL" ] && manque=REEL_BACK_URL
  [[ " ${apps[*]} " == *" front "* ]] && [ -z "$REEL_FRONT_URL" ] && manque="${manque:+$manque, }REEL_FRONT_URL"
  [ -n "$manque" ] && { note "REEL : réglage manquant dans lot.conf ($manque) : preuves de fin de voie non jouées"; return 0; }
  REEL_COMMIT_BACK_SERVI=""
  note "##### REEL : preuves en réel de fin de voie ($moment), cible $REEL_CIBLE, côtés ${apps[*]}, cartes $cartes"
  for ((tour = 1; tour <= tours; tour++)); do
    libelle=$tour
    case $moment in
      voies) R=$LOGS/$PREFIX-reel/$tour ;;
      apres-fin) R=$LOGS/$PREFIX-reel/apres-fin-$tour ;;
      final) R=$LOGS/$PREFIX-reel/final; libelle=final ;;
    esac
    mkdir -p "$R"
    cotes_rouges=()
    for app in "${apps[@]}"; do
      reel_cote "$app" "$libelle" "${cartes_cote[$app]}" "$R"
      REEL_VERDICTS[$app]=$REEL_VERDICT
      if [ "$REEL_VERDICT" = rouge ]; then
        cotes_rouges+=("$app")
        [ -n "$REEL_ROUGES" ] && cartes_cote[$app]=$REEL_ROUGES  # rejeu des seules cartes rouges
      fi
    done
    [ ${#cotes_rouges[@]} -eq 0 ] && return 0
    # rouge au rejeu final : écrit tel quel, la main revient à l'agent par le hook de fin de job, comme un rouge de CI
    [ "$moment" = final ] && return 1
    if [ "$tour" -ge "$MAX_TOURS_REEL" ]; then
      note "REEL : preuves encore rouges après $tour tour(s) ($(for app in "${cotes_rouges[@]}"; do printf '%s : cartes %s ; ' "$app" "${cartes_cote[$app]}"; done | sed 's/ ; $//')) : le lot continue vers la FIN, elles referont refuser cycle-lot passe"
      return 1
    fi
    for app in "${cotes_rouges[@]}"; do
      reel_correction "$app" "$tour" "$R" "${cartes_cote[$app]}"; r=$?
      if [ "$r" -ne 0 ]; then
        note "REEL : $app : passe de correction en échec (rc=$r) : preuves rouges laissées en l'état, le lot continue"
        return 1
      fi
    done
    apps=("${cotes_rouges[@]}")
  done
}
# Rejeu final : garde « préprod libre », déploiement de la tête finale du back (sauté si la route de santé la sert déjà), rejeu
# de toutes les cartes du lot (branches -vB/-vC fusionnées et étapes de FIN comprises), back puis front, sans passe de
# correction. Les lignes `REEL :` de conclusion sont stables et gardées dans REEL_FINAL_LIGNES : elles sont écrites
# les dernières du log de chaîne (reel_final_conclure), après la ligne de fin du lot, pour que l'agent les trouve en
# dernier et recopie la toute dernière. Rend 0 : aucun rouge, dossier pour `cycle-lot passe --reel` écrit ; 1 : rouge ;
# 3 : reporté (préprod occupée) ou aucun rapport de preuves.
REEL_FINAL_LIGNES=()
reel_final() {  # pose aussi REEL_FINAL_RESUME (« back vert, front non joué », « reporté »…) pour la ligne de fin du lot
  local occupee R app rouges=() cmd="$HERE/run-reel.sh $LOT --deployer"
  REEL_FINAL_RESUME="reporté"; REEL_FINAL_LIGNES=()
  occupee=$(preprod_occupee | sed 's/^\(.*\) en \(.*\)$/le cycle \1, étape \2/' | paste -sd';' - | sed 's/;/ ; /g')
  if [ -n "$occupee" ]; then
    REEL_FINAL_LIGNES=("REEL : final reporté (préprod occupée par $occupee)"
                       "REEL : commande à lancer quand la préprod sera libre : $cmd")
    return 3
  fi
  R=$LOGS/$PREFIX-reel/final
  # un rejeu final précédent (relance, --deployer) ne laisse rien : rapports d'une autre tête, budget déjà entamé
  rm -rf "${R:?}"
  preuves_de_voie final
  REEL_FINAL_RESUME=$(for app in back front; do [ -n "${REEL_VERDICTS[$app]:-}" ] && printf '%s %s, ' "$app" "${REEL_VERDICTS[$app]}"; done | sed 's/, $//')
  REEL_FINAL_RESUME=${REEL_FINAL_RESUME:-rien de joué}
  for app in back front; do [ "${REEL_VERDICTS[$app]:-}" = rouge ] && rouges+=("$app"); done
  if [ ${#rouges[@]} -gt 0 ]; then
    REEL_FINAL_LIGNES=("REEL : final rouge (${rouges[*]}) : aucune passe de correction à ce stade, la main revient à l'agent (rapports sous $R ; après correction : $cmd)")
    return 1
  fi
  if compgen -G "$R/*/rapport.json" >/dev/null; then
    REEL_FINAL_LIGNES=("REEL : dossier pour cycle-lot passe --reel : $R")
    return 0
  fi
  REEL_FINAL_LIGNES=("REEL : final sans rapport de preuves (côtés non joués ou rien à jouer) : rien à donner à cycle-lot passe --reel ; à rejouer : $cmd")
  return 3
}
reel_final_conclure() { local l; for l in "${REEL_FINAL_LIGNES[@]}"; do note "$l"; done; }

prochaine() {  # <phase> [<repo> : la file de ce dépôt seulement]
  local ph=$1 rp=${2:-}
  grep -vE '^[[:space:]]*(#|$)' "$ETAPES" | while read -r nom phase repo reste; do
    [ "$phase" = "$ph" ] || continue
    [ -z "$rp" ] || [ "$repo" = "$rp" ] || continue
    grep -qx "$nom" "$FAITES" 2>/dev/null || { echo "$nom $phase $repo $reste"; break; }
  done
}

# Déroule toutes les étapes d'une phase, dans l'ordre d'etapes.txt (relu à chaque étape, modifiable à chaud).
phase() {  # <phase> [<repo>]
  local ph=$1 rp=${2:-} ok=0 ko="" ligne r
  VOIE=$ph${rp:+-$rp}
  while :; do
    ligne=$(prochaine "$ph" "$rp")
    [ -z "$ligne" ] && break
    set -- $ligne
    if [ "${1#FUSION}" != "$1" ]; then fusion "$@"
    elif [ "$ph" = FIN ] && [ "$4" = - ] && meca_active; then fin_appli "$@"
    else etape "$@"; fi
    r=$?
    # une passe qui vient d'ouvrir la PR du lot a déclenché sa CI : étiquette posée, run annulé
    [ "$MODE" = impl ] && ci_pause
    # r=2 : l'étape n'a pas tourné (ni créneau ni mémoire) ; la noter faite la ferait sauter à la relance.
    [ "$r" -eq 2 ] || echo "$1" >>"$FAITES"
    case $r in
      0) ok=$((ok + 1)) ;;
      2) note "##### phase $VOIE arrêtée à $1 (créneau, mémoire, ou commande de la partie mécanique non jouée)"; echo "$ok:$ko $1" >"$LOGS/$PREFIX-bilan-$VOIE"; return 2 ;;
      *) ko="$ko $1"; note "##### étape $1 en échec, la phase continue" ;;
    esac
  done
  note "##### phase $VOIE terminée : $ok étapes OK, en échec :${ko:- aucune}"
  echo "$ok:$ko" >"$LOGS/$PREFIX-bilan-$VOIE"
  [ -z "$ko" ]
}

note "##### $PREFIX $MODE lancée (lot $LOT, $MAX_VOIES créneaux Claude)"
case $MODE in
  pre)
    phase PRE; r=$?
    if [ -s "$LOT/questions-arbitrage.md" ]; then
      note "##### ARBITRAGES EN ATTENTE : $LOT/questions-arbitrage.md, à trancher (« $TITRE_DECISIONS ») ou à poser à $NOM_HUMAIN si une question est [BLOQUANTE], avant 'impl'"
    fi
    exit $r
    ;;
  impl)
    # l'agent tranche les arbitrages avec les règles du projet (« $TITRE_DECISIONS ») ; une question [BLOQUANTE]
    # attend la réponse de l'humain (« $TITRE_REPONSES »)
    if [ -s "$LOT/questions-arbitrage.md" ] && ! grep -qF -e "$TITRE_DECISIONS" -e "$TITRE_REPONSES" "$LOT/arbitrages.md" 2>/dev/null; then
      note "ABANDON : questions-arbitrage.md sans « $TITRE_DECISIONS » ni « $TITRE_REPONSES » dans arbitrages.md"; exit 1
    fi
    if grep -q "\[BLOQUANTE\]" "$LOT/questions-arbitrage.md" 2>/dev/null && ! grep -qF "$TITRE_REPONSES" "$LOT/arbitrages.md" 2>/dev/null; then
      note "ABANDON : question [BLOQUANTE] sans « $TITRE_REPONSES » dans arbitrages.md (cycle-lot arret)"; exit 1
    fi
    # une carte = une passe : refuser une étape de voie (A, B ou C) qui en porte plusieurs
    multi=$(grep -vE '^[[:space:]]*(#|$)' "$ETAPES" | awk '$2 ~ /^[ABC]$/ && $4 ~ /,/ {print $1 "(" $4 ")"}' | tr '\n' ' ')
    [ -n "$multi" ] && { note "ABANDON : étapes à plusieurs cartes, une carte = une passe : $multi"; exit 1; }
    # chaque voie a son arbre de travail sur un dépôt, donc sa branche : feat/<ver>-lot, puis -vB et -vC
    memes=$(grep -vE '^[[:space:]]*(#|$)' "$ETAPES" | awk '$2 ~ /^[ABC]$/ {print $3, $5, $2}' | sort -u \
            | awk '{k = $1 " " $2; n[k]++; v[k] = v[k] $3} END {for (k in n) if (n[k] > 1) printf "%s (voies %s) ", k, v[k]}')
    [ -n "$memes" ] && { note "ABANDON : deux voies sur la même branche du même dépôt, chacune a son worktree donc sa branche (-vB, -vC, fusionnée par une étape FUSION en FIN) : $memes"; exit 1; }
    # CI pendant un lot : aucun prompt du lot ne déclenche, n'attend ni ne relance la CI. Une consigne de CI recopiée
    # d'un ancien prompt ferait attendre une passe sur des runs en pause.
    vieux=$(grep -nHE 'gh pr (close|reopen)|close/reopen|gh run rerun|suis la CI' "$LOT"/common-*.md "$LOT"/step-*.md 2>/dev/null | head -n 5)
    [ -n "$vieux" ] && { note "ABANDON : consignes de CI dans les prompts du lot (la CI ne tourne qu'en fin de lot, voir README) : $(echo "$vieux" | sed "s#$LOT/##" | cut -c1-140 | tr '\n' ' ')"; exit 1; }
    # Scénario de rejeu : une carte marquée `rejeu` n'entre pas en développement sans son scénario, écrit en PRE dans
    # <lot>/etudes/rejeu-<carte>.md ; la revue vérifie qu'il existait avant le premier commit de la carte, ce que cette
    # garde rend sûr. Sur un lot réel, des défauts de traitement en continu ne se voyaient en réel qu'au bout de 4 à 12 h
    # d'observation, au prix de trois reprises.
    sans_scenario=$(cartes_rejeu_etapes | while read -r c nom; do
                      if [ "$c" = - ]; then echo "étape $nom (marquée rejeu sans carte)"
                      elif [ ! -s "$LOT/etudes/rejeu-$c.md" ]; then echo "carte $c (étape $nom)"; fi
                    done | paste -sd';' - | sed 's/;/ ; /g')
    [ -n "$sans_scenario" ] && { note "ABANDON : scénario de rejeu absent : $sans_scenario ; attendu : $LOT/etudes/rejeu-<carte>.md non vide, écrit en PRE (README, « Scénario de rejeu »)"; exit 1; }
    rm -f "$LOT/.ci-fin"  # laissée par un lanceur mort pendant son étape CI
    noter_departs
    for c in $(grep -vE '^[[:space:]]*(#|$)' "$ETAPES" | awk '$2 ~ /^[ABC]$/ && $4 != "-" {print $4}' | tr ',' ' '); do
      trello_wip "$c"
    done
    ci_pause debut
    # la voie C est facultative : elle ne part que si etapes.txt lui donne des étapes au lancement
    avec_c=""; [ -n "$(prochaine C)" ] && avec_c=1
    E2E_PORT=$E2E_PORT_A phase A & pa=$!
    E2E_PORT=$E2E_PORT_B phase B & pb=$!
    [ -n "$avec_c" ] && { E2E_PORT=$E2E_PORT_C phase C & pc=$!; }
    wait $pa; ra=$?; wait $pb; rb=$?
    rvc=0; [ -n "$avec_c" ] && { wait $pc; rvc=$?; }
    VOIE=
    note "##### voies terminées : A rc=$ra, B rc=$rb${avec_c:+, C rc=$rvc}"
    if [ "$ra" -eq 2 ] || [ "$rb" -eq 2 ] || [ "$rvc" -eq 2 ]; then note "##### lot arrêté avant FIN (créneau ou mémoire)"; ci_reprise; exit 1; fi
    # preuves en réel de fin de voie (REEL_FIN_DE_VOIE=1) : sur la préprod libre, sinon après la FIN, sans bloquer le lot
    reel_apres_fin=""
    if [ "$REEL_FIN_DE_VOIE" = 1 ]; then
      occupee=$(preprod_occupee | paste -sd, - | sed 's/,/, /g')
      if [ -n "$occupee" ]; then
        note "REEL : préprod occupée ($occupee) : preuves de fin de voie reportées après la FIN"; reel_apres_fin=1
      else
        preuves_de_voie voies
      fi
    fi
    fin_repos=$(grep -vE '^[[:space:]]*(#|$)' "$ETAPES" | awk '$2 == "FIN" {print $3}' | sort -u | tr '\n' ' ')
    if [ "$FIN_PARALLELE" = 1 ] && [ "$(wc -w <<<"$fin_repos")" -ge 2 ]; then
      note "##### phase FIN en $(wc -w <<<"$fin_repos") files parallèles : $fin_repos(parties mécaniques une à la fois)"
      pids=()
      ports=("$E2E_PORT_A" "$E2E_PORT_B" "$E2E_PORT_C") i=0  # un port d'e2e par file, comme pour les voies A, B et C
      for rp in $fin_repos; do E2E_PORT=${ports[i]:-$((E2E_PORT_A + i))} phase FIN "$rp" & pids+=($!); i=$((i + 1)); done
      rf=0
      for p in "${pids[@]}"; do wait "$p"; r=$?; [ "$r" -eq 0 ] || { [ "$rf" -eq 2 ] || rf=$r; }; done
      VOIE=
      note "##### phase FIN terminée (files parallèles), rc=$rf"
    else
      phase FIN; rf=$?
    fi
    VOIE=
    if [ -n "$reel_apres_fin" ]; then
      occupee=$(preprod_occupee | paste -sd, - | sed 's/,/, /g')
      if [ -n "$occupee" ]; then
        note "REEL : préprod toujours occupée après la FIN ($occupee) : preuves de fin de voie non jouées (le rejeu final, après la CI, les joue si la préprod est libre)"
      else
        preuves_de_voie apres-fin
      fi
    fi
    balayer_cartes
    ci_jouee=""
    if [ "$ra" -eq 0 ] && [ "$rb" -eq 0 ] && [ "$rvc" -eq 0 ] && [ "$rf" -eq 0 ]; then
      ci_fin; rc=$?; ci_jouee=1
    else
      ci_reprise; rc=1
    fi
    # rejeu final des preuves en réel, sur les têtes que la CI vient de juger, seulement si elle est verte des deux côtés
    rreel=0 final=""
    if [ "$REEL_FIN_DE_VOIE" = 1 ]; then
      if [ -n "$ci_jouee" ] && [ "$rc" -eq 0 ]; then
        reel_final; rreel=$?
        final=$REEL_FINAL_RESUME
      else
        final="pas joué (CI)"
        REEL_FINAL_LIGNES=("REEL : pas de rejeu final : CI de fin de lot pas verte$([ -z "$ci_jouee" ] && echo " (pas lancée, lot en échec avant)") ; une fois la CI verte : $HERE/run-reel.sh $LOT --deployer")
      fi
    fi
    note "##### $PREFIX terminé : A rc=$ra, B rc=$rb${avec_c:+, C rc=$rvc}, FIN rc=$rf, CI rc=$rc${final:+, REEL final : $final}"
    reel_final_conclure
    [ "$ra" -eq 0 ] && [ "$rb" -eq 0 ] && [ "$rvc" -eq 0 ] && [ "$rf" -eq 0 ] && [ "$rc" -eq 0 ] && [ "$rreel" -ne 1 ]
    ;;
  reel-final)
    # à la demande (run-reel.sh --deployer) : même enchaînement qu'en fin d'impl, ni CI ni passe Claude
    reel_final; r=$?; reel_final_conclure; exit $r
    ;;
  *) echo "mode inconnu : $MODE" >&2; exit 64 ;;
esac
