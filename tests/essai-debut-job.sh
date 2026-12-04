#!/usr/bin/env bash
# Essai à blanc du hook de début de job des runners auto-hébergés (ci-runner/debut-job.sh), sans runner GitHub : le
# verrou de la CI locale (slots/ci-locale.lock) est tenu par un faux job de CI (un `sleep` qui hérite du verrou, un
# processus nommé Runner.Worker dans le même cgroup, la ligne ci-locale.qui) ou par une partie mécanique de lot (faux
# run-lot.sh vivant, marque partie-mecanique), les délais sont ramenés à quelques
# secondes (CI_ATTENTE_S, CI_ATTENTE_CI_MAX_S, CI_PAS_S). Faux systemctl (aucune unit).
#   bash tests/essai-debut-job.sh      (sortie 0 = tout passe ; une trentaine de secondes)
set -uo pipefail
ICI=$(cd "$(dirname "$0")" && pwd)
RACINE=$(dirname "$ICI")
T=$(mktemp -d "${TMPDIR:-/tmp}/essai-debut-job-XXXXXX")
pids=()
nettoyer() { for p in "${pids[@]}"; do kill "$p" 2>/dev/null; done; rm -rf "$T"; }
trap nettoyer EXIT
ECHECS=0
verifier() { if eval "$1"; then echo "  ok   $2"; else echo "  ÉCHEC $2"; ECHECS=$((ECHECS + 1)); fi; }

mkdir -p "$T/ci-runner" "$T/slots" "$T/bin"
cp "$RACINE/ci-runner/debut-job.sh" "$RACINE/ci-runner/fin-job.sh" "$T/ci-runner/"
printf '#!/bin/sh\nexit 0\n' >"$T/bin/systemctl"                         # aucune unit : ni job lourd ni job de données
# processus nommé comme celui du runner (un script lancé par son shebang porte son nom de fichier ; une copie de
# `sleep` ne convient pas : coreutils multi-appels refuse un autre nom)
printf '#!/bin/bash\ntrap '"'"'kill $!; exit'"'"' TERM\nsleep "$1" & wait\n' >"$T/bin/Runner.Worker"
chmod +x "$T/bin/systemctl" "$T/bin/Runner.Worker"
export PATH="$T/bin:$PATH" CI_CRENEAU_LOG="$T/creneaux.log" MAX_VOIES=3 SEUIL_MIO=1 CI_PAS_S=1
export GITHUB_REPOSITORY=exemple/app-front GITHUB_JOB=e2e GITHUB_RUN_ID=2 GITHUB_EVENT_NAME=pull_request \
  GITHUB_BASE_REF=release/9.9.9 GITHUB_HEAD_REF=essai/branche-hors-lot CI_CRENEAU_ETAT="$T/front.etat"
VERROU=$T/slots/ci-locale.lock QUI=$T/slots/ci-locale.qui

tenir() {  # <secondes> [qui] : un faux job de CI tient le verrou de la CI locale (son `sleep` l'hérite)
  ( exec 9>"$VERROU"; flock 9; exec sleep "$1" ) &
  local p=$!; pids+=("$p")
  until ! flock -n "$VERROU" true; do sleep 0.1; done
  if [ -n "${2:-}" ]; then echo "$p $(date +%s) $2" >"$QUI"; else rm -f "$QUI"; fi
  DETENTEUR=$p
}
liberer() { kill "$DETENTEUR" 2>/dev/null; wait "$DETENTEUR" 2>/dev/null; }
debut() { : >"$T/creneaux.log"; local t=$SECONDS; bash "$T/ci-runner/debut-job.sh" >/dev/null 2>&1; rc=$?; duree=$((SECONDS - t)); }
fin() { bash "$T/ci-runner/fin-job.sh" >/dev/null 2>&1; }
lignes() { grep -c "$1" "$T/creneaux.log"; }

"$T/bin/Runner.Worker" 600 & pids+=($!)  # le « runner » du faux job de CI, vivant pendant tout l'essai

