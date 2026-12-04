#!/usr/bin/env bash
# Hook ACTIONS_RUNNER_HOOK_JOB_COMPLETED des runners auto-hébergés : relâche le créneau pris par debut-job.sh
# (le `sleep` détaché qui tient le verrou flock). Sans état, rien à faire : le job est parti sans créneau.
set -uo pipefail
HERE=$(dirname "$(realpath "$0")")
ETAT=${CI_CRENEAU_ETAT:?CI_CRENEAU_ETAT absent du .env du runner}
LOG=${CI_CRENEAU_LOG:-${XDG_STATE_HOME:-$HOME/.local/state}/run-lot/creneaux.log}
mkdir -p "$(dirname "$LOG")"
# fin du job pour un moniteur (etat-job.sh, facultatif) ; sans effet si le hook de début l'a refusé
[ -f "$HERE/etat-job.sh" ] && { bash "$HERE/etat-job.sh" termine >/dev/null 2>&1 || true; }
[ -s "$ETAT" ] || exit 0
read -r pid creneau debut <"$ETAT"
if [ "$(ps -o comm= -p "$pid" 2>/dev/null)" = sleep ]; then kill "$pid" 2>/dev/null; fi
rm -f "$ETAT"
echo "$(date -Is) [${GITHUB_REPOSITORY:-?} ${GITHUB_JOB:-?} run ${GITHUB_RUN_ID:-?}] créneau $creneau rendu après $(( $(date +%s) - debut )) s" | tee -a "$LOG"
exit 0
