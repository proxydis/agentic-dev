#!/usr/bin/env bash
# shellcheck disable=SC2016  # verifier() fait eval : les expressions entre apostrophes sont voulues
# Essai de run-lot-mobile.sh contre des faux (méthode de tests/essai-run-lot.sh) : dépôt git réel avec un
# remote nu local, faux claude, gh, curl, systemd-run et systemctl dans $T/bin, fin-mecanique.sh COPIÉ (jamais modifié)
# depuis ce dépôt, listes de fin mécanique propres à l'essai. Aucun effet
# réel : ni GitHub, ni Trello, ni systemd, ni Claude, ni iPad. Sortie 0 = tout passe.
set -uo pipefail
ICI=$(dirname "$(realpath "$0")")
OUTIL=$(dirname "$ICI")
SOURCE_MECA=$OUTIL/fin-mecanique.sh
# les marques sont lues par le vrai hook des runners (tenu_par_ci de ci-runner/debut-job.sh, relu tel quel)
DEBUT_JOB=$OUTIL/ci-runner/debut-job.sh
T=$(mktemp -d /tmp/essai-run-lot-mobile-XXXXXX)
ECHECS=0
verifier() { if eval "$1"; then echo "  ok   $2"; else echo "  ÉCHEC $2"; ECHECS=$((ECHECS + 1)); fi; }

mkdir -p "$T/bin" "$T/home" "$T/listes" "$T/slots"
cp "$OUTIL/run-lot-mobile.sh" "$T/run-lot-mobile.sh"
cp "$OUTIL/cycle-mobile" "$T/cycle-mobile"   # quota_vu lit l'heure de reprise par heure_reprise de cycle-mobile
cp "$SOURCE_MECA" "$T/fin-mecanique.sh"
mkdir -p "$T/base/cycles/M1.2.0"            # dossier du cycle M1.2.0 : le lanceur y copie ses marques
# tenu.sh : applique tenu_par_ci de debut-job.sh (extrait tel quel) à slots/ci-locale.qui, pendant la partie mécanique
{ echo 'QUI=$ESSAI_T/slots/ci-locale.qui'; sed -n '/^tenu_par_ci() {/,/^}/p' "$DEBUT_JOB"
  echo 'cp "$QUI" "$ESSAI_T/qui-vu.txt" 2>/dev/null; if d=$(tenu_par_ci); then echo "RECONNU : $d"; else echo NON; fi'; } >"$T/tenu.sh"
PY=$(command -v python3)

# ---- faux claude : lit le prompt, écrit un fichier, commit, push ; « QUOTA » : message de limite
cat >"$T/bin/claude" <<EOF
#!$PY -I
import os, re, subprocess, sys
p = sys.stdin.read()
open(os.environ["ESSAI_T"] + "/prompts.log", "a").write("=====\n" + p)
open(os.environ["ESSAI_T"] + "/args.log", "a").write(" ".join(sys.argv[1:]) + "\n")
# lignes de commande des processus de l'unit de la passe (la passe et son bash parent), comme les lit le web
lire = lambda pid: open(f"/proc/{pid}/cmdline").read().replace("\0", " ")
open(os.environ["ESSAI_T"] + "/cmdlines.log", "a").write(lire(os.getpid()) + " || " + lire(os.getppid()) + "\n")
if "QUOTA-ICI" in p:
    print("You've hit your weekly limit · resets 7pm (Europe/Paris)"); sys.exit(1)
if "PARLE-QUOTA" in p:
    print("Note : le quota hebdomadaire, quand on a hit the weekly limit, resets at 7pm.")
if "Passe de CORRECTION" in p:
    nom = "corrige.txt"
else:
    m = re.search(r"FICHIER: (\S+)", p) or re.search(r"# Étape (\S+)", p)
    nom = (m.group(1) if m else "x") + ".txt"
