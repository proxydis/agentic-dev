#!/usr/bin/env bash
# run-reel.sh : preuves en réel d'un lot ou d'une reprise, hors du lanceur de lot (rejeu à la demande, revue) : d'abord
# les listes scriptées, puis les consignes Claude des preuves que le script ne couvre pas.
#
#   run-reel.sh <dossier> [<fichier des preuves>] [--deployer]
#
# --deployer (ou REEL_DEPLOYER=1 ; <dossier> est alors le dossier du lot, avec son lot.conf) : le rejeu final de
# run-lot.sh à la demande, à la place des listes ci-dessous (`run-lot.sh <dossier> reel-final`) : garde « préprod libre »
# (un autre cycle en deploiement-revue, revue ou validation-prod : rien n'est joué, ligne `REEL : final reporté …`),
# déploiement de la tête de la branche back du lot sur la préprod (sauté si sa route de santé la sert déjà), attente du commit
# servi, rejeu de toutes les cartes du lot, back puis front, rapports sous <LOGS>/<PREFIX>-reel/final/, et la ligne
# `REEL : dossier pour cycle-lot passe --reel : <chemin>`. Pour le rejeu final reporté en fin d'impl, et pour une revue
# (commit servi différent de la tête de la PR : c'est la commande que donne le refus de `cycle-lot passe --reel`).
# Les consignes step-REEL*.md, s'il y en a, sont jouées ensuite, comme après les listes.
#
# Listes scriptées (README, « Preuves en réel scriptées ») : <dossier>/reel-back.txt et
# <dossier>/reel-front.txt, ou celles d'à côté de ce script quand <dossier>/lot.conf pose REEL_FIN_DE_VOIE=1 (pour
# chaque application qui a des étapes dans <dossier>/etapes.txt). Elles sont jouées d'abord, sans Claude, par le moteur
# de la partie mécanique (fin-mecanique.sh), back puis front, dans REPO_BACK et REPO_FRONT tels qu'ils sont : la tête
# locale de chaque dépôt est le commit attendu sur la préprod. Sans --deployer, rien n'est déployé ici.
# Réglages : REEL_BACK_URL, REEL_FRONT_URL, REEL_CIBLE (preprod), REEL_ACCES (chemin seul),
# REEL_CARTES (défaut : les cartes de <dossier>/etapes.txt), REEL_COMMIT_BACK (défaut : tête de REPO_BACK si le back
# est joué, sinon le commit que rend la route de santé REEL_SANTE du back, /health par défaut), lus dans
# l'environnement puis dans <dossier>/lot.conf. Rapports :
# REEL_SORTIE (<dossier>/reel-scripte)/<back|front>/rapport.{md,json}, le dossier à donner à `cycle-lot passe --reel`.
# Une ligne stable par côté dans le log de chaîne (même forme que run-lot.sh) :
#   REEL : <back|front> : vert|rouge|non joué, tour 1, commit <sha court>, <k> preuves, <r> rouges, <j> non jouées, rapport <chemin>
#
# Puis les consignes, s'il y en a : <dossier> contient une ou plusieurs consignes step-REEL<suffixe>.md (par exemple
# step-REEL-back.md pour les tirages réels du back, step-REEL-front.md pour les parcours Playwright de la preview), pour
# les preuves que le script ne couvre pas (classes M et X, preuves pas encore écrites). Chaque consigne est une passe
# Claude, et toutes partent en même temps. Chaque passe écrit sa section dans <dossier>/reel-sections/reel<suffixe>.md,
# et elle seule (sous-dossier à part : une section n'a jamais le chemin d'un fichier des preuves du dossier) :
# deux passes qui ajoutent au même fichier en même temps se marchent dessus. Quand toutes sont finies, les sections
# sont ajoutées, dans l'ordre des noms, à la fin du <fichier des preuves> s'il est donné (celui de `cycle-lot passe
# --reel`), après les rapports des listes scriptées.
#
# Sortie, dossier sans liste scriptée (inchangée) : 0 si toutes les passes ont réussi et écrit leur section, 1 sinon.
# Avec des listes : 1 si une liste est rouge ou une passe en échec, sinon 3 si une liste n'a pas pu être jouée
# (commit servi différent, accès, budget : jamais un vert), sinon 0.
# --deployer : 0 aucun rouge (dossier pour `passe --reel` écrit), 1 rouge, 3 rejeu reporté (préprod occupée) ou aucun
# rapport de preuves ; puis les passes des consignes, comme avec des listes.
#
# Réglages (environnement) : CLAUDE (commande, `claude`), PATH_LOT (PATH des passes), REEL_LOGS (dossier des journaux,
# <dossier>/logs), REEL_TRAVAIL (dossier de travail des passes, <dossier>), REEL_PARTAGE (texte ajouté au cadre de
# chaque passe : quotas de services partagés entre les passes, par exemple « service de données : 10 consultations en tout »).
set -uo pipefail
DEPLOYER=${REEL_DEPLOYER:-}; [ "$DEPLOYER" = 0 ] && DEPLOYER=
args=()
for a in "$@"; do if [ "$a" = --deployer ]; then DEPLOYER=1; else args+=("$a"); fi; done
DOSSIER=$(realpath "${args[0]:?dossier des consignes step-REEL*.md}")
PREUVES=${args[1]:-}
CLAUDE=${CLAUDE:-claude}
export PATH="${PATH_LOT:-$PATH}"
LOGS=${REEL_LOGS:-$DOSSIER/logs}
TRAVAIL=${REEL_TRAVAIL:-$DOSSIER}
mkdir -p "$LOGS"
CHAIN=$LOGS/reel-chain.log
note() { echo "$(date -Is) $*" | tee -a "$CHAIN"; }

