#!/usr/bin/env bash
# Partie mécanique d'une fin de lot, sans Claude : suite complète, lint, typage, build, e2e, audit… d'une application,
# joués en script par run-lot.sh. Une passe Claude qui garde ces commandes pour elle dure des heures et dépense des
# jetons à attendre ; ici, une passe n'est rappelée que s'il y a du rouge, avec le rapport écrit par ce script.
#
#   fin-mecanique.sh <back|front> <dépôt> <base> <dossier des journaux> [<liste des commandes>]
#
# Liste des commandes : fin-mecanique-<app>.txt à côté de ce script (exemples fournis : un back Python, un front
# Node), ou celle donnée en 5e argument (run-lot.sh passe <lot>/fin-mecanique-<app>.txt s'il existe). Une ligne par
# commande, jouées dans l'ordre, dans le dépôt ; lignes vides et lignes en # ignorées, ligne sans « | » ignorée :
#   <nom> [apres=<nom>[,<nom>…]] [sortie2=non-joue|attente] [long] [si-diff=<chemin>[,<chemin>…]] [port=E2E_PORT]
#         | <commande shell>
#   apres=<nom>        sautée si la commande <nom> (ou l'une d'elles) est rouge, sautée ou non jouée (e2e après build)
#   sortie2=non-joue   une sortie 2 veut dire « n'a pas pu tourner », pas rouge, et compte verte : la CI de fin de lot
#                      jugera (vérification qui dépend d'un service)
#   sortie2=attente    une sortie 2 veut dire « n'a pas pu tourner » et ne compte JAMAIS verte : état non joué, compté à
#                      part, motif lu dans le journal de la commande (première ligne, sinon dernière ligne qui nomme un
#                      motif) ; une commande `apres=` sur elle est sautée. Pour les preuves en réel (reel-<app>.txt) :
#                      une préprod qui ne sert pas le bon commit, un accès ou un budget qui manque ne prouvent rien, ni
#                      dans un sens ni dans l'autre ; jamais de passe de correction pour eux.
#   long               commande longue (suite complète, e2e) : avec MECA_ALLEGE=1, elle n'est pas rejouée si elle était
#                      verte au passage précédent, sur une tête ancêtre de la tête actuelle
#   si-diff=<chemins>  jouée seulement si un fichier du diff du lot (`git diff --name-only $BASE...HEAD`) ou, en reprise,
#                      de la reprise (`$MECA_REPRISE..HEAD`) répond à l'un des chemins, séparés par des virgules, sans
#                      espace (motifs du shell : `*` passe aussi les `/`) ; sinon elle n'est pas lancée et compte verte,
#                      « sans objet ». Diff illisible (base inconnue) : jouée, par prudence. Avec MECA_ALLEGE=1, une
#                      commande `long` verte au passage précédent est rejouée quand même si la correction touche ces
#                      chemins (`git diff <tête de ce passage>..HEAD`) ou si elle y était « sans objet ». Pour un banc
#                      long (rejeu complet, règle « scénario de rejeu ») qui n'a d'objet que si le lot touche ces chemins.
#   port=<variable|numéro> la commande écoute sur ce port (port=E2E_PORT : celui des e2e, posé par run-lot.sh par file) ;
#                      il est vérifié libre avant de la jouer. Tenu par un processus de la même unité systemd que ce
#                      moteur dont le parent a disparu (serveur d'e2e laissé par un passage ou une passe précédente du
#                      lot) : arrêté (TERM, puis KILL après MECA_PORT_KILL_S = 10 s), dit en tête du rapport, puis la
#                      commande est jouée. Tenu par autre chose (autre unité, processus dont le parent vit, processus
#                      invisible) : nouvel essai MECA_PORT_ESSAIS fois (3), toutes les MECA_PORT_PAS_S (120 s), puis
#                      état non joué avec le motif, jamais rouge (sortie 3, comme sortie2=attente) : pas de passe de
#                      correction pour un port pris. Motif : sur un lot réel, des e2e rouges en 0 s parce que leur port
#                      était tenu par un serveur laissé par une passe précédente du lot, 56 min après la mort de son
#                      lanceur ; une passe de correction de 47 min pour rien et un passage perdu sur trois.
#   cible-de=<nom> [selection=<back|front-unit|front-e2e>]
#                      forme ciblée de la commande longue <nom>, sur la ligne qui suit (ou n'importe où dans la
#                      liste) : jamais jouée pour elle-même, seulement à la place de <nom>, sur la liste de tests du
#                      fichier $CIBLE (un test ou un fichier par ligne) calculée par cible-tests.py. `selection` vaut
#                      l'application par défaut (back) ; pour le front, la donner (front-unit, front-e2e).
# Passage allégé (MECA_ALLEGE=1, posé par run-lot.sh après une passe de correction) : tout est rejoué sauf les
# commandes `long` déjà vertes, que la CI de fin de lot rejoue de toute façon. L'état de chaque passage est écrit dans
# <dossier des journaux>/etat.tsv (nom, état, tête, puis forme jouée et tête du dernier passage complet ; les colonnes
# s'ajoutent en fin de ligne, les trois premières ne bougent pas).
#
# Forme ciblée d'une commande longue. Motif : sur un lot réel, une reprise d'un seul défaut a rejoué trois fois la suite
# complète du back (plus de 65 min chacune) alors que 2 tests rouges étaient connus dès le premier passage, car le
# passage allégé ne sautait une commande longue que si elle était verte ; une autre reprise (un seul fichier de test
# modifié) a joué plus d'une heure de suite complète locale que la CI a rejouée ensuite. Une commande longue qui a une
# ligne `cible-de=` est jouée dans sa forme ciblée :
#   - en reprise (MECA_REPRISE=<sha de la tête d'avant la reprise>, posé par run-lot.sh à chaque passage) : sur les
#     tests touchés par `git diff <sha>..HEAD` ; la suite complète n'est jouée qu'une fois, par la CI de fin de reprise ;
#   - après une correction (MECA_ALLEGE=1), en reprise ou non, si elle était ROUGE au passage précédent sur une tête
#     ancêtre : sur ses tests rouges (lus dans son journal) et les tests touchés depuis la tête de ce passage. Hors
#     reprise, il faut qu'elle ait été jouée en entier au moins une fois sur le lot (5e colonne d'etat.tsv), sinon elle
#     est rejouée en entier ; verte en forme ciblée après un passage complet rouge, elle compte verte et le rapport le
#     dit : la suite complète verte n'est vue que par la CI de fin de lot ;
#   - sélection vide : rien n'est lancé, état vert, ligne « rien à jouer » ;
#   - hors reprise, sélection trop large (plus de MECA_CIBLE_MAX fichiers de test, défaut 400), fichier de
#     configuration des tests modifié, ou sélection impossible (cible-tests.py sort en 3 ou 2) : repli sur la commande
#     complète, dit au rapport ;
#   - en reprise, jamais de suite complète locale pour une sélection trop large (mesure sur un dépôt réel : dès qu'un
#     module atteint depuis le point d'entrée de l'application change, la fermeture donne plus de la moitié des
#     fichiers de test, et le repli rejouait la suite complète à chaque passage) : cible-tests.py --reduite garde les
#     rouges, les tests modifiés, puis les importeurs par profondeur tant que la profondeur entière tient sous
#     MECA_CIBLE_MAX (« ciblée réduite : N fichiers (…, importeurs jusqu'à la profondeur P ; fermeture complète :
#     F fichiers, laissée à la CI) »). Fichier de configuration des tests modifié : même sélection réduite et un
#     avertissement en tête du rapport. Sélection impossible (sortie 2, journal sans rouge lisible) : repli complet,
#     parce qu'on ne sait pas ce qui est rouge. Un test hors sélection qui rougit n'est vu que par la CI de fin de
#     reprise. MECA_REPRISE_COMPLETE=1 (environnement ou lot.conf) : retour au repli complet en reprise ;
#   - rouges d'abord : après une correction (MECA_ALLEGE=1), une commande longue rouge au passage précédent et jouée
#     en forme ciblée rejoue d'abord ses seuls tests rouges (liste $J/<nom>-rouges.txt, journal
#     $J/<nom>-rouges.log quand ils passent) ; s'il en reste un rouge, elle s'arrête là, rouge, sans jouer le reste de
#     la sélection ; s'ils sont tous verts, le reste de la sélection est joué. On sait en quelques minutes si la
#     correction tient. Pas pour selection=front-unit (vitest --changed choisit lui-même le reste).
# Le premier passage d'un lot qui n'est pas une reprise ne change pas : commandes complètes. MECA_CIBLE=0 : retour au
# comportement d'avant (aucune forme ciblée, MECA_REPRISE ignoré).
# Variables offertes aux commandes : $W (workers), $J (dossier des journaux), $T (dossier temporaire du passage, hors
# de /tmp et hors de tout dépôt git, effacé à la fin), $BASE, $E2E_PORT, $VERIF (VERIF_FIN de run-lot.sh) ; pour une
# forme ciblée, $CIBLE (fichier de la liste des tests, gardé dans $J) et $DEPUIS (sha à partir duquel les tests touchés
# sont comptés : `vitest run --changed "$DEPUIS"`).
#
# Réglages (environnement) : WORKERS (4), E2E_PORT (3123), MECA_PORT_ESSAIS (3), MECA_PORT_PAS_S (120), MECA_PORT_KILL_S
# (10), MECA_DELAI_S (délai par commande, 5400 s), MECA_TMP (racine
# des dossiers temporaires, ~/.cache/run-lot/meca), MECA_DISQUE_MIO (disque libre exigé sous MECA_TMP, 8192 Mio),
# MECA_CIBLE (1), MECA_CIBLE_MAX (400), CIBLE_TESTS (cible-tests.py à côté de ce script).
# Toutes les commandes sont jouées, même après un rouge : la passe de correction reçoit la liste entière d'un coup.
#
# Sortie 0 : tout est vert. 1 : au moins un rouge. 2 : rien n'a pu être joué (arguments, liste absente, disque plein).
# 3 : aucun rouge, mais au moins une commande `sortie2=attente` non jouée (ou sautée derrière elle) : ni vert ni rouge.
# Le rapport (Markdown) va sur la sortie standard ; chaque commande a son journal <dossier>/<nom>.log. MECA_TITRE
# remplace le titre du rapport (« Preuves en réel » pour reel-<app>.txt).
set -uo pipefail
APP=${1:?back ou front}
DEPOT=${2:?dossier du dépôt}
BASE=${3:?base de comparaison, origin/release/X.Y.Z}
J=${4:?dossier des journaux}
HERE=$(dirname "$(realpath "$0")")
LISTE=${5:-$HERE/fin-mecanique-$APP.txt}
W=${WORKERS:-4}
E2E_PORT=${E2E_PORT:-3123}
VERIF=${VERIF:-}
DELAI=${MECA_DELAI_S:-5400}  # par commande
[ -f "$LISTE" ] || { echo "fin-mecanique : liste absente ($LISTE)" >&2; exit 2; }
cd "$DEPOT" || { echo "fin-mecanique : dépôt introuvable ($DEPOT)" >&2; exit 2; }
mkdir -p "$J" || exit 2
J=$(realpath "$J")
# Dossier temporaire du passage : ni dans /tmp (souvent un tmpfs, vite plein), ni dans un dépôt git (des tests qui
# lancent `git ls-files` dans leur dossier temporaire y verraient le dépôt englobant et rougiraient à tort).
T=${MECA_TMP:-${XDG_CACHE_HOME:-$HOME/.cache}/run-lot/meca}/$(basename "$J")
rm -rf "$T"; mkdir -p "$T/tmp" || exit 2
T=$(realpath "$T")
trap 'rm -rf "$T"' EXIT
if git -C "$T" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  echo "fin-mecanique : le dossier temporaire $T est dans un dépôt git (MECA_TMP) : rien n'est joué" >&2
  exit 2