open(nom, "a").write("passe\n")
br = subprocess.run(["git", "rev-parse", "--abbrev-ref", "HEAD"], capture_output=True, text=True).stdout.strip()
for c in (["git", "add", nom], ["git", "commit", "-qm", "passe " + nom], ["git", "push", "-q", "origin", br]):
    subprocess.run(c, check=True, capture_output=True)
print("passe terminée")
EOF
# ---- faux systemd-run : note l'unit, exécute la commande après les options
cat >"$T/bin/systemd-run" <<EOF
#!$PY -I
import os, subprocess, sys
a = sys.argv[1:]
unit, wd, env, i, props = None, None, dict(os.environ), 0, []
while i < len(a) and a[i].startswith("-"):
    o = a[i]
    if o in ("--unit", "-p", "--working-directory", "--setenv"):
        v = a[i + 1]
        if o == "--unit": unit = v
        if o == "-p": props.append(v)
        if o == "--working-directory": wd = v
        if o == "--setenv" and "=" in v: k, _, x = v.partition("="); env[k] = x
        i += 2
    else:
        i += 1
open(os.environ["ESSAI_T"] + "/units.log", "a").write(f"{unit}\n")
open(os.environ["ESSAI_T"] + "/props.log", "a").write(f"{unit} {' '.join(props)}\n")
sys.exit(subprocess.run(a[i:], cwd=wd, env=env).returncode)
EOF
cat >"$T/bin/systemctl" <<'EOF'
#!/bin/sh
exit 0
EOF
# ---- faux curl (Trello) : note la requête, répond 200
cat >"$T/bin/curl" <<'EOF'
#!/bin/sh
for a in "$@"; do case $a in http*) echo "$a" >>"$ESSAI_T/trello.log" ;; esac; done
printf 200
EOF
# ---- faux gh : PR dans un JSON, appels notés
cat >"$T/bin/gh" <<EOF
#!$PY -I
import json, os, sys
f = os.environ["ESSAI_T"] + "/gh.json"
m = json.load(open(f)) if os.path.exists(f) else {"prs": {}, "appels": []}
a = sys.argv[1:]
m["appels"].append(a)
def opt(n):
    return a[a.index(n) + 1] if n in a else None
rc = 0
if a[:2] == ["pr", "list"]:
    ps = [p for p in m["prs"].values() if p["head"] == opt("--head") and p["base"] == opt("--base")]
    if opt("--jq"):
        print(ps[0]["num"] if ps else "")
    else:
        print(json.dumps([{"number": p["num"]} for p in ps]))
elif a[:2] == ["pr", "create"]:
    n = 30 + len(m["prs"])
    m["prs"][str(n)] = {"num": n, "head": opt("--head"), "base": opt("--base"), "draft": "--draft" in a,
                        "labels": [opt("--label")] if opt("--label") else []}
    print(f"https://github.com/mon-org/app-mobile/pull/{n}")
elif a[:2] == ["pr", "edit"]:
    p = m["prs"][a[2]]; l = opt("--add-label")
    if l and l not in p["labels"]: p["labels"].append(l)
elif a[:2] == ["pr", "ready"]:
    m["prs"][a[2]]["draft"] = "--undo" in a
elif a[:2] == ["run", "list"]:
    pass
json.dump(m, open(f, "w"))
sys.exit(rc)
EOF
chmod +x "$T/bin/"*

# ---- dépôt mobile : remote nu, release/1.2.0, clone du développeur
git init -q --bare "$T/origine.git"
git clone -q "$T/origine.git" "$T/app-mobile" 2>/dev/null
git -C "$T/app-mobile" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
git -C "$T/app-mobile" push -q origin HEAD:refs/heads/release/1.2.0
git -C "$T/app-mobile" config user.name essai; git -C "$T/app-mobile" config user.email essai@essai
git -C "$T/app-mobile" fetch -q origin