HERE=$(dirname "$(realpath "$0")")

# Réglage lu dans l'environnement, sinon dans <dossier>/lot.conf (sourcé dans un sous-shell : rien d'autre n'en sort).
conf() {  # <variable>
  if [ -n "${!1+x}" ]; then echo "${!1}"; return; fi
  [ -f "$DOSSIER/lot.conf" ] && bash -c 'source "$1" >/dev/null 2>&1; echo "${!2:-}"' _ "$DOSSIER/lot.conf" "$1"
}
lot_a_cote() {  # <app> : sans etapes.txt, les deux côtés
  [ -f "$DOSSIER/etapes.txt" ] || return 0
  grep -vE '^[[:space:]]*(#|$)' "$DOSSIER/etapes.txt" | awk -v r="$1" '$2 ~ /^(A|B|C|FIN)$/ && $3 == r && $1 !~ /^FUSION/ {f = 1} END {exit !f}'
}
declare -A LISTE=()
for app in back front; do
  if [ -f "$DOSSIER/reel-$app.txt" ]; then LISTE[$app]=$DOSSIER/reel-$app.txt
  elif [ "$(conf REEL_FIN_DE_VOIE)" = 1 ] && lot_a_cote "$app"; then LISTE[$app]=$HERE/reel-$app.txt; fi
done