echo "1. PR de lot derrière un job de CI vivant : l'attente dépasse les 40 min (ici 2 s), jusqu'à la fin de l'autre"
tenir 6 "exemple/app-back tests run 1"
CI_ATTENTE_S=2 CI_ATTENTE_CI_MAX_S=30 debut
verifier '[ $rc -eq 0 ] && [ $duree -ge 5 ] && ! grep -q CI-LOCALE-RESSOURCES "$T/creneaux.log"' "job parti après la fin de l'autre ($duree s), pas refusé à 2 s"
verifier '[ "$(lignes "attente de la fin de l.autre job")" -eq 1 ] && grep -q "(exemple/app-back tests run 1, vivant) : jusqu.à 30 s" "$T/creneaux.log"' \
  "une seule ligne d'attente dans creneaux.log pour ~6 tours, détenteur nommé"
verifier 'grep -q "verrou de la CI locale pris après" "$T/creneaux.log" && grep -q "créneau 1 pris" "$T/creneaux.log"' "verrou puis créneau pris"
verifier 'grep -q " exemple/app-front e2e run 2$" "$QUI" && [ "$(ps -o comm= -p "$(cut -d" " -f1 "$QUI")")" = sleep ]' \
  "ci-locale.qui désigne le sleep de ce job"
fin
verifier 'flock -n "$VERROU" true' "fin-job.sh rend le verrou"

echo "2. détenteur non identifié (pas de ci-locale.qui) : refus à l'attente d'avant"
tenir 20
CI_ATTENTE_S=2 CI_ATTENTE_CI_MAX_S=30 debut
verifier '[ $rc -eq 1 ] && [ $duree -lt 6 ] && grep -q "CI-LOCALE-RESSOURCES : un autre job de CI occupe la machine depuis" "$T/creneaux.log"' "refusé vers 2 s ($duree s)"
liberer

echo "3. sleep resté seul (aucun Runner.Worker dans son cgroup) : pas un job vivant, refus à l'attente d'avant"
tenir 20 "exemple/app-back tests run 3"
CI_WORKER_COMM=Absent.Worker CI_ATTENTE_S=2 CI_ATTENTE_CI_MAX_S=30 debut
verifier '[ $rc -eq 1 ] && [ $duree -lt 6 ] && grep -q "détenteur non identifié" "$T/creneaux.log"' "refusé vers 2 s ($duree s)"
liberer

echo "4. job de CI vivant mais plafond atteint : refus, avec le plafond dans le journal"
tenir 20 "exemple/app-back tests run 4"
CI_ATTENTE_S=1 CI_ATTENTE_CI_MAX_S=3 debut
verifier '[ $rc -eq 1 ] && [ $duree -ge 3 ] && [ $duree -lt 8 ] && grep -q "plafond d.attente de ce job atteint (3 s)" "$T/creneaux.log"' "refusé au plafond ($duree s)"
liberer

echo "5. run de livraison derrière un job de CI vivant : comportement inchangé (double de l'attente, sans plafond)"
tenir 20 "exemple/app-back tests run 5"
GITHUB_EVENT_NAME=push CI_ATTENTE_S=2 CI_ATTENTE_CI_MAX_S=30 debut
verifier '[ $rc -eq 1 ] && [ $duree -ge 4 ] && [ $duree -lt 8 ] && ! grep -q plafond "$T/creneaux.log"' "refusé au double de l'attente ($duree s)"
liberer

echo "6. ni créneau ni mémoire : une ligne d'attente au changement d'état, refus à l'attente d'avant"
SEUIL_MIO=99999999 CI_ATTENTE_S=3 debut
verifier '[ $rc -eq 1 ] && [ "$(lignes "attente mémoire")" -eq 1 ] && grep -q "ni créneau ni mémoire en 3 s" "$T/creneaux.log"' \
  "une ligne « attente mémoire » pour ~3 tours, puis refus"

echo "7. verrou obtenu après le délai des créneaux, mémoire absente à cet instant : le compteur repart, pas de refus immédiat"
tenir 4 "exemple/app-back tests run 7"
SEUIL_MIO=99999999 CI_ATTENTE_S=2 CI_ATTENTE_CI_MAX_S=30 CI_ATTENTE_MIN_S=3 debut
verifier '[ $rc -eq 1 ] && [ $duree -ge 6 ] && [ $duree -lt 12 ] && [ "$(lignes "attente mémoire")" -eq 1 ] && grep -q "verrou de la CI locale pris" "$T/creneaux.log"' \
  "refus après une vraie attente de la mémoire ($duree s), pas à la prise du verrou"