export ESSAI_T=$T HOME=$T/home TRELLO_API_KEY=k TRELLO_TOKEN=t
export PATH_LOT="$T/bin:/usr/local/bin:/usr/bin:/bin" CLAUDE=$T/bin/claude SYSTEMD_RUN=$T/bin/systemd-run \
       SYSTEMCTL=$T/bin/systemctl GH=$T/bin/gh CURL=$T/bin/curl SLOTS=$T/slots SEUIL_MIO=1 PAS_S=1 MECA_PAS_S=1 \
       LISTES_MECA=$T/listes FIN_MECA=$T/fin-mecanique.sh MECA_DISQUE_MIO=1 CYCLE_MOBILE_BASE=$T/base
# unit du lanceur : vide (lanceur hors unit) sauf dans le cas 2 ter ; jamais celle de la session qui lance l'essai
export RUN_LOT_MOBILE_SELF=
# réglages de la machine : ceux de l'essai seulement, jamais le run-lot.conf d'à côté
cat >"$T/run-lot.conf" <<'EOF'
DEPOT_MOBILE=mon-org/app-mobile
TRELLO_LISTE_WIP=liste-wip
TRELLO_LISTE_ATTENTE=liste-attente
EOF
export RUN_LOT_CONFIG=$T/run-lot.conf CYCLE_MOBILE_CONFIG=$OUTIL/cycle-mobile.example.json

lot() {  # <nom> : dossier de lot neuf
  local d=$T/$1
  mkdir -p "$d"
  cat >"$d/lot.conf" <<EOF2
VERSION=M1.2.0
REL=release/1.2.0
REPO_MOBILE=$T/app-mobile
PREFIX=${2:-m120}
declare -A CARTE=([3]=carte3 [4]=carte4)
EOF2
  echo "$d"
}

echo "1. impl : deux voies en parallèle, une carte = une passe, apres=, PR en brouillon avec ci-en-pause, Trello"
L=$(lot impl)
printf 'A1 A 3\nB1 B 4\nB2 B - apres=A1\n' >"$L/etapes.txt"
for s in A1 B1 B2; do echo "FICHIER: $s" >"$L/step-$s.md"; done
echo "# carte 3" >"$L/card-3.md"
bash "$T/run-lot-mobile.sh" "$L" impl >/dev/null 2>&1; rc=$?
verifier '[ "$rc" -eq 0 ]' "impl sort en 0"
verifier 'grep -qx A1 "$L/logs/m120-ok.txt" && grep -qx B1 "$L/logs/m120-ok.txt" && grep -qx B2 "$L/logs/m120-ok.txt"' "trois étapes réussies"
verifier 'git -C "$T/app-mobile" ls-remote --heads origin | grep -q "feat/M120-lot-ios" && git -C "$T/app-mobile" ls-remote --heads origin | grep -q "feat/M120-lot-commun"' "une branche par voie poussée"
verifier '[ -d "$T/app-mobile-wt-m120-ios" ] && [ -d "$T/app-mobile-wt-m120-commun" ]' "un worktree par voie"
verifier 'grep -qx "dev-m120-p-a1" "$T/units.log" && grep -qx "dev-m120-p-b2" "$T/units.log"' "une unit dev-m120-p-<id> (minuscules) par passe"
verifier '! grep -q "BindsTo\|After=" "$T/props.log"' "lanceur hors unit : passe sans BindsTo ni After"
# règle du web (run-lot.sh, debut-job.sh, data-job.sh:jobs_lourds_externes) : une unit dont un processus porte
# « run-lot.sh » n'est pas recomptée ; chaque passe doit la porter (sinon elle retire un 2e créneau au web)
# (le parent direct doit être le bash de l'unit : le faux systemd-run, hors de l'unit en vrai, ne compte pas)
verifier '[ "$(wc -l <"$T/cmdlines.log")" -ge 3 ] && ! grep -v " || /bin/bash -c .* run-lot\.sh:mobile-passe " "$T/cmdlines.log" | grep -q .' "chaque passe porte « run-lot.sh » dans un processus de son unit"
verifier '$PY -I -c "import json,sys; m=json.load(open(sys.argv[1])); ps=m[\"prs\"].values(); sys.exit(0 if len(ps)==2 and all(p[\"draft\"] and \"ci-en-pause\" in p[\"labels\"] and p[\"base\"]==\"release/1.2.0\" for p in ps) else 1)" "$T/gh.json"' "une PR par voie, brouillon, ci-en-pause"
verifier '! grep -q "\"reopen\"\|\"close\"" "$T/gh.json"' "jamais de close/reopen"
verifier 'grep -q "cards/carte3?idList=liste-attente" "$T/trello.log"' "carte 3 en Waiting for review après sa passe"
verifier 'grep -q "AUCUN build" "$T/prompts.log" && grep -q "iPad : interdit" "$T/prompts.log"' "cadre : ni Xcode Cloud ni iPad"