mapfile -t consignes < <(find "$DOSSIER" -maxdepth 1 -name 'step-REEL*.md' | sort)
[ ${#consignes[@]} -gt 0 ] || [ ${#LISTE[@]} -gt 0 ] || [ -n "$DEPLOYER" ] || { note "ABANDON : aucune consigne step-REEL*.md dans $DOSSIER"; exit 1; }
[ -z "$PREUVES" ] || [ -f "$PREUVES" ] || { note "ABANDON : fichier des preuves absent ($PREUVES)"; exit 1; }
[ -z "$PREUVES" ] || PREUVES=$(realpath "$PREUVES")

# ---------------------------------------------------------------- listes scriptées, d'abord
rc_listes=0 scriptes="" listes=""
if [ -n "$DEPLOYER" ]; then
  # même enchaînement que la fin d'impl (déploiement, attente, rejeu complet) : c'est run-lot.sh qui le joue
  [ -f "$DOSSIER/lot.conf" ] || { note "ABANDON : --deployer : $DOSSIER/lot.conf absent (dossier du lot attendu)"; exit 1; }
  listes=1
  # LOGS et PREFIX du lot, lus dans lot.conf seul : LOGS est aussi le dossier des journaux de ce script
  lot_conf() { bash -c 'source "$1" >/dev/null 2>&1; echo "${!2:-}"' _ "$DOSSIER/lot.conf" "$1"; }
  SORTIE="$(lot_conf LOGS)/$(lot_conf PREFIX)-reel/final"
  note "--deployer : rejeu final par run-lot.sh reel-final (préprod libre, déploiement de la tête du back, rejeu de toutes les cartes), rapports sous $SORTIE"
  bash "${RUN_LOT:-$HERE/run-lot.sh}" "$DOSSIER" reel-final 2>&1 | tee -a "$CHAIN"; rc_listes=${PIPESTATUS[0]}
  case $rc_listes in 0|1|3) ;; *) rc_listes=1 ;; esac
  for app in back front; do
    md=$SORTIE/$app/rapport.md; [ -f "$md" ] || md=$SORTIE/$app-moteur.md
    [ -f "$md" ] || continue
    scriptes="$scriptes $md"
    [ -n "$PREUVES" ] && { echo; cat "$md"; } >>"$PREUVES"
  done
  if [ ${#consignes[@]} -eq 0 ]; then
    note "##### preuves en réel terminées : rc=$rc_listes (rejeu final, dossier pour cycle-lot passe --reel : $SORTIE)"
    exit $rc_listes
  fi
elif [ ${#LISTE[@]} -gt 0 ]; then
  listes=1
  SORTIE=${REEL_SORTIE:-$DOSSIER/reel-scripte}
  REEL_BACK_URL=$(conf REEL_BACK_URL); REEL_FRONT_URL=$(conf REEL_FRONT_URL)
  REEL_CIBLE=$(conf REEL_CIBLE); REEL_CIBLE=${REEL_CIBLE:-preprod}
  REEL_ACCES=$(conf REEL_ACCES); REEL_ACCES=${REEL_ACCES:-${XDG_CONFIG_HOME:-$HOME/.config}/run-lot/reel-acces.env}
  # variables de lot.conf exportées aux lanceurs (comptes de test ; motif : run-lot.sh, REEL_EXPORTS)
  exports=$(conf REEL_EXPORTS); exports=${exports:-REEL_COMPTE_A REEL_COMPTE_B}
  for v in $exports; do x=$(conf "$v"); [ -n "$x" ] && export "$v=$x"; done
  if [ -n "${REEL_CARTES+x}" ]; then cartes=$REEL_CARTES
  elif [ -f "$DOSSIER/etapes.txt" ]; then
    cartes=$(grep -vE '^[[:space:]]*(#|$)' "$DOSSIER/etapes.txt" | awk '$2 ~ /^(A|B|C|FIN)$/ && $4 != "-" && $1 !~ /^FUSION/ {print $4}' \
             | tr ',' '\n' | awk 'NF && !vu[$0]++' | sort -n | paste -sd, -)
  else cartes=""; fi
  commit_back=$(conf REEL_COMMIT_BACK)
  REEL_SANTE=$(conf REEL_SANTE); REEL_SANTE=${REEL_SANTE:-/health}
  mkdir -p "$SORTIE"; rm -f "$SORTIE/budget.json"  # budget d'un rejeu, partagé par ses deux côtés
  note "listes scriptées : ${!LISTE[*]}, cible $REEL_CIBLE, cartes ${cartes:-toutes}, rapports sous $SORTIE"
  for app in back front; do
    [ -n "${LISTE[$app]:-}" ] || continue
    depot=$(conf "REPO_${app^^}"); j=$SORTIE/$app; rapport=$SORTIE/$app-moteur.md
    rm -rf "${j:?}"; mkdir -p "$j"
    motif="" sha="" rc=3
    if [ -z "$REEL_BACK_URL" ] || { [ "$app" = front ] && [ -z "$REEL_FRONT_URL" ]; } || [ ! -d "$depot" ]; then
      motif="réglage manquant : REEL_BACK_URL$([ "$app" = front ] && echo ", REEL_FRONT_URL") et REPO_${app^^} (environnement ou $DOSSIER/lot.conf)"
    else
      sha=$(git -C "$depot" rev-parse HEAD 2>/dev/null)
      [ "$app" = back ] && [ -z "$commit_back" ] && commit_back=$sha
      if [ "$app" = front ] && [ -z "$commit_back" ]; then
        commit_back=$(curl -fsS --max-time 15 "${REEL_BACK_URL%/}$REEL_SANTE" 2>/dev/null | python3 -I -c 'import json, sys
try:
    print(json.load(sys.stdin).get("commit") or "")
except Exception:
    pass')
        if [ -n "$commit_back" ]; then note "front : le back n'est pas joué ici, commit du back attendu ${commit_back:0:8} (lu sur $REEL_SANTE)"
        else motif="prealable/commit : commit du back servi inconnu ($REEL_SANTE de $REEL_BACK_URL illisible)"; fi
      fi
    fi
    if [ -z "$motif" ]; then
      mt="${MECA_TMP:-${XDG_CACHE_HOME:-$HOME/.cache}/run-lot/meca}/reel-$(basename "$DOSSIER")-$$"
      MECA_TITRE="Preuves en réel" MECA_DISQUE_MIO=${REEL_DISQUE_MIO:-1024} MECA_CIBLE=0 MECA_ALLEGE= MECA_REPRISE= \
        MECA_TMP="$mt" WORKERS=2 REEL_CIBLE=$REEL_CIBLE REEL_BACK_URL=$REEL_BACK_URL REEL_FRONT_URL=$REEL_FRONT_URL \
        REEL_ACCES=$REEL_ACCES REEL_COMMIT_BACK=$commit_back REEL_CARTES=$cartes REEL_DELAI_S=${REEL_DELAI_S:-900} \
        bash "${REEL_MOTEUR:-$HERE/fin-mecanique.sh}" "$app" "$depot" "HEAD" "$j" "${LISTE[$app]}" >"$rapport" 2>>"$CHAIN"; rc=$?
      rmdir "$mt" 2>/dev/null
      case $rc in
        0|1) ;;
        3) motif=$(sed -n 's/^Motif ([^)]*) : //p' "$rapport" | head -n 1) ;;
        *) motif="le moteur n'a rien pu jouer (sortie $rc, voir $CHAIN)"; rc=3 ;;
      esac
    else
      printf '## Preuves en réel : %s, non jouées\n\nMotif : %s\n' "$app" "$motif" >"$rapport"
    fi
    IFS=$'\t' read -r servi k r nj _ md < <(python3 -I "$HERE/reel-bilan.py" "$j" "$sha")
    [ "$md" = - ] && md=$rapport
    case $rc in 0) verdict=vert ;; 1) verdict=rouge; rc_listes=1 ;; *) verdict="non joué"; [ "$rc_listes" = 1 ] || rc_listes=3 ;; esac
    note "REEL : $app : $verdict, tour 1, commit $servi, $k preuves, $r rouges, $nj non jouées, rapport $md"
    [ "$verdict" = "non joué" ] && note "REEL : $app : motif du non joué : ${motif:-non écrit au journal (voir $rapport)}"
    scriptes="$scriptes ${md}"
    [ -n "$PREUVES" ] && { echo; cat "$md"; } >>"$PREUVES"
  done
  [ -n "$PREUVES" ] && note "rapports des listes scriptées ajoutés à $PREUVES"
  if [ ${#consignes[@]} -eq 0 ]; then
    note "##### preuves en réel terminées : rc=$rc_listes (listes scriptées seules, dossier pour cycle-lot passe --reel : $SORTIE)"
    exit $rc_listes
  fi
fi

SECTIONS=$DOSSIER/reel-sections
mkdir -p "$SECTIONS"

# Cadre ajouté à chaque consigne : il prime sur toute consigne contraire plus haut.
cadre() {  # <section> <autres passes>
  cat <<EOF

## Cadre d'exécution de cette passe de preuves (prime sur toute consigne contraire plus haut)

- D'autres passes de preuves tournent en même temps que toi : ${2:-aucune}. N'écris ta section que dans \`$1\`,
  jamais dans le fichier des preuves du lot : le lanceur l'y ajoutera quand toutes les passes seront finies. Ne touche
  ni aux comptes, ni aux réglages, ni aux données qu'une autre passe utilise.
- Lance en même temps les tirages et les parcours indépendants, au lieu de les enchaîner. Quand une preuve demande
  plusieurs tirages réels et qu'un cache côté serveur resservirait le premier, rends chaque tirage distinct par une
  donnée d'entrée sans effet sur le critère joué (heure de départ décalée de quelques minutes, autre nom de dossier…),
  et vérifie dans le journal qu'aucun n'est servi du cache. N'attends jamais l'expiration d'un cache.
${REEL_PARTAGE:+- Ressources partagées entre les passes : $REEL_PARTAGE}
${scriptes:+- Preuves scriptées déjà jouées par le lanceur, avant toi :$scriptes. Ne les rejoue pas à la main : tu ne joues que
  les preuves que le script ne couvre pas (consigne plus haut).}
EOF
}

declare -A PID=() SECTION=()
for c in "${consignes[@]}"; do
  suf=$(basename "$c" .md); suf=${suf#step-REEL}
  SECTION[$c]=$SECTIONS/reel$suf.md
  # garde : une section effacée puis réécrite ne doit jamais être le fichier des preuves lui-même
  if [ -n "$PREUVES" ] && [ "$(realpath -m "${SECTION[$c]}")" = "$PREUVES" ]; then
    note "ABANDON : la section de $(basename "$c") aurait le chemin du fichier des preuves ($PREUVES)"; exit 1
  fi
  rm -f "${SECTION[$c]}"
  autres=$(for o in "${consignes[@]}"; do [ "$o" = "$c" ] || basename "$o"; done | tr '\n' ' ')
  log=$LOGS/reel$suf.log
  note "passe $(basename "$c") lancée (journal $log, section ${SECTION[$c]})"
  (
    cd "$TRAVAIL" || exit 1
    echo "=== début $(date -Is) ==="
    { cat "$c"; cadre "${SECTION[$c]}" "$autres"; } | $CLAUDE --permission-mode bypassPermissions --print
    rc=$?; echo; echo "=== fin $(date -Is) rc=$rc ==="; exit $rc
  ) >>"$log" 2>&1 &
  PID[$c]=$!
done

rc=0
for c in "${consignes[@]}"; do
  wait "${PID[$c]}"; r=$?
  if [ "$r" -ne 0 ]; then note "ÉCHEC passe $(basename "$c") : rc=$r"; rc=1
  elif [ ! -s "${SECTION[$c]}" ]; then note "ÉCHEC passe $(basename "$c") : section ${SECTION[$c]} absente ou vide"; rc=1
  else note "OK passe $(basename "$c")"; fi
done

if [ -n "$PREUVES" ]; then
  for c in "${consignes[@]}"; do
    [ -s "${SECTION[$c]}" ] && { echo; cat "${SECTION[$c]}"; } >>"$PREUVES"
  done
  note "sections ajoutées à $PREUVES"
fi
# avec des listes scriptées : un rouge (liste ou passe) l'emporte, puis le non joué
if [ -n "$listes" ]; then
  [ "$rc" -ne 0 ] || [ "$rc_listes" -eq 1 ] && rc=1 || rc=$rc_listes
fi
note "##### preuves en réel terminées : rc=$rc"
exit $rc
