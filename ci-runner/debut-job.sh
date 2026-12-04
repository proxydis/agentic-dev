#!/usr/bin/env bash
# Hook ACTIONS_RUNNER_HOOK_JOB_STARTED des runners GitHub auto-hébergés d'une machine qui fait aussi tourner les lots
# (run-lot.sh). À poser dans le `.env` de chaque runner, avec ses réglages (modèle : runner.example.env, à côté) :
#   ACTIONS_RUNNER_HOOK_JOB_STARTED=<ce dossier>/debut-job.sh
#   ACTIONS_RUNNER_HOOK_JOB_COMPLETED=<ce dossier>/fin-job.sh
#
# Un job de CI est un job lourd : il prend un créneau du lanceur des lots, avec les mêmes règles qu'une passe Claude de
# run-lot.sh (créneaux flock de CI_SLOTS, par défaut le dossier slots/ de run-lot.sh, jobs lourds extérieurs comptés,
# SEUIL_MIO de MemAvailable). Le créneau est tenu par un `sleep` détaché qui hérite du verrou : le hook rend la main, le
# job tourne, et fin-job.sh (ou, à défaut, le nettoyage des processus orphelins du runner en fin de job) le relâche.
#
# Un seul job de CI à la fois sur la machine (verrou slots/ci-locale.lock, que prend aussi la partie mécanique d'un lot
# de run-lot.sh) : deux jobs ensemble font passer le runner en swap et ralentissent les deux, pour la même durée totale.
# Au bout de l'attente permise (CI_ATTENTE_S), le job part sans créneau s'il reste SEUIL_MIO de mémoire disponible.
# Sinon, ou pendant un job « seul sur la machine » (CI_UNITES_SEULES), il échoue avec la marque CI-LOCALE-RESSOURCES :
# l'étape CI de run-lot.sh relance une fois un job tombé pour cette raison (MOTIFS_NON_CODE).
# Derrière un autre job de CI vivant, ou une partie mécanique de lot vivante (marque « partie-mecanique » de
# run-lot.sh), une PR de lot (vers release/**) attend jusqu'au plafond de son job (CI_PLAFONDS_JOBS, sous son
# `timeout-minutes`) au lieu d'être refusée au bout de CI_ATTENTE_S ; un run de livraison garde sa règle. Motif : sur une
# machine seule à porter la CI, les e2e du front, en file derrière trois tranches de tests du back, étaient refusés à
# 40 min, puis relancés : 40 min perdues et une relance. Journal CI_CRENEAU_LOG : une ligne au changement d'état.
# Réglages d'essai : CI_ATTENTE_S, CI_ATTENTE_CI_MAX_S, CI_PAS_S, CI_ATTENTE_MIN_S, CI_WORKER_COMM
# (tests/essai-debut-job.sh).
set -uo pipefail
HERE=$(dirname "$(realpath "$0")")
SLOTS=${CI_SLOTS:-$HERE/../slots}
mkdir -p "$SLOTS"
MAX_VOIES=${MAX_VOIES:-3}
SEUIL_MIO=${SEUIL_MIO:-3072}
ETAT=${CI_CRENEAU_ETAT:?CI_CRENEAU_ETAT absent du .env du runner}
LOG=${CI_CRENEAU_LOG:-${XDG_STATE_HOME:-$HOME/.local/state}/run-lot/creneaux.log}
mkdir -p "$(dirname "$LOG")"
APP=/sys/fs/cgroup/user.slice/user-$(id -u).slice/user@$(id -u).service/app.slice
# Units systemd des agents (préfixe <agent>-) comptées comme jobs lourds extérieurs, comme dans run-lot.sh.
AGENTS_RE=${AGENTS_RE:-'^(dev|relecteur)[-0-9]'}
# Units qui tiennent la machine seules (jobs de données, par exemple) : expression régulière sur le nom de l'unit, vide
# par défaut. Une unit active qui y répond compte pour tous les créneaux, et un job de CI qui n'a pas eu de créneau
# pendant qu'elle tourne est refusé au lieu de partir sans créneau.
CI_UNITES_SEULES=${CI_UNITES_SEULES:-}
# Attente permise et plafond par job : « <motif du nom du job>=<secondes> », séparés par des espaces, motifs du shell
# (`tests*`), le premier qui répond l'emporte. Le plafond reste sous le délai du job (`timeout-minutes` du workflow, qui
# compte ce hook) moins sa durée et 5 min : un job coupé par GitHub finit `cancelled`, que l'étape CI de run-lot.sh ne
# relance pas. Jamais plus de 150 min. Sans plafond pour un job : son attente permise (pas d'attente prolongée).
CI_ATTENTE_JOBS=${CI_ATTENTE_JOBS:-}
CI_PLAFONDS_JOBS=${CI_PLAFONDS_JOBS:-}
valeur_du_job() {  # <liste motif=valeur> : la valeur du premier motif qui répond au job, rien sinon
  local e l
  read -ra l <<<"$1"  # sans expansion des motifs sur les fichiers du dossier courant
  for e in "${l[@]}"; do
    # shellcheck disable=SC2053
    [[ ${GITHUB_JOB:-} == ${e%%=*} ]] && { echo "${e#*=}"; return; }
  done
}
qui="${GITHUB_REPOSITORY:-?} ${GITHUB_JOB:-?} run ${GITHUB_RUN_ID:-?}"
# Attente permise, prise sur le délai du job (40 min par défaut). Avec un seul job de CI à la fois (plus bas), un job
# peut attendre tous les autres.
attente_max=$(valeur_du_job "$CI_ATTENTE_JOBS"); attente_max=${CI_ATTENTE_S:-${attente_max:-2400}}
# Attente derrière un autre job de CI vivant : tant que le verrou de la CI locale est tenu par un job de CI vivant (ou
# une partie mécanique de lot), le refus au bout de l'attente permise ne vaut plus pour une PR de lot : l'attente est
# prolongée jusqu'au plafond du job (CI_PLAFONDS_JOBS ; CI_ATTENTE_CI_MAX_S le fixe pour tous les jobs).
plafond_ci=$(valeur_du_job "$CI_PLAFONDS_JOBS"); plafond_ci=${plafond_ci:-$attente_max}
plafond_ci=${CI_ATTENTE_CI_MAX_S:-$plafond_ci}
[ "$plafond_ci" -gt 9000 ] && plafond_ci=9000
[ "$plafond_ci" -lt "$attente_max" ] && plafond_ci=$attente_max
PAS=${CI_PAS_S:-20}
# Run de livraison : un push de develop, de master ou d'une release, une PR vers master ou un dispatch. Personne ne
# relance ces runs hors du cycle de lot : au bout de l'attente, ils partent sans créneau dès qu'il reste
# SEUIL_LIVRAISON_MIO (2 Gio, au lieu de SEUIL_MIO), plutôt que d'échouer. Une PR de lot (vers release/**) garde la
# règle d'origine : run-lot.sh la relance.
livraison=1
[ "${GITHUB_EVENT_NAME:-}" = pull_request ] && case ${GITHUB_BASE_REF:-} in release/*) livraison=0 ;; esac
SEUIL_SANS_CRENEAU=$SEUIL_MIO
[ "$livraison" = 1 ] && SEUIL_SANS_CRENEAU=${SEUIL_LIVRAISON_MIO:-2048}
# Même seuil pour tous les jobs, comme pour une passe Claude. Un job peut monter au-delà, mais un seuil égal à son pic
# ne le laisserait jamais partir sur une petite machine : le reste passe en swap, et la borne MemoryHigh de l'unité du
# runner le freine avant qu'il ne prenne la machine (un analyseur de code gourmand peut demander une borne plus haute
# pour le runner qui le porte).

note() { echo "$(date -Is) [$qui] $*" | tee -a "$LOG"; }
# Journal : une ligne au changement d'état, pas une à chaque tour (sinon une centaine de Ko en trois jours)
dernier=""
note_etat() {  # <clé d'état> <texte> : écrit seulement si la clé change
  [ "$1" = "$dernier" ] && return 0
  dernier=$1; note "$2"
}
# État du job pour un moniteur, si un script etat-job.sh est posé à côté (facultatif, non fourni) : appelé avec
# « attente <raison> », « en_cours <créneau> », « refuse <note> », « job_url », puis « termine » par fin-job.sh. Jamais
# bloquant pour le job.
etat() { [ -f "$HERE/etat-job.sh" ] || return 0; bash "$HERE/etat-job.sh" "$@" >/dev/null 2>&1 || true; }
lien_job() { [ -f "$HERE/etat-job.sh" ] || return 0; ( bash "$HERE/etat-job.sh" job_url </dev/null >/dev/null 2>&1 & ) || true; }

# Copie de run-lot.sh (job_lourd, jobs_lourds_externes) : les deux doivent compter de la même façon.
job_lourd() {
  local f=$APP/$1/cgroup.procs procs
  [ -r "$f" ] || return 1
  procs=$(/usr/bin/cat "$f" | xargs -r ps -o comm= -p 2>/dev/null | grep -vxE 'bash|sh|sleep|gh|systemctl|timeout|grep|awk|sed|jq|date|tail|cat|comm|find|sort|xargs|ls|openclaw|curl|python3|flock|git|ssh')
  [ -n "$procs" ]
}
jobs_lourds_externes() {
  local u n=0
  for u in $(systemctl --user list-units '*.service' --state=active --no-legend --plain 2>/dev/null | awk '{print $1}' \
             | grep -E "$AGENTS_RE"); do
    /usr/bin/cat "$APP/$u/cgroup.procs" 2>/dev/null \
      | xargs -r -I{} /usr/bin/cat /proc/{}/cmdline 2>/dev/null | tr '\0' ' ' | grep -q run-lot.sh && continue
    [ -n "$CI_UNITES_SEULES" ] && [[ $u =~ $CI_UNITES_SEULES ]] && { n=$((n + MAX_VOIES)); continue; }
    job_lourd "$u" && n=$((n + 1))
  done
  echo "$n"
}
job_de_donnees() {
  [ -n "$CI_UNITES_SEULES" ] || return 1
  systemctl --user list-units '*.service' --state=active --no-legend --plain 2>/dev/null | awk '{print $1}' | grep -qE "$CI_UNITES_SEULES"
}

# Lot en cours : la CI de ses PR ne tourne qu'une fois, en fin de lot (README, « CI pendant un lot »). Le run que déclenche l'ouverture
# de la PR par une passe, avant que le lanceur n'y pose l'étiquette `ci-en-pause`, échoue donc ici tout de suite,
# sans prendre de créneau : sinon il attendrait celui des deux voies, puis partirait en troisième job lourd.
# Le lanceur pose `<lot>/.ci-fin` pendant son étape CI : ces runs-là passent.
lot_en_cours_pour_cette_branche() {
  local pid lot
  [ -n "${GITHUB_HEAD_REF:-}" ] || return 1
  for pid in $(pgrep -f 'run-lot\.sh .* impl$' 2>/dev/null); do
    lot=$(tr '\0' '\n' <"/proc/$pid/cmdline" 2>/dev/null | awk 'prec {print; exit} /run-lot\.sh$/ {prec = 1}')
    [ -f "$lot/etapes.txt" ] || continue
    [ -e "$lot/.ci-fin" ] && continue
    grep -vE '^[[:space:]]*(#|$)' "$lot/etapes.txt" | awk '{print $5}' | grep -qxF "$GITHUB_HEAD_REF" && return 0
  done
  return 1
}
if lot_en_cours_pour_cette_branche; then
  note "CI-LOCALE-LOT-EN-COURS : ${GITHUB_HEAD_REF} est une branche d'un lot en cours, sa CI tourne en fin de lot (run-lot.sh) ; aucun créneau pris"
  etat refuse "CI-LOCALE-LOT-EN-COURS : branche d'un lot en cours, sa CI tourne en fin de lot"
  exit 1
fi

# Qui tient le verrou de la CI locale : le `sleep` détaché d'un job de CI l'écrit dans ci-locale.qui (pid, date,
# job). Un job de CI vivant = ce `sleep` vit encore, et son cgroup (le service du runner) a un Runner.Worker : un
# sleep resté seul après un job mort ne prolonge rien. Fichier absent : règle d'avant (refus au bout de l'attente).
QUI=$SLOTS/ci-locale.qui
WORKER=${CI_WORKER_COMM:-Runner.Worker}
# Détenteur vivant du verrou de la CI locale : un job de CI (son `sleep`, avec un Runner.Worker dans son cgroup) ou une
# partie mécanique de lot (run-lot.sh prend ce verrou pendant qu'elle joue : deux lots et la CI ne se chevauchent plus ;
# marque « <pid> <début> partie-mecanique <PREFIX> <étape> », pid du lanceur vivant). Écrit sa
# description, rend 1 sinon.
tenu_par_ci() {
  local pid debut reste cg
  [ -s "$QUI" ] || return 1
  read -r pid debut reste <"$QUI" || return 1
  case $reste in
    partie-mecanique\ *)
      tr '\0' ' ' <"/proc/$pid/cmdline" 2>/dev/null | grep -q 'run-lot\.sh' || return 1
      echo "partie mécanique ${reste#partie-mecanique }"
      return 0 ;;
  esac
  [ "$(ps -o comm= -p "$pid" 2>/dev/null)" = sleep ] || return 1
  cg=$(sed -n 's/^0:://p' "/proc/$pid/cgroup" 2>/dev/null)
  [ -n "$cg" ] && [ -r "/sys/fs/cgroup$cg/cgroup.procs" ] || return 1
  xargs -r ps -o comm= -p <"/sys/fs/cgroup$cg/cgroup.procs" 2>/dev/null | grep -qxF "$WORKER" || return 1
  echo "$reste"
}
ecrire_qui() { echo "$1 $(date +%s) $qui" >"$QUI"; }

[ -s "$ETAT" ] && { note "état laissé par un job précédent ($(cat "$ETAT")), relâché"; bash "$HERE/fin-job.sh" >/dev/null 2>&1; }
t0=$SECONDS
etat attente ci_locale
# Un seul job de CI à la fois sur la machine : verrou ci-locale.lock, pris AVANT le créneau (un job qui attend le
# verrou ne tient pas de créneau, donc pas d'interblocage). Deux jobs ensemble faisaient passer le runner en swap et
# ralentissaient les deux d'un tiers, pour la même durée totale ; un e2e, sensible à la charge, y gagne aussi. Le `sleep` qui tient le créneau tient aussi ce verrou.
exec {fd_ci}>"$SLOTS/ci-locale.lock"
attendu=0
until flock -n "$fd_ci"; do
  attendu=1
  detenteur=$(tenu_par_ci)
  # un run de livraison attend la fin de l'autre job de CI jusqu'au double : il n'a personne pour le relancer (inchangé)
  limite=$((attente_max * (1 + livraison)))
  # une PR de lot derrière un job de CI vivant attend jusqu'à son plafond (plus haut)
  [ "$livraison" = 0 ] && [ -n "$detenteur" ] && limite=$plafond_ci
  if [ $((SECONDS - t0)) -ge "$limite" ]; then
    if [ -n "$detenteur" ] && [ "$livraison" = 0 ]; then
      quoi="un autre job de CI"; [ "${detenteur#partie mécanique }" != "$detenteur" ] && quoi="une partie mécanique de lot"
      note "CI-LOCALE-RESSOURCES : $quoi ($detenteur) occupe la machine depuis $((SECONDS - t0)) s, plafond d'attente de ce job atteint ($plafond_ci s) ; CI non lancée"
    else
      note "CI-LOCALE-RESSOURCES : un autre job de CI occupe la machine depuis $((SECONDS - t0)) s ; CI non lancée"
    fi
    etat refuse "CI-LOCALE-RESSOURCES : un autre job de CI occupe la machine depuis $((SECONDS - t0)) s"
    exit 1
  fi
  if [ -n "$detenteur" ] && [ "${detenteur#partie mécanique }" != "$detenteur" ]; then
    note_etat "ci:$detenteur" "attente de la fin de la partie mécanique d'un lot ($detenteur, vivante) : jusqu'à $limite s"
  elif [ -n "$detenteur" ]; then
    note_etat "ci:$detenteur" "attente de la fin de l'autre job de CI de la machine ($detenteur, vivant) : jusqu'à $limite s"
  else
    note_etat "ci:?" "attente de la fin de l'autre job de CI de la machine (détenteur non identifié) : jusqu'à $limite s"
  fi
  sleep "$PAS"
done
[ "$attendu" = 1 ] && note "verrou de la CI locale pris après $((SECONDS - t0)) s"
# Délai des créneaux et de la mémoire. Sans attente du verrou : comme avant, attente_max depuis le début du hook.
# Après une attente du verrou, le compteur repart de la prise du verrou, borné par le plafond du job (son
# `timeout-minutes`, plus haut). Motif, premier essai réel : un e2e a pris le verrou après plus d'une heure derrière une
# tranche de tests ; son délai était déjà passé et la machine manquait de mémoire à cet instant (une suite locale
# tournait) : refusé en 1 s, alors qu'un job voisin, parti de zéro, a attendu une dizaine de minutes et a eu sa
# mémoire. Un job qui a déjà attendu son tour ne doit pas être refusé pour un creux de mémoire d'une seconde.
t1=$t0
if [ "$attendu" = 1 ] && [ "$livraison" = 0 ]; then
  t1=$SECONDS
  reste=$((plafond_ci - (SECONDS - t0)))
  [ "$reste" -lt "$attente_max" ] && attente_creneau=$reste || attente_creneau=$attente_max
  # au moins 5 min : le temps qu'une suite voisine rende sa mémoire (CI_ATTENTE_MIN_S : réglage d'essai)
  [ "$attente_creneau" -lt "${CI_ATTENTE_MIN_S:-300}" ] && attente_creneau=${CI_ATTENTE_MIN_S:-300}
else
  attente_creneau=$attente_max
fi
raison=""
while :; do
  ext=$(jobs_lourds_externes)
  for ((i = 1; i <= MAX_VOIES - ext; i++)); do
    exec {fd}>"$SLOTS/creneau-$i.lock"
    if flock -n "$fd"; then
      dispo=$(awk '/MemAvailable/ {print int($2/1024)}' /proc/meminfo)
      if [ "$dispo" -ge "$SEUIL_MIO" ]; then
        sleep 10800 </dev/null >/dev/null 2>&1 &
        echo "$! $i $(date +%s)" >"$ETAT"
        ecrire_qui "$!"
        exec {fd}>&- {fd_ci}>&-
        note "créneau $i pris après $((SECONDS - t0)) s, mémoire OK : $dispo Mio"
        etat en_cours "$i"
        lien_job
        exit 0
      fi
      flock -u "$fd"; exec {fd}>&-
      note_etat memoire "attente mémoire : $dispo Mio (seuil $SEUIL_MIO)"
      [ "$raison" = memoire ] || { raison=memoire; etat attente memoire; }
      break
    fi
    exec {fd}>&-
  done
  if [ $((SECONDS - t1)) -ge "$attente_creneau" ]; then
    if job_de_donnees; then
      note "CI-LOCALE-RESSOURCES : une unit seule sur la machine (CI_UNITES_SEULES) la tient depuis ${attente_creneau} s ; CI non lancée, à relancer après lui"
      etat refuse "CI-LOCALE-RESSOURCES : une unit seule sur la machine (CI_UNITES_SEULES) la tient depuis ${attente_creneau} s"
      exit 1
    fi
    dispo=$(awk '/MemAvailable/ {print int($2/1024)}' /proc/meminfo)
    if [ "$dispo" -lt "$SEUIL_SANS_CRENEAU" ]; then
      note "CI-LOCALE-RESSOURCES : ni créneau ni mémoire en ${attente_creneau} s ($dispo Mio, seuil $SEUIL_SANS_CRENEAU) ; CI non lancée"
      etat refuse "CI-LOCALE-RESSOURCES : ni créneau ni mémoire en ${attente_creneau} s ($dispo Mio)"
      exit 1
    fi
    note "aucun créneau en ${attente_creneau} s ($ext job(s) lourd(s) extérieur(s)), mémoire OK ($dispo Mio) : le job part SANS créneau"
    sleep 10800 </dev/null >/dev/null 2>&1 &   # garde le verrou de la CI locale jusqu'à la fin du job
    echo "$! - $(date +%s)" >"$ETAT"
    ecrire_qui "$!"
    exec {fd_ci}>&-   # le sleep le tient ; la résolution du lien ne doit pas en hériter
    etat en_cours -
    lien_job
    exit 0
  fi
  [ "$raison" = memoire ] || note_etat "creneau:$ext" "attente d'un créneau ($ext job(s) lourd(s) extérieur(s), $MAX_VOIES créneaux)"
  [ "$raison" = memoire ] || [ "$raison" = creneau ] || { raison=creneau; etat attente creneau; }
  sleep "$PAS"
done