verifier '! grep -q -- "--model" "$T/args.log"' "MODELE vide : modèle par défaut de Claude Code"

echo "2. pause-quota : la passe bute sur la limite, étape non notée faite, pause-quota.json écrit, arrêt propre"
L=$(lot quota)
printf 'A1 A 3\n' >"$L/etapes.txt"
echo "QUOTA-ICI" >"$L/step-A1.md"
bash "$T/run-lot-mobile.sh" "$L" impl >/dev/null 2>&1; rc=$?
verifier '[ "$rc" -eq 0 ] && [ -s "$L/pause-quota.json" ]' "sortie 0, pause-quota.json écrit"
verifier 'cmp -s "$L/pause-quota.json" "$T/base/cycles/M1.2.0/pause-quota.json" && grep -q "\"id\": \"m120-A1-" "$L/pause-quota.json"' "copie dans le dossier du cycle, même id"
verifier 'grep -q "PAUSE-QUOTA : étape A1 non notée faite, arrêt propre ; reprise 20" "$L/logs/m120-impl-chain.log"' "ligne PAUSE-QUOTA au journal du lanceur, reprise lue"
verifier '! grep -qx A1 "$L/logs/m120-ok.txt" 2>/dev/null && ! grep -qx A1 "$L/logs/m120-faites.txt" 2>/dev/null' "étape ni réussie ni faite"
verifier '$PY -I -c "import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if d[\"reprise\"] and \"T19:00:00\" in d[\"reprise\"] and \"limit\" in d[\"motif\"] else 1)" "$L/pause-quota.json"' "heure de reprise lue (19:00)"

echo "2 bis. une passe qui parle de quota sans limite réelle : pas de pause"
L=$(lot parle m123)
printf 'impl A -\n' >"$L/etapes.txt"
printf 'FICHIER: P2\nPARLE-QUOTA\n' >"$L/step-impl.md"
bash "$T/run-lot-mobile.sh" "$L" impl >/dev/null 2>&1; rc=$?
verifier '[ "$rc" -eq 0 ] && [ ! -e "$L/pause-quota.json" ] && grep -qx impl "$L/logs/m123-ok.txt"' "passe réussie, aucune pause-quota"
verifier 'grep -qx "dev-m123-p-impl" "$T/units.log"' "étape nommée impl : unit dev-m123-p-impl, distincte du lanceur dev-m123-impl"