fi
# Disque presque plein : une suite complète y échoue sur « No space left on device », ce qui ferait un faux rouge
# et une passe de correction pour rien. Mieux vaut ne pas partir. Une grosse suite peut occuper plusieurs Go de
# dossiers temporaires : régler MECA_DISQUE_MIO en conséquence.
libre=$(df -BM --output=avail "$T" | tail -n 1 | tr -dc 0-9)
if [ "${libre:-0}" -lt "${MECA_DISQUE_MIO:-8192}" ]; then
  echo "fin-mecanique : ${libre:-?} Mio libres sur le disque de $T, il en faut ${MECA_DISQUE_MIO:-8192} : rien n'est joué" >&2
  exit 2
fi
export W J T BASE E2E_PORT VERIF

TETE=$(git rev-parse HEAD 2>/dev/null)
CIBLER=${MECA_CIBLE:-1}  # 0 : comportement d'avant (aucune forme ciblée)
REPRISE=${MECA_REPRISE:-}; [ "$CIBLER" = 0 ] && REPRISE=
CIBLE_TESTS=${CIBLE_TESTS:-$HERE/cible-tests.py}
REDUIRE=""; [ -n "$REPRISE" ] && [ "${MECA_REPRISE_COMPLETE:-}" != 1 ] && REDUIRE=1  # sélection réduite en reprise
declare -A ETAT=() SHA=() AVANT=() AVANT_SHA=() AVANT_FORME=() AVANT_ENTIER=() FORME=() ENTIER=()
declare -A CIBLE_CMD=() CIBLE_SEL=() MOTIF=() SAUTE_ATTENTE=()
# Le diff touche-t-il l'un des chemins ? <plage git diff> <chemins séparés par des virgules>. 0 oui (le premier fichier
# qui répond sur la sortie), 1 non, 2 diff illisible.
diff_touche() {
  local f m fichiers motifs
  fichiers=$(git diff --name-only "$1" -- 2>/dev/null) || return 2
  IFS=',' read -ra motifs <<<"$2"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    # shellcheck disable=SC2053
    for m in "${motifs[@]}"; do [ -n "$m" ] && [[ $f == $m ]] && { echo "$f"; return 0; }; done
  done <<<"$fichiers"
  return 1
}
SI_DIFF_PLAGE="$BASE...HEAD"; [ -n "${MECA_REPRISE:-}" ] && SI_DIFF_PLAGE="$MECA_REPRISE..HEAD"
# Motif d'une commande `sortie2=attente` qui n'a pas pu tourner : la première ligne de son journal (contrat des lanceurs
# de preuves), sinon la dernière ligne qui nomme un motif (un lanceur qui écrit ses lectures d'abord écrit son motif en
# dernier), coupée à 300 caractères.
motif_du_journal() {
  local premiere
  premiere=$(head -n 1 "$1" 2>/dev/null | tr -d '\r')
  if grep -qiE 'motif|prealable/|budget' <<<"$premiere"; then echo "${premiere:0:300}"; return; fi
  premiere=$(grep -aiE 'motif' "$1" 2>/dev/null | tail -n 1 | tr -d '\r')
  echo "${premiere:0:300}"
}
# l'état d'avant est toujours lu (la tête du dernier passage complet se transmet d'un passage à l'autre), mais il ne
# décide de rien hors passage allégé
# Port d'une commande `port=` : processus qui l'écoutent, unité systemd d'un processus, orphelin ou non.
PORT_ESSAIS=${MECA_PORT_ESSAIS:-3} PORT_PAS=${MECA_PORT_PAS_S:-120} PORT_KILL=${MECA_PORT_KILL_S:-10}
SS=${MECA_SS:-ss}
pids_du_port() {  # <port> : « - » si le port est tenu par un processus invisible (autre utilisateur), rien s'il est libre
  local sortie
  sortie=$("$SS" -Hltnp "sport = :$1" 2>/dev/null) || return 0
  [ -n "$sortie" ] || return 0
  grep -oE 'pid=[0-9]+' <<<"$sortie" | cut -d= -f2 | sort -u | grep . || echo -
}
# unité d'un processus : chemin de son cgroup jusqu'au dernier composant en .service ou .scope (l'unit d'un `impl`
# lancé par systemd-run ; pas user@<uid>.service, qui les contient toutes), sinon le chemin entier
unite_de() {
  local cg; cg=$(sed -n 's/^0:://p' "/proc/$1/cgroup" 2>/dev/null)
  [[ $cg =~ ^(.*/[^/]+\.(service|scope))(/.*)?$ ]] && cg=${BASH_REMATCH[1]}
  echo "$cg"
}
UNITE=$(unite_de $$)
ANCETRES=" "; p=$$; while [ "${p:-0}" -gt 1 ]; do ANCETRES+="$p "; p=$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' '); done
# orphelin du lot : dans l'unité de ce moteur, pas l'un de ses ancêtres, et son parent n'est plus dans l'unité (repris
# par systemd --user ou par init quand son lanceur est mort)
orphelin_du_lot() {
  local pid=$1 pp
  [ -n "$UNITE" ] && [ "$(unite_de "$pid")" = "$UNITE" ] || return 1
  [[ $ANCETRES == *" $pid "* ]] && return 1
  pp=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')
  [ -n "$pp" ] || return 1
  [ "$pp" -le 1 ] || [ "$(unite_de "$pp")" != "$UNITE" ]
}
decrire() { echo "\`$(ps -o comm= -p "$1" 2>/dev/null)\` (pid $1, unité \`$(unite_de "$1" | sed 's#.*/##')\`)"; }
# Libère le port de la commande <nom> s'il est tenu par des orphelins du lot ; rend 0 quand il est libre, 1 sinon, avec
# PORT_MOTIF. Les arrêts sont ajoutés à PORT_ARRETS (tête du rapport).
liberer_port() {  # <nom> <port>
  local nom=$1 port=$2 essai pids pid etrangers vus k
  PORT_MOTIF=""
  for ((essai = 0; essai <= PORT_ESSAIS; essai++)); do
    pids=$(pids_du_port "$port")
    [ -z "$pids" ] && return 0
    etrangers=""
    for pid in $pids; do
      if [ "$pid" != - ] && orphelin_du_lot "$pid"; then
        vus=$(decrire "$pid")
        kill -TERM "$pid" 2>/dev/null
        for ((k = 0; k < PORT_KILL * 10; k++)); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
        if kill -0 "$pid" 2>/dev/null; then
          kill -KILL "$pid" 2>/dev/null; sleep 0.5
          PORT_ARRETS+=("port $port de \`$nom\` tenu par $vus, orphelin de l'unité du lot (parent disparu) : arrêté (TERM, puis KILL après $PORT_KILL s)")
        else
          PORT_ARRETS+=("port $port de \`$nom\` tenu par $vus, orphelin de l'unité du lot (parent disparu) : arrêté (TERM)")
        fi
        echo "fin-mecanique : $nom : port $port tenu par $vus, orphelin du lot : arrêté" >&2
      elif [ "$pid" = - ]; then etrangers="${etrangers:+$etrangers, }un processus invisible (autre utilisateur ?)"
      else etrangers="${etrangers:+$etrangers, }$(decrire "$pid")"; fi
    done
    [ -z "$etrangers" ] && { sleep 0.5; continue; }  # orphelins arrêtés : revérifié aussitôt
    PORT_MOTIF="port $port tenu par $etrangers, qui n'est pas un orphelin de ce lot : rien n'est arrêté"
    [ "$essai" -lt "$PORT_ESSAIS" ] || break
    echo "fin-mecanique : $nom : $PORT_MOTIF ; nouvel essai dans $PORT_PAS s ($((essai + 1))/$PORT_ESSAIS)" >&2
    sleep "$PORT_PAS"
  done
  [ -z "$(pids_du_port "$port")" ] && return 0
  [ -n "$PORT_MOTIF" ] || PORT_MOTIF="port $port encore tenu après l'arrêt des orphelins du lot"
  PORT_MOTIF="$PORT_MOTIF ($((PORT_ESSAIS + 1)) essais, $PORT_PAS s d'écart)"
  return 1
}
PORT_ARRETS=()
if [ -f "$J/etat.tsv" ]; then
  while IFS=$'\t' read -r a b c d e _; do
    [ -n "$a" ] && { AVANT[$a]=$b; AVANT_SHA[$a]=$c; AVANT_FORME[$a]=$d; AVANT_ENTIER[$a]=$e; }
  done <"$J/etat.tsv"