liberer

echo "8. verrou tenu par une partie mécanique de lot (run-lot.sh vivant, marque partie-mecanique) : attendue comme un job de CI"
# faux lanceur : un script nommé run-lot.sh qui prend le verrou comme mecanique() et écrit la marque
mkdir -p "$T/atelier"
printf '#!/bin/bash\nexec 9>"$1"; flock 9; echo "$$ $(date +%%s) partie-mecanique essai-100 FINF" >"$2"; sleep "$3"\n' >"$T/atelier/run-lot.sh"
chmod +x "$T/atelier/run-lot.sh"
rm -f "$QUI"; "$T/atelier/run-lot.sh" "$VERROU" "$QUI" 6 & pids+=($!); M=$!
until [ -s "$QUI" ]; do sleep 0.1; done
CI_ATTENTE_S=2 CI_ATTENTE_CI_MAX_S=30 debut
verifier '[ $rc -eq 0 ] && [ $duree -ge 4 ] && ! grep -q CI-LOCALE-RESSOURCES "$T/creneaux.log"' "job parti après la fin de la partie mécanique ($duree s), pas refusé à 2 s"
verifier '[ "$(lignes "attente de la fin de la partie mécanique d.un lot (partie mécanique essai-100 FINF, vivante) : jusqu.à 30 s")" -eq 1 ]' \
  "une ligne d'attente, partie mécanique nommée"
fin
echo "9. marque partie-mecanique d'un lanceur mort (pid d'un autre processus) : détenteur non identifié, refus à l'attente d'avant"
tenir 20
echo "$DETENTEUR $(date +%s) partie-mecanique essai-100 FINF" >"$QUI"
CI_ATTENTE_S=2 CI_ATTENTE_CI_MAX_S=30 debut
verifier '[ $rc -eq 1 ] && [ $duree -lt 6 ] && grep -q "détenteur non identifié" "$T/creneaux.log"' "refusé vers 2 s ($duree s)"
liberer
echo "10. partie mécanique vivante, plafond atteint : refus qui la nomme"
rm -f "$QUI"; "$T/atelier/run-lot.sh" "$VERROU" "$QUI" 20 & pids+=($!); M=$!
until [ -s "$QUI" ]; do sleep 0.1; done
CI_ATTENTE_S=1 CI_ATTENTE_CI_MAX_S=3 debut
verifier '[ $rc -eq 1 ] && grep -q "CI-LOCALE-RESSOURCES : une partie mécanique de lot (partie mécanique essai-100 FINF) occupe la machine" "$T/creneaux.log"' "refusé au plafond, partie mécanique nommée"
kill "$M" 2>/dev/null; wait "$M" 2>/dev/null

echo "11. plafond par job (CI_PLAFONDS_JOBS, motifs du shell, le premier qui répond) : refus au plafond de ce job"
until flock -n "$VERROU" true; do sleep 0.2; done  # le sleep du faux run-lot.sh de la section 10 le tient encore
tenir 20 "exemple/app-back tests run 11"
touch "$T/tests-fichier"  # un fichier du dossier courant qui répondrait au motif `tests*` ne doit rien changer
pushd "$T" >/dev/null; CI_ATTENTE_S=1 CI_PLAFONDS_JOBS="tests*=30 e2e=3 e*=30" debut; popd >/dev/null
verifier '[ $rc -eq 1 ] && [ $duree -ge 3 ] && [ $duree -lt 8 ] && grep -q "plafond d.attente de ce job atteint (3 s)" "$T/creneaux.log"' "plafond de e2e (3 s), pas celui de e* ($duree s)"
liberer

echo
[ "$ECHECS" -eq 0 ] && echo "TOUT PASSE" || { echo "$ECHECS ÉCHEC(S)"; cat "$T/creneaux.log"; }
[ "$ECHECS" -eq 0 ]