echo "2 ter. lanceur dans une unit, la passe y est liée (BindsTo, After) ; préfixe à tirets (M1.11.1)"
L=$(lot lie m1-11-1)
echo "MODELE=modele-essai" >>"$L/lot.conf"
sed -i 's/VERSION=M1.2.0/VERSION=M1.11.1/' "$L/lot.conf"
printf 'A1 A -\n' >"$L/etapes.txt"
echo "FICHIER: L1" >"$L/step-A1.md"
RUN_LOT_MOBILE_SELF=dev-m1-11-1-impl.service bash "$T/run-lot-mobile.sh" "$L" impl >/dev/null 2>&1; rc=$?
verifier '[ "$rc" -eq 0 ] && grep -qx A1 "$L/logs/m1-11-1-ok.txt"' "passe réussie avec le préfixe m1-11-1"
verifier 'tail -1 "$T/args.log" | grep -q -- "--print --model modele-essai$"' "MODELE de lot.conf passé à Claude Code"
verifier 'grep -qx "dev-m1-11-1-p-a1 MemoryHigh=6G MemoryMax=7G BindsTo=dev-m1-11-1-impl.service After=dev-m1-11-1-impl.service" "$T/props.log"' "passe liée à l'unit du lanceur : BindsTo= et After="
verifier 'git -C "$T/app-mobile" ls-remote --heads origin | grep -q "refs/heads/feat/M1-11-1-lot-ios$" && [ -d "$T/app-mobile-wt-m1-11-1-ios" ]' "branche feat/M1-11-1-lot-ios et worktree -wt-m1-11-1-ios"

echo "3. fin : relecture, partie mécanique rouge, correction ciblée, vert, ligne PASSE"
L=$(lot fin m121)
printf 'A1 A 3\n' >"$L/etapes.txt"
echo "FICHIER: F3" >"$L/step-A1.md"
cat >"$T/listes/fin-mecanique-ios.txt" <<'EOF'
marque | bash "$ESSAI_T/tenu.sh" >>"$ESSAI_T/tenu.txt"
correction | test -f corrige.txt || { echo "Pour passer au vert : ajoute corrige.txt"; exit 1; }
EOF
bash "$T/run-lot-mobile.sh" "$L" impl >/dev/null 2>&1; rc=$?
verifier '[ "$rc" -eq 0 ]' "impl de la voie A"
sortie=$(bash "$T/run-lot-mobile.sh" "$L" fin 2>/dev/null); rc=$?; export sortie
verifier '[ "$rc" -eq 0 ]' "fin sort en 0"
verifier 'grep -qx "FIN-A" "$L/logs/m121-ok.txt" && grep -qx "FIN-A-c1" "$L/logs/m121-ok.txt"' "relecture puis une passe de correction"
verifier 'grep -q "Verdict : \*\*ROUGE" "$L/logs/m121-FIN-A-meca-1.md" && grep -q "Verdict : \*\*VERT" "$L/logs/m121-FIN-A-meca-2.md"' "mécanique rouge puis verte (fin-mecanique.sh non modifié)"
verifier 'grep -q "Pour passer au vert" "$T/prompts.log" && grep -q "GRILLE-MOBILE.md" "$T/prompts.log"' "le rapport et la grille mobile vont dans les prompts"
verifier '[ -f "$L/passe-prete" ] && [ "$(echo "${sortie}" | tail -1 | cut -c1-38)" = "PASSE : cycle-mobile passe M1.2.0 --ve" ]' "marque passe-prete et ligne PASSE finale"
verifier 'cmp -s "$SOURCE_MECA" "$T/fin-mecanique.sh"' "fin-mecanique.sh intact"
verifier '[ ! -e "$T/slots/meca.qui" ] && [ ! -e "$T/slots/ci-locale.qui" ] && flock -n "$T/slots/meca.lock" true && flock -n "$T/slots/ci-locale.lock" true' "verrous mécaniques rendus, marques effacées (rm -f)"
# pendant la partie mécanique, debut-job.sh:tenu_par_ci (code du web) reconnaît la marque : un job de CI web
# attend jusqu'à plafond_ci au lieu de refuser au bout d'attente_max
verifier '[ -s "$T/tenu.txt" ] && ! grep -qv "^RECONNU : partie mécanique m121 FIN-A" "$T/tenu.txt"' "ci-locale.qui reconnue par tenu_par_ci du web ($(head -1 "$T/tenu.txt" 2>/dev/null))"
verifier 'grep -q " partie-mecanique m121 FIN-A$" "$T/qui-vu.txt"' "format exact du web : <pid> <début> partie-mecanique <PREFIX> <étape>"
verifier '[ -f "$T/base/cycles/M1.2.0/passe-prete" ]' "passe-prete copiée dans le dossier du cycle"