fi
# lignes compagnes (forme ciblée) d'abord : elles peuvent suivre ou précéder la commande longue qu'elles remplacent
while IFS= read -r ligne || [ -n "$ligne" ]; do
  case $ligne in ''|'#'*) continue ;; esac
  tete=${ligne%%|*}; cmd=${ligne#*|}; cmd=${cmd# }
  [ "$tete" = "$ligne" ] && continue
  read -r nom opts <<<"$tete"
  de=""; sel=$APP
  for o in $opts; do case $o in cible-de=*) de=${o#cible-de=} ;; selection=*) sel=${o#selection=} ;; esac; done
  [ -n "$de" ] && { CIBLE_CMD[$de]=$cmd; CIBLE_SEL[$de]=$sel; }
done <"$LISTE"
lignes=() rouges=() non_joues=() noms=() longues=() avertis=() entetes=() repris=0 cibles=0 n=0
while IFS= read -r ligne || [ -n "$ligne" ]; do
  case $ligne in ''|'#'*) continue ;; esac
  tete=${ligne%%|*}; cmd=${ligne#*|}; cmd=${cmd# }
  [ "$tete" = "$ligne" ] && continue  # pas de « | » : ligne ignorée
  read -r nom opts <<<"$tete"
  apres=""; sortie2=""; long=""; compagne=""; sidiff=""; sd_txt=""; port=""
  for o in $opts; do
    case $o in
      apres=*) apres=${o#apres=} ;; sortie2=non-joue) sortie2=1 ;; sortie2=attente) sortie2=attente ;;
      long) long=1 ;; cible-de=*) compagne=1 ;; si-diff=*) sidiff=${o#si-diff=} ;;
      port=*) port=${o#port=}; [[ $port =~ ^[0-9]+$ ]] || port=${!port:-} ;;
    esac
  done
  [ -n "$compagne" ] && continue  # forme ciblée : jouée seulement à la place de sa commande longue
  n=$((n + 1)); noms+=("$nom"); SHA[$nom]=$TETE; FORME[$nom]=complete; ENTIER[$nom]=${AVANT_ENTIER[$nom]:-}
  # dépendance d'abord : une commande longue verte au passage précédent est « sautée », pas « reprise », si ce dont
  # elle dépend n'est plus vert (build rouge : les e2e d'avant ne valent plus)
  bloque=""
  for a in ${apres//,/ }; do [ "${ETAT[$a]:-ok}" != ok ] && { bloque=$a; break; }; done
  if [ -n "$bloque" ]; then
    ETAT[$nom]=saute; FORME[$nom]=saute
    if [ "${ETAT[$bloque]}" = non-joue ] || [ "${SAUTE_ATTENTE[$bloque]:-}" = 1 ]; then
      # derrière une commande qui n'a pas pu tourner : ni verte ni rouge, elle non plus (une preuve n'est jamais
      # jouée contre un autre commit que celui attendu)
      SAUTE_ATTENTE[$nom]=1; non_joues+=("$nom")
      lignes+=("- sautée  **$nom** : dépend de \`$bloque\`, qui n'a pas pu tourner : non jouée")
    else
      lignes+=("- sautée  **$nom** : dépend de \`$bloque\`, qui n'est pas vert")
    fi
    [ -n "$long" ] && longues+=("$nom sautée")
    continue
  fi
  # si-diff : sans objet quand le diff du lot (ou de la reprise) ne touche aucun des chemins ; vu avant le passage
  # allégé, parce qu'une correction a pu toucher ces chemins depuis
  if [ -n "$sidiff" ]; then
    touche=$(diff_touche "$SI_DIFF_PLAGE" "$sidiff"); rc_sd=$?
    if [ "$rc_sd" -eq 1 ]; then
      ETAT[$nom]=ok; FORME[$nom]=sans-objet
      lignes+=("- sans objet **$nom** : aucun fichier du diff \`$SI_DIFF_PLAGE\` ne répond à \`$sidiff\` (rien n'est lancé, compte verte)")
      [ -n "$long" ] && longues+=("$nom sans objet")
      continue
    elif [ "$rc_sd" -eq 0 ]; then sd_txt="jouée : le diff \`$SI_DIFF_PLAGE\` touche \`$touche\`"
    else sd_txt="jouée par prudence : diff \`$SI_DIFF_PLAGE\` illisible"; fi
  fi
  if [ -n "$long" ] && [ "${MECA_ALLEGE:-}" = 1 ] && [ "${AVANT[$nom]:-}" = ok ] && [ -n "${AVANT_SHA[$nom]:-}" ] \
     && git merge-base --is-ancestor "${AVANT_SHA[$nom]}" HEAD 2>/dev/null \
     && { [ -z "$sidiff" ] || { [ "${AVANT_FORME[$nom]:-}" != sans-objet ] && ! diff_touche "${AVANT_SHA[$nom]}..HEAD" "$sidiff" >/dev/null; }; }; then
    ETAT[$nom]=ok; SHA[$nom]=${AVANT_SHA[$nom]}; FORME[$nom]=${AVANT_FORME[$nom]:-complete}; repris=$((repris + 1))
    if [ -n "$sidiff" ]; then  # la CI ne joue pas ces commandes (banc hors CI) : seule la condition de chemins les rejoue
      lignes+=("- repris  **$nom** : vert au passage précédent (tête ${AVANT_SHA[$nom]:0:8}), pas rejoué : la correction ne touche pas \`$sidiff\`")
    else
      lignes+=("- repris  **$nom** : vert au passage précédent (tête ${AVANT_SHA[$nom]:0:8}), pas rejoué : la correction ne visait que du rouge, la CI de fin de lot le rejoue")
    fi
    longues+=("$nom non rejouée (verte au passage précédent)")
    [ "${FORME[$nom]}" = ciblee ] && [ -z "$REPRISE" ] \
      && avertis+=("\`$nom\` n'a été vue verte que dans sa forme ciblée (passage précédent) ; son dernier passage complet (tête ${ENTIER[$nom]:0:8}) était rouge. La suite complète n'est revue verte que par la CI de fin de lot.")
    continue
  fi
  log=$J/$nom.log
  # Forme ciblée ? (voir l'en-tête) depuis = sha à partir duquel compter les tests touchés ; rouges = journal du
  # passage précédent, lu avant d'être écrasé par celui-ci
  depuis="" journal_rouges="" forme_txt="" cible="" seuls=""
  if [ -n "$long" ] && [ "$CIBLER" != 0 ] && [ -n "${CIBLE_CMD[$nom]:-}" ]; then
    rouge_avant=""; [ "${MECA_ALLEGE:-}" = 1 ] && [ "${AVANT[$nom]:-}" = rouge ] && rouge_avant=1
    if [ -n "$rouge_avant" ] && [ -n "${AVANT_SHA[$nom]:-}" ] && git merge-base --is-ancestor "${AVANT_SHA[$nom]}" HEAD 2>/dev/null \
       && { [ -n "$REPRISE" ] || [ -n "${AVANT_ENTIER[$nom]:-}" ]; }; then
      depuis=${AVANT_SHA[$nom]}; journal_rouges=$log
    elif [ -n "$REPRISE" ]; then
      depuis=$REPRISE; [ -n "$rouge_avant" ] && journal_rouges=$log
    fi
  fi
  if [ -n "$depuis" ]; then
    cible=$J/$nom-cible.txt
    [ -n "$journal_rouges" ] && [ "${CIBLE_SEL[$nom]}" != front-unit ] && seuls=$J/$nom-rouges.txt
    rm -f "$J/$nom-rouges.txt" "$J/$nom-rouges.log" "$J/$nom-reste.txt"
    python3 -I "$CIBLE_TESTS" "${CIBLE_SEL[$nom]}" "$DEPOT" "$depuis" ${journal_rouges:+--rouges "$journal_rouges"} \
      ${seuls:+--sortie-rouges "$seuls"} ${REDUIRE:+--reduite} >"$cible" 2>"$T/cible.err" </dev/null
    rc_cible=$?
    # dernière ligne : le bilan (« N fichier(s) de test, M test(s) rouge(s)[ ; réduite : …] ») ou le motif du repli
    bilan=$(tail -n 1 "$T/cible.err" | sed 's/^cible-tests : //')
    reduite=$(sed -n 's/^[0-9]* fichier(s) de test, [0-9]* test(s) rouge(s) ; réduite : //p' <<<"$bilan")
    conf=$(sed -n 's/^cible-tests : configuration des tests modifiée : \(.*\) ; la suite complète est laissée à la CI$/\1/p' "$T/cible.err")
    if [ "$rc_cible" -eq 0 ] && [ -n "$conf" ]; then
      entetes+=("**Attention** : configuration des tests modifiée : la suite complète est laissée à la CI (\`$nom\`, reprise : \`$conf\`).")
    fi
    quoi="tests touchés depuis ${depuis:0:8}${journal_rouges:+ et tests rouges du passage précédent}"
    if [ "$rc_cible" -eq 0 ] && [ ! -s "$cible" ] && [ "${CIBLE_SEL[$nom]}" != front-unit ]; then
      # front-unit : la liste ne porte que les rouges, vitest --changed choisit le reste ; jamais « rien à jouer »
      ETAT[$nom]=ok; FORME[$nom]=rien; cibles=$((cibles + 1))
      if [ -n "$reduite" ]; then  # rien ne tient sous le plafond, et pas de rouge
        lignes+=("- rien à jouer **$nom** : sélection réduite vide ($reduite ; rien n'est lancé)")
        longues+=("$nom ciblée réduite : 0 fichiers ($reduite)")
      else
        lignes+=("- rien à jouer **$nom** : aucun des $quoi (forme ciblée, rien n'est lancé ; la CI joue la suite complète)")
        longues+=("$nom ciblée : rien à jouer")
      fi
      [ -n "$conf" ] && longues[${#longues[@]}-1]+=", configuration des tests modifiée : suite complète laissée à la CI"
      continue
    elif [ "$rc_cible" -eq 0 ]; then
      FORME[$nom]=ciblee; cibles=$((cibles + 1))
      nf=$(sed -n 's/^\([0-9]*\) fichier(s) de test, \([0-9]*\) test(s) rouge(s)\( ; .*\)\{0,1\}$/\1/p' <<<"$bilan")
      nr=$(sed -n 's/^\([0-9]*\) fichier(s) de test, \([0-9]*\) test(s) rouge(s)\( ; .*\)\{0,1\}$/\2/p' <<<"$bilan")
      if [ -n "$reduite" ]; then
        forme_txt="ciblée réduite : ${nf:-?} fichiers ($reduite), $quoi ; liste \`$cible\`"
        longues+=("$nom ciblée réduite : ${nf:-?} fichiers ($reduite)")
      else
        forme_txt="ciblée : ${nf:-?} fichier(s), ${nr:-?} test(s) rouge(s), $quoi ; liste \`$cible\`"
        longues+=("$nom ciblée : ${nf:-?} fichiers, ${nr:-?} tests rouges")
      fi
      [ -n "$conf" ] && longues[${#longues[@]}-1]+=", configuration des tests modifiée : suite complète laissée à la CI"
      cmd=${CIBLE_CMD[$nom]}
    else
      forme_txt="complète : repli, ${bilan:-cible-tests.py sorti en $rc_cible}"
      longues+=("$nom complète (repli : ${bilan:-sortie $rc_cible})")
      rm -f "$cible" "$J/$nom-rouges.txt"; cible="" seuls=""
    fi
  elif [ -n "$long" ]; then
    longues+=("$nom complète")
  fi
  [ -n "$sd_txt" ] && forme_txt="$sd_txt${forme_txt:+ ; $forme_txt}"
  t0=$SECONDS
  # port tenu : jamais rouge, jamais de passe de correction ; les commandes `apres=` sur elle sont sautées, non jouées
  if [ -n "$port" ] && ! liberer_port "$nom" "$port"; then
    ETAT[$nom]=non-joue; non_joues+=("$nom"); MOTIF[$nom]=$PORT_MOTIF
    lignes+=("- NON JOUÉ **$nom** ($((SECONDS - t0)) s, $PORT_MOTIF) : \`$cmd\` (pas lancée)")
    [ -n "$long" ] && longues[${#longues[@]}-1]+=" ; non jouée (port $port tenu)"
    continue
  fi
  # rouges d'abord (voir l'en-tête) : un rouge qui reste arrête la commande ; sinon le reste de la sélection
  if [ -n "$seuls" ] && [ -s "$seuls" ]; then
    nseuls=$(wc -l <"$seuls")
    CIBLE=$seuls DEPUIS=$depuis timeout --kill-after=30 "$DELAI" bash -c "$cmd" >"$log" 2>&1 </dev/null
    rc=$?
    if [ "$rc" -ne 0 ]; then
      k=$(grep -aoE '^(FAILED|ERROR) [^ ]+|✗ [^ ]+\.e2e\.mjs' "$log" | sed 's/^✗ //' | sort -u | wc -l)
      quoi_seuls="$k encore rouges sur $nseuls"
      # délai, collecte cassée : aucun test nommé, le passage suivant retombera sur la commande complète
      [ "$k" -eq 0 ] && quoi_seuls="rouges sans test nommé (sortie $rc) sur $nseuls"
      forme_txt="$forme_txt ; rouges rejoués seuls : $quoi_seuls, le reste de la sélection n'a pas été joué"
      longues[${#longues[@]}-1]+=" ; rouges rejoués seuls : $quoi_seuls, le reste de la sélection n'a pas été joué"
    else
      mv "$log" "$J/$nom-rouges.log"
      grep -vxF -f "$seuls" "$cible" >"$J/$nom-reste.txt"
      forme_txt="$forme_txt ; rouges rejoués seuls d'abord : $nseuls verts en $((SECONDS - t0)) s (\`$J/$nom-rouges.log\`), puis le reste"
      longues[${#longues[@]}-1]+=" ; rouges rejoués seuls d'abord : $nseuls verts"
      if [ -s "$J/$nom-reste.txt" ]; then
        CIBLE=$J/$nom-reste.txt DEPUIS=$depuis timeout --kill-after=30 "$DELAI" bash -c "$cmd" >"$log" 2>&1 </dev/null
        rc=$?
      else
        forme_txt="$forme_txt (vide : rien d'autre à jouer)"
        cp "$J/$nom-rouges.log" "$log"
      fi
    fi
  else
    CIBLE=$cible DEPUIS=$depuis timeout --kill-after=30 "$DELAI" bash -c "$cmd" >"$log" 2>&1 </dev/null
    rc=$?
  fi
  d=$((SECONDS - t0))
  [ "${FORME[$nom]}" = complete ] && ENTIER[$nom]=$TETE
  if [ "$rc" -eq 0 ]; then
    ETAT[$nom]=ok
    lignes+=("- ok      **$nom** (${d} s${forme_txt:+, $forme_txt}) : \`$cmd\`")
    if [ "${FORME[$nom]}" = ciblee ] && [ -z "$REPRISE" ]; then
      avertis+=("\`$nom\` est vert dans sa forme ciblée seulement : son dernier passage complet (tête ${ENTIER[$nom]:0:8}) était rouge. Elle compte verte ; la suite complète n'est revue verte que par la CI de fin de lot.")
    fi
  elif [ "$rc" -eq 2 ] && [ "$sortie2" = attente ]; then
    ETAT[$nom]=non-joue; non_joues+=("$nom")
    MOTIF[$nom]=$(motif_du_journal "$log")
    lignes+=("- NON JOUÉ **$nom** (${d} s, sortie 2 : la commande n'a pas pu tourner ; motif : ${MOTIF[$nom]:-non écrit au journal}) : \`$cmd\`, journal \`$log\`")
  elif [ "$rc" -eq 2 ] && [ -n "$sortie2" ]; then
    ETAT[$nom]=ok
    # un motif écrit au journal (banc absent du dépôt, par exemple) dit pourquoi ; sinon, c'est la CI qui jugera
    m=$(motif_du_journal "$log")
    if [ -n "$m" ]; then
      lignes+=("- non joué **$nom** (${d} s, sortie 2 : la commande n'a pas pu tourner ; motif : $m) : \`$cmd\`, journal \`$log\`")
    else
      lignes+=("- non joué **$nom** (${d} s, sortie 2 : la commande n'a pas pu tourner, la CI de fin de lot jugera) : \`$cmd\`, journal \`$log\`")
    fi
  else
    ETAT[$nom]=rouge
    motif="sortie $rc"; [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ] && motif="arrêtée au délai de $DELAI s"
    lignes+=("- ROUGE   **$nom** (${d} s, $motif${forme_txt:+, $forme_txt}) : \`$cmd\`, journal \`$log\`")
    rouges+=("$nom")
  fi
done <"$LISTE"
rm -rf "$T"  # dossiers temporaires de ce passage

[ "$n" -gt 0 ] || { echo "fin-mecanique : aucune commande dans $LISTE" >&2; exit 2; }
# nom, état, tête : format lu par le lanceur et d'autres outils ; forme jouée et tête du dernier passage complet ajoutées
# en fin de ligne
for nom in "${noms[@]}"; do
  printf '%s\t%s\t%s\t%s\t%s\n' "$nom" "${ETAT[$nom]}" "${SHA[$nom]}" "${FORME[$nom]}" "${ENTIER[$nom]}"
done >"$J/etat.tsv"
echo "## ${MECA_TITRE:-Partie mécanique de la fin de lot} : $APP, tête $(git rev-parse --short HEAD 2>/dev/null) ($(git rev-parse --abbrev-ref HEAD 2>/dev/null)), $(date '+%d/%m %H:%M')"
echo
dont=""; [ "$repris" -gt 0 ] && dont=", dont $repris verte(s) au passage précédent et non rejouée(s)"
[ "$cibles" -gt 0 ] && dont="$dont, $cibles commande(s) longue(s) en forme ciblée"
for a in "${entetes[@]}"; do echo "$a"; echo; done
for a in "${PORT_ARRETS[@]}"; do echo "**Port libéré** : $a."; echo; done
if [ ${#rouges[@]} -gt 0 ]; then echo "Verdict : **ROUGE**, ${#rouges[@]} commande(s) sur $n : ${rouges[*]}."
elif [ ${#non_joues[@]} -gt 0 ]; then
  echo "Verdict : **NON JOUÉ**, ${#non_joues[@]} commande(s) sur $n n'ont pas pu tourner : ${non_joues[*]} (ni vert ni rouge)."
  for nom in "${non_joues[@]}"; do [ -n "${MOTIF[$nom]:-}" ] && echo "Motif ($nom) : ${MOTIF[$nom]}"; done
else echo "Verdict : **VERT** ($n commandes$dont)."; fi
# une ligne pour le log de chaîne du lanceur : ce qui a été joué des commandes longues
[ ${#longues[@]} -gt 0 ] && { echo; echo "Commandes longues : $(printf '%s ; ' "${longues[@]}" | sed 's/ ; $//')"; }
[ -n "$REPRISE" ] && [ "$cibles" -gt 0 ] && { echo; echo "Reprise (tête d'avant ${REPRISE:0:8}) : commandes longues jouées dans leur forme ciblée ; la suite complète est jouée une seule fois, par la CI de fin de reprise."; }
for a in "${avertis[@]}"; do echo; echo "**Attention** : $a"; done
echo
echo "Jouées par le lanceur, sans Claude, dans \`$DEPOT\`, avec $W workers (\`W=$W\`, \`J=$J\`, \`T=$T\`, \`BASE=$BASE\`, \`E2E_PORT=$E2E_PORT\`) :"
echo
printf '%s\n' "${lignes[@]}"
for nom in "${rouges[@]}"; do
  echo; echo "### $nom : relevés et fin du journal"; echo
  echo '```'
  grep -aE '^(FAILED|ERROR) | FAIL  |^ *[×✗] |error TS[0-9]+' "$J/$nom.log" 2>/dev/null | cut -c1-300 | head -n 40
  echo '[…]'
  tail -n 40 "$J/$nom.log" 2>/dev/null | cut -c1-300
  echo '```'
done
[ ${#rouges[@]} -eq 0 ] || exit 1
[ ${#non_joues[@]} -eq 0 ] || exit 3
exit 0