echo "4. fin toujours rouge après 2 corrections : la main reste au développeur, pas de passe-prete"
L=$(lot rouge m122)
printf 'A1 A 3\n' >"$L/etapes.txt"
echo "FICHIER: R4" >"$L/step-A1.md"
cat >"$T/listes/fin-mecanique-ios.txt" <<'EOF'
toujours | exit 1
EOF
bash "$T/run-lot-mobile.sh" "$L" impl >/dev/null 2>&1
bash "$T/run-lot-mobile.sh" "$L" fin >/dev/null 2>&1; rc=$?
verifier '[ "$rc" -ne 0 ] && [ ! -f "$L/passe-prete" ] && grep -qx "FIN-A-c2" "$L/logs/m122-ok.txt" && ! grep -qx "FIN-A-c3" "$L/logs/m122-ok.txt"' "deux corrections au plus, sortie non nulle"

echo "5. créneaux partagés avec le web : attente tant que les 3 sont tenus"
L=$(lot creneau m130)
sed -i 's/M1.2.0/M1.3.0/; s#release/1.2.0#release/1.2.0#' "$L/lot.conf"
printf 'A1 A -\n' >"$L/etapes.txt"
echo "FICHIER: C1" >"$L/step-A1.md"
( exec 7>"$T/slots/creneau-1.lock" 8>"$T/slots/creneau-2.lock" 9>"$T/slots/creneau-3.lock"; flock 7; flock 8; flock 9; sleep 4 ) &
sleep 0.5
debut=$(date +%s)
bash "$T/run-lot-mobile.sh" "$L" impl >/dev/null 2>&1
duree=$(( $(date +%s) - debut ))
verifier '[ "$duree" -ge 3 ] && grep -q "attente d.un créneau" "$L/logs/m130-impl-chain.log"' "passe partie après la libération d'un créneau (${duree} s)"
wait

echo "6. refus : PREFIX en majuscules, version web"
L=$(lot refus M120)
bash "$T/run-lot-mobile.sh" "$L" etat >/dev/null 2>&1; rc=$?
export rc
verifier '[ "$rc" -eq 2 ]' "PREFIX M120 refusé (units en minuscules)"
L=$(lot refus2 m1-11)
bash "$T/run-lot-mobile.sh" "$L" etat >/dev/null 2>&1; rc=$?
verifier '[ "$rc" -eq 2 ]' "PREFIX m1-11 refusé (trois composants)"
L=$(lot etat-br m120r1)
printf 'A1 A -\nB1 B -\n' >"$L/etapes.txt"
sortie=$(bash "$T/run-lot-mobile.sh" "$L" etat 2>/dev/null); export sortie
verifier 'printf "%s\n" "$sortie" | grep -q "branche feat/M120-lot-" && ! printf "%s\n" "$sortie" | grep -q "feat/Mm"' "reprise m120r1 : même branche feat/M120-lot-<voie>"
L=$(lot web)
sed -i 's/VERSION=M1.2.0/VERSION=1.0.0/' "$L/lot.conf"
bash "$T/run-lot-mobile.sh" "$L" etat >/dev/null 2>&1; rc=$?
verifier '[ "$rc" -eq 2 ]' "version web 1.0.0 refusée"
L=$(lot sansdepot)
RUN_LOT_CONFIG=/dev/null bash "$T/run-lot-mobile.sh" "$L" etat >/dev/null 2>"$T/sansdepot.txt"; rc=$?
verifier '[ "$rc" -eq 2 ] && grep -q "DEPOT" "$T/sansdepot.txt"' "dépôt GitHub non réglé : refus qui dit où le poser"

if [ "$ECHECS" -eq 0 ]; then
  echo "TOUT PASSE"; rm -rf "$T"; exit 0
fi
echo "$ECHECS ÉCHEC(S) (dossier gardé : $T)"; exit 1
