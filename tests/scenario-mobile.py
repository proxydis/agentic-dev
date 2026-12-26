#!/usr/bin/env python3
"""Banc d'essai de cycle-mobile : chaque scénario du cycle et chaque transition de la table des étapes,
contre des faux (même méthode que tests/scenario.py de cycle-lot : faux gh, openclaw, systemctl, serveur Trello ; plus faux
journalctl, git, systemd-run, faux juge_ci.py servi par le faux gh, faux file_ipad.py dans un faux worktree du
veilleur, faux ETAT/ du veilleur). Aucun effet réel : PATH, HOME, TMPDIR et toutes les variables CYCLE_MOBILE_* pointent
dans un dossier temporaire. Horloge fictive (CYCLE_MOBILE_MAINTENANT). Sortie 0 = tout passe.

  python3 -I tests/scenario-mobile.py [-k <mot du titre>] [-v] [-j <tranches jouées en parallèle>]
"""
import datetime as dt
import fcntl
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import urllib.parse
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

ICI = Path(__file__).resolve().parent
OUTIL = ICI.parent / "cycle-mobile"
RACINE = Path(tempfile.mkdtemp(prefix="cycle-mobile-banc-"))
BIN = RACINE / "bin"
ECHECS, TRANSITIONS, LOTS = [], set(), []
VERBEUX = "-v" in sys.argv


def option(nom, defaut=None):
    return sys.argv[sys.argv.index(nom) + 1] if nom in sys.argv else defaut


FILTRE = option("-k")
PARALLELE = int(option("-j", "1"))
TRANCHE = option("--tranche")  # « i/n:<fichier des transitions couvertes> », posée par -j seulement
CLE = "agent:dev:slack:channel:c0test:thread:1700000000.000100"
T0 = dt.datetime(2027, 1, 4, 9, 0, tzinfo=dt.timezone.utc)

# ---------------------------------------------------------------- faux binaires (le monde est un JSON sous flock)

COMMUN = r'''
import fcntl, json, os, sys
MONDE = os.environ.get("MONDE") or "@MONDE@"
def charger():
    f = open(MONDE + ".lock", "w"); fcntl.flock(f, fcntl.LOCK_EX)
    return json.load(open(MONDE)), f
def sauver(m, f):
    tmp = MONDE + ".tmp"; open(tmp, "w").write(json.dumps(m)); os.replace(tmp, MONDE); f.close()
'''

FAUX_GH = COMMUN + r'''
import base64, re
a = sys.argv[1:]
m, verrou = charger()
ECRIT = ("merge", "create", "ready", "rerun", "edit", "close", "reopen", "cancel")
rc = 0
def opt(nom, defaut=None):
    return a[a.index(nom) + 1] if nom in a else defaut
def pr_json(p):
    return {"number": p["num"], "state": p.get("state", "OPEN"), "headRefOid": p["sha"], "headRefName": p["branche"],
            "baseRefName": p["base"], "baseRefOid": m["refs"].get(p["base"], "b" * 40), "labels": [{"name": x} for x in p.get("labels", [])],
            "mergeable": p.get("mergeable", "MERGEABLE"), "mergeCommit": {"oid": p["merge"]} if p.get("merge") else None,
            "url": f"https://github.com/mon-org/app-mobile/pull/{p['num']}", "isDraft": p.get("draft", False),
            "title": p.get("titre", "PR"), "author": {"login": p.get("auteur", "dev")}}
ecriture = (len(a) > 1 and a[0] in ("pr", "run", "workflow") and a[1] in ECRIT + ("run",)) or \
           (a[:1] == ["api"] and "-X" in a and opt("-X") != "GET")
m.setdefault("appels", []).append({"args": a, "ecriture": bool(ecriture)})
try:
    if a[:2] == ["auth", "status"]:
        rc = 0 if m.get("gh_auth", True) else 1
        print("Logged in" if rc == 0 else "The token in default is invalid", file=sys.stderr)
    elif a[:2] == ["auth", "token"]:
        print("jeton-de-test")
    elif a[:2] == ["pr", "list"]:
        base, head = opt("--base"), opt("--head")
        res = [pr_json(p) for p in m["prs"].values() if p.get("state", "OPEN") == "OPEN"
               and (not base or p["base"] == base) and (not head or p["branche"] == head)]
        print(json.dumps(sorted(res, key=lambda x: x["number"])))
    elif a[:2] == ["pr", "view"]:
        print(json.dumps(pr_json(m["prs"][a[2]])))
    elif a[:2] == ["pr", "ready"]:
        p = m["prs"][a[2]]
        p["draft"] = "--undo" in a
        m.setdefault("evenements", []).append({"pr": p["num"], "type": "converted_to_draft" if "--undo" in a else "ready_for_review"})
    elif a[:2] == ["pr", "merge"]:
        p = m["prs"][a[2]]
        if m.get("merge_refuse"):
            print("GraphQL: Base branch was modified", file=sys.stderr); rc = 1
        elif opt("--match-head-commit") != p["sha"]:
            print("Head branch was modified. Review and try the merge again.", file=sys.stderr); rc = 1
        else:
            p["state"] = "MERGED"; p["merge"] = "m" + p["sha"][1:]
            m["refs"][p["base"]] = p["merge"]
            m.setdefault("merges", []).append({"pr": p["num"], "methode": "--squash" if "--squash" in a else "--merge", "sha": p["sha"]})
            for q in m["prs"].values():  # la base a bougé : les autres PR vers elle sont à rejouer
                if q["base"] == p["base"] and q.get("state", "OPEN") == "OPEN" and q["num"] in m.get("conflit_apres_merge", []):
                    q["mergeable"] = "CONFLICTING"
    elif a[:2] == ["pr", "create"]:
        n = m.get("next_pr", 100); m["next_pr"] = n + 1
        m["prs"][str(n)] = {"num": n, "branche": opt("--head"), "base": opt("--base"), "sha": m["refs"][opt("--head")],
                            "labels": [], "titre": opt("--title")}
        print(f"https://github.com/mon-org/app-mobile/pull/{n}")
    elif a[:2] == ["run", "rerun"]:
        m.setdefault("relances", []).append({"run": a[2], "failed": "--failed" in a})
    elif a[:2] == ["run", "view"] and "--log-failed" in a:
        print(m.get("logs", {}).get(a[2], ""))
    elif a[:2] == ["workflow", "run"]:
        m.setdefault("dispatchs", []).append(a)
    elif a[0] == "api":
        meth = opt("-X", "GET")
        chemin = next(x for x in a[1:] if not x.startswith("-") and x not in (meth, "-", ".ahead_by"))
        corps = json.loads(sys.stdin.read() or "{}") if "--input" in a else {}
        p = urllib_parse = None
        chemin_seul, _, q = chemin.partition("?")
        qs = dict(x.split("=", 1) for x in q.split("&") if "=" in x)
        c = chemin_seul.split("/")[3:] if chemin_seul.startswith("repos/") else chemin_seul.split("/")
        def sortie(x):
            if "--jq" in a and opt("--jq") == ".ahead_by":
                print(json.dumps(x.get("ahead_by", 0)))
            else:
                print(json.dumps(x))
        if meth == "DELETE" and c[0] == "issues":
            pr = m["prs"][c[1]]; pr["labels"] = [x for x in pr.get("labels", []) if x != c[3]]
            sortie({})
        elif c[:3] == ["git", "ref", "heads"]:
            b = "/".join(c[3:])
            if b not in m["refs"]:
                print('{"message":"Not Found"} (HTTP 404)', file=sys.stderr); rc = 1
            else:
                sortie({"object": {"sha": m["refs"][b]}})
        elif c[:2] == ["git", "refs"] and meth == "POST":
            m["refs"][corps["ref"].replace("refs/heads/", "")] = corps["sha"]; sortie({"ref": corps["ref"]})
        elif c[:3] == ["git", "refs", "heads"] and meth == "PATCH":
            m["refs"]["/".join(c[3:])] = corps["sha"]; sortie({})
        elif c[:2] == ["git", "blobs"] and meth == "POST":
            m.setdefault("blobs", []).append(corps["content"]); sortie({"sha": f"blob{len(m['blobs'])}"})
        elif c[:2] == ["git", "trees"] and meth == "POST":
            m.setdefault("arbres", []).append(corps); sortie({"sha": f"arbre{len(m['arbres'])}"})
        elif c[:2] == ["git", "commits"] and meth == "POST":
            sha = "r" + ("%039d" % (len(m.get("commits_release", [])) + 1))
            m.setdefault("commits_release", []).append({"sha": sha, **corps}); sortie({"sha": sha})
        elif c[:2] == ["git", "commits"]:
            sortie({"sha": c[2], "tree": {"sha": "arbre-" + c[2]}, "parents": [{"sha": "p" + c[2][1:]}]})
        elif c[0] == "contents":
            chem, ref = "/".join(c[1:]), qs.get("ref")
            if chem == ".github/scripts/juge_ci.py":
                if ref in m.get("sans_juge_ci", []):
                    print('{"message":"Not Found"} (HTTP 404)', file=sys.stderr); rc = 1
                else:
                    m.setdefault("copies_ci", []).append(ref)
                    sortie({"encoding": "base64", "content": base64.b64encode(m["juge_ci"].encode()).decode(), "sha": "x"})
            elif chem in m.get("fichiers", {}):
                sortie({"encoding": "base64", "content": base64.b64encode(m["fichiers"][chem].encode()).decode(), "sha": "y"})
            else:
                print('{"message":"Not Found"} (HTTP 404)', file=sys.stderr); rc = 1
        elif c[0] == "pulls" and c[2] == "files":
            fichiers = m["prs"][c[1]].get("fichiers", ["ios/App/Sources/Vue.swift"])
            page = int(qs.get("page", 1))
            sortie([{"filename": f} for f in fichiers[(page - 1) * 100: page * 100]])
        elif c[:3] == ["actions", "workflows", "mobile.yml"]:
            rs = [r for r in m.get("runs", []) if r["head_sha"] == qs.get("head_sha") and r["event"] == qs.get("event")]
            sortie({"workflow_runs": rs})
        elif c[:2] == ["actions", "runs"] and c[3] == "jobs":
            r = next((r for r in m.get("runs", []) if str(r["id"]) == c[2]), {})
            sortie({"jobs": r.get("jobs", [])})
        elif c[:2] == ["actions", "runners"]:
            sortie({"runners": m.get("runners", [])})
        elif c[0] == "commits" and len(c) > 2 and c[2] == "check-runs":
            sortie({"check_runs": m.get("checks", {}).get(c[1], [
                {"name": "App | PR et release | Build - iOS", "status": "completed", "conclusion": "success", "started_at": "2027-01-01T00:00:00Z"},
                {"name": "App | PR et release | Test - iOS", "status": "completed", "conclusion": "success", "started_at": "2027-01-01T00:00:00Z"}])})
        elif c[0] == "commits":
            sortie({"commit": {"committer": {"date": m.get("dates", {}).get(c[1], "2020-01-01T00:00:00Z")}}})
        elif c[0] == "compare":
            cle = "/".join(c[1:])
            sortie(m.get("compare", {}).get(cle, {"status": "ahead", "ahead_by": 1, "commits": [], "total_commits": 0}))
        else:
            print(f"faux gh : api inconnue {chemin}", file=sys.stderr); rc = 1
    else:
        print(f"faux gh : commande inconnue {a}", file=sys.stderr); rc = 1
finally:
    sauver(m, verrou)
sys.exit(rc)
'''

FAUX_OPENCLAW = COMMUN + r'''
a = sys.argv[1:]
m, verrou = charger()
rc = 0
try:
    m.setdefault("appels_openclaw", []).append(a[:3])
    if a[:3] == ["gateway", "call", "agent"]:
        params = json.loads(a[a.index("--params") + 1])
        if m.get("gateway_en_panne"):
            print("gateway injoignable", file=sys.stderr); rc = 1
        else:
            m.setdefault("reveils", []).append(params)
            print(json.dumps({"status": "accepted", "runId": f"run-{len(m['reveils'])}"}))
    elif a[:3] == ["gateway", "call", "sessions.list"]:
        p = json.loads(a[a.index("--params") + 1])
        print(json.dumps({"sessions": m.get("sessions", {}).get(p["agentId"], [])}))
    elif a[:3] == ["gateway", "call", "sessions.reset"]:
        m.setdefault("resets", []).append(json.loads(a[a.index("--params") + 1])); print(json.dumps({"ok": True}))
    elif a[:2] == ["message", "send"]:
        cible = a[a.index("--target") + 1]
        texte = a[a.index("--message") + 1]
        if m.get("avis_en_panne") and m["avis_en_panne"] in texte:  # avis qui échoue
            m.setdefault("avis_rates", []).append(texte); rc = 1
        else:
            m.setdefault("dm" if cible.startswith("user:") else "avis", []).append(texte)
            print("{}")
finally:
    sauver(m, verrou)
sys.exit(rc)
'''

FAUX_SYSTEMCTL = COMMUN + r'''
import fnmatch
a = [x for x in sys.argv[1:] if x != "--user"]
m, verrou = charger()
rc = 0
try:
    m.setdefault("appels_systemctl", []).append(a)
    if a[0] == "list-units":
        motif = next((x for x in a[1:] if not x.startswith("-")), "*")
        for u in m.get("units", []):
            if fnmatch.fnmatch(u, motif):
                print(f"{u} loaded active running test")
    elif a[0] == "is-active":
        e = m.get("services", {}).get(a[1], "active")
        print(e); rc = 0 if e == "active" else 3
    elif a[0] == "restart":
        m.setdefault("redemarrages", []).append(a[1])
        if m.get("veilleur_ne_redemarre_pas"):
            m.setdefault("services", {})[a[1]] = "failed"
finally:
    sauver(m, verrou)
sys.exit(rc)
'''

FAUX_JOURNALCTL = COMMUN + r'''
m, verrou = charger()
try:
    m.setdefault("appels_journalctl", []).append(sys.argv[1:])
    for l in m.get("journal_units", []):
        print(l)
finally:
    sauver(m, verrou)
'''

FAUX_GIT = COMMUN + r'''
a = sys.argv[1:]
if a[0] == "-C":
    a = a[2:]
m, verrou = charger()
rc = 0
try:
    m.setdefault("appels_git", []).append(a)
    if a[:2] == ["rev-parse", "HEAD"]:
        print(m.get("wt_head", "c" * 40))
    elif a[0] == "status":
        print(m.get("wt_sale", ""), end="")
    elif a[0] == "fetch":
        pass
    elif a[0] == "checkout":
        m["wt_head"] = a[-1]
finally:
    sauver(m, verrou)
sys.exit(rc)
'''

FAUX_SYSTEMD_RUN = COMMUN + r'''
a = sys.argv[1:]
m, verrou = charger()
try:
    m.setdefault("systemd_run", []).append(a)
finally:
    sauver(m, verrou)
'''

# faux juge_ci.py (servi par le faux gh comme copie de base) : verdict du monde, périmètre et empreinte simplifiés
FAUX_CI_MOBILE = COMMUN + r'''
PREFIXES_HORS = ("docs/", ".github/", "android/", "ios/outils/", "commun/banc/", "commun/scenarios/")
def dans_perimetre(chemin):
    return not (chemin.startswith(PREFIXES_HORS) or chemin.endswith(".md"))
def api_github(depot, jeton):
    return None
def empreinte_commit(api, sha):
    m = json.load(open(MONDE))
    return m.get("empreintes", {}).get(sha, "emp-" + sha)
if __name__ == "__main__":
    a = sys.argv[1:]
    n = a[a.index("--pr") + 1]
    m, verrou = charger()
    m.setdefault("jugements", []).append(n)
    j = m.get("juge", {}).get(n, {"rc": 1, "texte": "::error::PR %s : run 1 : quality absent" % n})
    sauver(m, verrou)
    print(j["texte"])
    sys.exit(j["rc"])
'''

# faux file_ipad.py, posé dans le faux worktree du veilleur : file.json d'ETAT, scénarios de SON arbre
FAUX_IPAD_FILE = COMMUN + r'''
from pathlib import Path
import datetime as dt
a = sys.argv[1:]
etat = Path(os.environ["IPAD_ETAT"])
racine = Path(__file__).resolve().parents[2]
m, verrou = charger()
rc = 0
try:
    m.setdefault("file_ipad", []).append(a)
    f = etat / "file.json"
    file = json.loads(f.read_text()) if f.exists() else []
    t = {"type": a[0], "ajoutee": "x"}
    if a[0] == "banc":
        t["series"] = a[1].split(",")
    elif a[0] == "parcours":
        for n in a[1].split(","):
            if not (racine / "commun" / "scenarios" / f"{n}.json").is_file():
                raise FileNotFoundError(n)
        t["noms"] = a[1].split(",")
    elif a[0] == "installer":
        t["branche"] = a[1]
    elif a[0] == "suivre":
        r = etat / "reglages.json"
        d = json.loads(r.read_text()) if r.exists() else {}
        d["branche_suivie"] = a[1]; r.write_text(json.dumps(d)); t = None
    if t:
        file.append(t); f.write_text(json.dumps(file))
except FileNotFoundError as e:
    print(f"Traceback… FileNotFoundError: {e}", file=sys.stderr); rc = 1
finally:
    sauver(m, verrou)
sys.exit(rc)
'''


def ecrire_faux(nom, texte):
    p = BIN / nom
    p.write_text(f"#!{sys.executable} -I\n" + texte.replace("@MONDE@", str(RACINE / "monde.json")))
    p.chmod(0o755)


# ---------------------------------------------------------------- serveur Trello (comme tests/scenario.py)

class Trello(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def _rep(self, code, corps):
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps(corps).encode())

    def _lent(self):  # Trello qui pend au lieu de refuser
        lent = monde().get("trello_lent")
        if lent:
            import time
            time.sleep(lent)

    def do_GET(self):
        self._lent()
        m = monde()
        if m.get("trello_panne"):
            return self._rep(503, {})
        modifier(lambda m: m.setdefault("trello_lectures", []).append(self.path.split("?")[0]))
        self._rep(200, m["trello_reponse"] if "trello_reponse" in m else m["cartes"])

    def do_PUT(self):
        self._lent()
        u = urllib.parse.urlparse(self.path)
        q = dict(urllib.parse.parse_qsl(u.query))
        cid = u.path.split("/")[-1]

        def maj(m):
            for c in m["cartes"]:
                if c["id"] == cid:
                    c["idList"] = q.get("idList", c["idList"])
            m.setdefault("trello_ecritures", []).append(["PUT", cid, q.get("idList")])
        modifier(maj)
        self._rep(200, {"id": cid})

    def do_POST(self):
        u = urllib.parse.urlparse(self.path)
        n = int(self.headers.get("Content-Length") or 0)
        q = dict(urllib.parse.parse_qsl(self.rfile.read(n).decode()))
        res = {}

        def maj(m):
            m.setdefault("trello_ecritures", []).append(["POST", u.path, q.get("name") or q.get("text")])
            if u.path.endswith("/cards"):
                cid = f"c{len(m['cartes']) + 1}"
                m["cartes"].append({"id": cid, "name": q["name"], "idList": q["idList"], "shortUrl": f"https://t/{cid}"})
                res.update(id=cid, shortUrl=f"https://t/{cid}")
        modifier(maj)
        self._rep(200, res)


SERVEUR = HTTPServer(("127.0.0.1", 0), Trello)
SERVEUR.handle_error = lambda *a: None  # client parti avant la réponse (Trello lent) : rien à afficher
threading.Thread(target=SERVEUR.serve_forever, daemon=True).start()

# ---------------------------------------------------------------- monde et commandes

LISTES = {k: f"liste-{k}" for k in ("not_ready", "standby", "wip", "waiting", "review", "finished", "blocked", "archived",
                                    "canceled")}
LISTE_DE = {v: k for k, v in LISTES.items()}


def monde(m=None):
    p = RACINE / "monde.json"
    if m is not None:
        tmp = p.with_suffix(".tmpb")
        tmp.write_text(json.dumps(m))
        os.replace(tmp, p)
        return m
    return json.loads(p.read_text())


def modifier(f):
    with open(RACINE / "monde.json.lock", "w") as v:
        fcntl.flock(v, fcntl.LOCK_EX)
        m = monde()
        f(m)
        monde(m)


class Lot:
    """Un scénario : base, ETAT/ du veilleur, worktree du veilleur et monde neufs, horloge fictive."""

    def __init__(self, nom, version="M1.2.0", cartes=(1, 2), perimetre=True):
        self.nom, self.v = nom, version
        self.d = RACINE / nom.replace(" ", "-")
        if self.d.exists():
            raise RuntimeError(f"deux scénarios portent le nom de lot « {nom} » : ils partageraient leur état")
        LOTS.append(self)
        for x in ("base", "etat", "wt/ios/outils", "wt/commun/scenarios", "tmp", "home", "slots", "usb", "lot"):
            (self.d / x).mkdir(parents=True, exist_ok=True)
        self.etat_ipad = self.d / "etat"
        (self.etat_ipad / "series").mkdir(exist_ok=True)
        (self.etat_ipad / "journaux").mkdir(exist_ok=True)
        (self.etat_ipad / "xcode-cloud").mkdir(exist_ok=True)
        (self.etat_ipad / "file.json").write_text("[]")
        (self.etat_ipad / "etat.json").write_text("{}")
        (self.etat_ipad / "journaux" / "veilleur.log").write_text("2027-01-04 08:00:00 session : faite\n")
        for n in ("demarrage", "alerte-reglage", "rotation"):
            (self.d / "wt/commun/scenarios" / f"{n}.json").write_text("{}")
        p = self.d / "wt/ios/outils/file_ipad.py"
        p.write_text(f"#!{sys.executable} -I\n" + FAUX_IPAD_FILE.replace("@MONDE@", str(RACINE / "monde.json")))
        (self.d / "asc.env").write_text("ASC_KEY_ID=x\n")
        (self.d / "config.json").write_text(json.dumps({
            "humain": {"nom": "Camille", "slack_id": "U0000000000"},
            "agents": {"dev": {"id": "dev", "nom": "Dev"}, "relecteur": {"id": "relecteur", "nom": "Relecteur"},
                       "relais": {"id": "mainteneur", "nom": "Mainteneur"}},
            "depot": {"github": "mon-org/app-mobile", "workflow": "mobile.yml",
                      "etapes_gate": {"sonar": "Quality Gate (bloquant)"}},
            "trello": {"tableau": "tableau-test", "listes": LISTES,
                       "etiquettes_gravite": {g: f"gravite-{g}" for g in ("critique", "important", "normal", "faible",
                                                                          "cosmetique")}},
            "slack_archives": "https://mon-espace.slack.com/archives",
            "series_defaut": ["D"], "parcours_defaut": ["demarrage"], "periode_xcode_cloud_debut": "2027-01-01",
            "runners": ["runner-mobile-2", "runner-mobile-1"], "disque_min_gio": 0,
            "fichiers_version": [
                {"chemin": "ios/project.yml", "motif": "MARKETING_VERSION: \"(?P<v>[^\"]+)\""},
                {"chemin": "commun/coeur/Cargo.toml", "motif": "^version = \"(?P<v>[^\"]+)\"", "cargo_lock": "commun/Cargo.lock"},
                {"chemin": "android/app/build.gradle.kts", "motif": "versionName = \"(?P<v>[^\"]+)\""},
                {"chemin": "CHANGELOG.md", "type": "changelog", "facultatif": True}]}))
        self.t = T0
        rel = "release/" + version[1:]
        self.rel = rel
        noms = {1: "iOS", 2: "Commun", 3: "Android"}
        monde({"refs": {"develop": "d" * 40, "master": "a" * 40}, "prs": {}, "runs": [],
               "cartes": [{"id": f"k{n}", "name": f"[{version}-{noms.get(n, 'iOS')}] {n}. carte {n}",
                           "idList": LISTES["not_ready"], "shortUrl": f"https://t/k{n}"} for n in cartes]
               + [{"id": "web1", "name": "[V1.0.0-Back] 1. carte web", "idList": LISTES["wip"]}],
               "juge_ci": FAUX_CI_MOBILE.replace("@MONDE@", str(RACINE / "monde.json")),
               "runners": [{"name": "runner-mobile-1", "status": "online"}, {"name": "runner-mobile-2", "status": "online"}],
               "services": {"ipad-veilleur.service": "active"},
               "fichiers": {"ios/project.yml": 'settings:\n    MARKETING_VERSION: "0.1.0"\n',
                            "commun/coeur/Cargo.toml": '[package]\nname = "coeur"\nversion = "0.1.0"\n',
                            "commun/Cargo.lock": '[[package]]\nname = "coeur"\nversion = "0.1.0"\n\n[[package]]\nname = "serde"\nversion = "0.1.0"\nsource = "registry"\n',
                            "android/app/build.gradle.kts": '        versionName = "0.1.0"\n'},
               "compare": {"develop...cccccccccccccccccccccccccccccccccccccccc": {"status": "ahead"}}})
        self.essai = False

    # ------------------------------------------------------------ horloge et lancement
    def avancer(self, minutes):
        self.t += dt.timedelta(minutes=minutes)

    def iso(self, t=None):
        return (t or self.t).isoformat(timespec="seconds")

    def env(self, extra=None):
        e = {"PATH": f"{BIN}:/usr/bin:/bin", "HOME": str(self.d / "home"), "TMPDIR": str(self.d / "tmp"),
             "MONDE": str(RACINE / "monde.json"), "LANG": "C.UTF-8",
             "CYCLE_MOBILE_BASE": str(self.d / "base"), "CYCLE_MOBILE_CONFIG": str(self.d / "config.json"),
             "OPENCLAW_BIN": str(BIN / "openclaw"), "CYCLE_MOBILE_GH": str(BIN / "gh"), "CYCLE_MOBILE_GIT": str(BIN / "git"),
             "CYCLE_MOBILE_SYSTEMCTL": str(BIN / "systemctl"), "CYCLE_MOBILE_JOURNALCTL": str(BIN / "journalctl"),
             "CYCLE_MOBILE_SYSTEMD_RUN": str(BIN / "systemd-run"), "CYCLE_MOBILE_PYTHON": sys.executable,
             "CYCLE_MOBILE_TRELLO_API": f"http://127.0.0.1:{SERVEUR.server_port}/1", "TRELLO_API_KEY": "k",
             "TRELLO_TOKEN": "t", "CYCLE_MOBILE_OPENCLAW_CONFIG": str(self.d / "openclaw.json"),
             "CYCLE_MOBILE_ETAT_IPAD": str(self.etat_ipad), "CYCLE_MOBILE_VEILLEUR_WT": str(self.d / "wt"),
             "CYCLE_MOBILE_SLOTS": str(self.d / "slots"), "CYCLE_MOBILE_IPAD_VERROU": str(self.d / "slots/ipad.lock"),
             "CYCLE_MOBILE_ASC_ENV": str(self.d / "asc.env"), "CYCLE_MOBILE_SYSFS_USB": str(self.d / "usb"),
             "CYCLE_MOBILE_SANS_ATTENTE": "1", "CYCLE_MOBILE_INTERVALLE_GH_MIN": "0",
             "CYCLE_MOBILE_MAINTENANT": self.iso()}
        e.update(extra or {})
        return e

    def lancer(self, *args, par=None, attendu=0, extra=None):
        cmd = [sys.executable, "-I", str(OUTIL)] + (["--essai"] if self.essai else []) \
            + (["--par", par] if par else []) + [str(x) for x in args]
        r = subprocess.run(cmd, capture_output=True, text=True, env=self.env(extra), cwd="/", timeout=180)
        sortie = r.stdout + r.stderr
        if VERBEUX:
            print("    $ " + " ".join(cmd[3:]) + f" -> {r.returncode}\n      " + sortie.strip().replace("\n", "\n      ")[:1500])
        if attendu is not None and r.returncode != attendu:
            ECHECS.append(f"[{self.nom}] {' '.join(map(str, args))} : code {r.returncode} au lieu de {attendu}\n{sortie[-2500:]}")
        return sortie

    def veille(self, extra=None):
        return self.lancer("veille", attendu=0, extra=extra)

    # ------------------------------------------------------------ lectures
    def etat(self):
        return json.loads((self.d / "base/cycles" / self.v / "etat.json").read_text())

    def journal(self):
        p = self.d / "base/cycles" / self.v / "journal.log"
        return p.read_text() if p.exists() else ""

    def etape(self):
        e = self.etat()
        return e["etape"], e["tour"]

    def historique(self):
        """Transitions (de, vers) réellement faites par cycle-mobile, relevées dans etat.json (historique)."""
        p = self.d / "base/cycles" / self.v / "etat.json"
        try:
            return {(h["de"], h["vers"]) for h in json.loads(p.read_text()).get("historique") or []}
        except (OSError, ValueError):
            return set()

    def noter_transition(self, avant, apres):
        """La transition doit figurer dans l'historique de l'état du lot ;
        l'ensemble couvert (TRANSITIONS) est relevé dans les historiques de tous les lots à la fin (relever_transitions)."""
        verifier((avant, apres) in self.historique(), f"transition {avant} -> {apres} présente dans l'historique", self)

    def modifier_etat(self, f):
        p = self.d / "base/cycles" / self.v / "etat.json"
        e = json.loads(p.read_text())
        f(e)
        p.write_text(json.dumps(e))

    # ------------------------------------------------------------ fabrication du monde
    def pr(self, num, branche, sha, fichiers=None, labels=("ci-en-pause",), draft=True, base=None):
        def f(m):
            m["prs"][str(num)] = {"num": num, "branche": branche, "base": base or self.rel, "sha": sha,
                                  "labels": list(labels), "draft": draft,
                                  "fichiers": fichiers or ["ios/App/Sources/Vue.swift"]}
            m["refs"][branche] = sha
        modifier(f)

    def juge(self, num, rc, texte=None):
        modifier(lambda m: m.setdefault("juge", {}).__setitem__(str(num), {
            "rc": rc, "texte": texte or (f"PR {num}, tête x : quality, android et sonar verts au run 7, Xcode Cloud vert"
                                         if rc == 0 else f"::error::PR {num} : run 7 : quality failure")}))

    def run(self, rid, sha, event="pull_request", status="completed", conclusions=None, cree=None):
        conclusions = conclusions or {"quality": "success", "android": "success", "sonar": "success"}
        jobs = [{"name": n, "status": "completed" if status == "completed" else "in_progress", "conclusion": c,
                 "steps": [{"name": "Quality Gate (bloquant)", "conclusion": c}] if n == "sonar" else []}
                for n, c in conclusions.items()]
        r = {"id": rid, "head_sha": sha, "event": event, "status": status,
             "conclusion": "success" if all(c == "success" for c in conclusions.values()) else "failure",
             "created_at": (cree or self.iso()).replace("+00:00", "Z"), "head_branch": self.rel, "jobs": jobs}
        modifier(lambda m: m.setdefault("runs", []).append(r))

    def installer(self, sha, t=None):
        e = json.loads((self.etat_ipad / "etat.json").read_text() or "{}")
        e.setdefault("applis", {})["essai"] = {"commit": sha, "installee": self.iso(t)}
        (self.etat_ipad / "etat.json").write_text(json.dumps(e))

    def banc(self, sha, vert=True, series=("D",), t=None):
        t = t or self.t
        d = self.etat_ipad / "series" / f"banc-{t.astimezone(dt.timezone.utc).strftime('%Y%m%d-%H%M%S')}"
        d.mkdir()
        (d / "banc-verdict.json").write_text(json.dumps({"schema": "banc-verdict/1", "commit": sha, "vert": vert,
                                                         "series_jouees": list(series), "genere": self.iso(t)}))
        (self.etat_ipad / "file.json").write_text("[]")

    def parcours(self, noms, verdict="vert", t=None, commit=None):
        t = t or self.t
        d = self.etat_ipad / "series" / f"parcours-{t.astimezone(dt.timezone.utc).strftime('%Y%m%d-%H%M%S')}"
        d.mkdir()
        v = {"schema": "parcours-verdict/1", "vert": verdict == "vert",
             "parcours": [{"nom": n, "verdict": verdict} for n in noms]}
        if commit:
            v["commit"] = commit
        (d / "parcours-verdict.json").write_text(json.dumps(v))

    def reveils(self, agent=None):
        return [r for r in monde().get("reveils", []) if agent is None or r["sessionKey"].startswith(f"agent:{agent}:")]


def verifier(cond, texte, lot=None):
    if VERBEUX or not cond:
        print(("  ok   " if cond else "  ÉCHEC ") + texte)
    if not cond:
        ECHECS.append(f"[{lot.nom if lot else '?'}] {texte}")


def rapport(lot, nom, verdict="VERDICT: À MERGER"):
    p = lot.d / "lot" / nom
    p.write_text(f"# Rapport\n\nN1 …\n\n{verdict}\n")
    return p


def fichier(lot, nom, texte="contenu\n"):
    p = lot.d / "lot" / nom
    p.write_text(texte)
    return p


# ---------------------------------------------------------------- étapes réutilisées par plusieurs scénarios

def debut(lot, attendu=0):
    return lot.lancer("debut", lot.v, "--session-key", CLE, "--dossier-lot", lot.d / "lot", par="dev", attendu=attendu)


def jusqua_revue(lot, prs=((11, "feat/M120-lot-ios", "1" * 40),), fichiers=None):
    """debut -> dev -> passe -> ci-pr -> revue ; PR prêtes et jugées vertes."""
    debut(lot)
    for num, br, sha in prs:
        lot.pr(num, br, sha, fichiers=fichiers)
    lot.avancer(60)
    lot.lancer("passe", lot.v, "--vers", "relecteur", "--message", "bilan", par="dev")
    lot.noter_transition("dev", "ci-pr")
    for num, br, sha in prs:
        lot.juge(num, 0)
    lot.avancer(5)
    lot.veille()


def verdict_merger(lot, n=1, attendu=0, extra=()):
    return lot.lancer("verdict", lot.v, "--merger", "--rapport", rapport(lot, f"rapport-{n}.md"), *extra,
                      par="relecteur", attendu=attendu)


def banc_vert_sur(lot, sha, noms=("demarrage",)):
    """Le veilleur installe la tête, joue D et les parcours : verdicts rangés."""
    lot.avancer(10)
    lot.installer(sha)
    lot.veille()  # le relais voit l'installation, met banc et parcours en file
    lot.avancer(10)
    lot.banc(sha)
    lot.parcours(list(noms))
    lot.avancer(1)
    lot.veille()


# ---------------------------------------------------------------- scénarios

SCENARIOS = []


def scenario(f):
    SCENARIOS.append(f)
    return f


@scenario
def s_version_web_refusee():
    """version web (1.0.0) refusée par cycle-mobile"""
    lot = Lot("version-web")
    s = lot.lancer("debut", "1.0.0", "--session-key", CLE, par="dev", attendu=2)
    verifier("cycle-lot" in s and not (lot.d / "base/cycles/1.0.0").exists(), "1.0.0 renvoyée à cycle-lot, aucun dossier créé", lot)
    s = lot.lancer("etat", "1.2.0", attendu=2)
    verifier("M<x.y.z>" in s, "version sans M refusée avec l'exemple", lot)


@scenario
def s_prevol():
    """refus de pré-vol (gh, veilleur, runners, autre lot) puis avertissement seul"""
    lot = Lot("prevol")
    modifier(lambda m: m.update(gh_auth=False, runners=[{"name": "runner-mobile-1", "status": "offline"}],
                                services={"ipad-veilleur.service": "inactive"}))
    s = debut(lot, attendu=2)
    verifier("pré-vol rouge" in s and "gh n'est pas authentifié" in s and "ipad-veilleur.service n'est pas actif" in s
             and "aucun runner mobile en ligne" in s, "pré-vol rouge : la liste des bloquants", lot)
    verifier(not (lot.d / "base/cycles/M1.2.0/etat.json").exists(), "aucun état créé sur un pré-vol rouge", lot)
    verifier(not [x for x in monde()["appels"] if x["ecriture"]], "aucune écriture GitHub au pré-vol rouge", lot)
    modifier(lambda m: m.update(gh_auth=True, runners=[{"name": "runner-mobile-1", "status": "online"}],
                                services={"ipad-veilleur.service": "active"}))
    (lot.d / "config.json").write_text(json.dumps({**json.loads((lot.d / "config.json").read_text()),
                                                   "periode_xcode_cloud_debut": None}))
    s = debut(lot)
    verifier("AVERTISSEMENT" in s and "runners mobiles en ligne : runner-mobile-1 seulement" in s
             and "période Xcode Cloud inconnue" in s, "avertissements affichés, lot créé", lot)
    e = lot.etat()
    verifier(e["etape"] == "dev" and e["prefixe"] == "m120" and e["release"] == "release/1.2.0",
             "état dev, préfixe m120 en minuscules, release/1.2.0", lot)
    verifier(monde()["refs"].get("release/1.2.0") == "d" * 40, "release tirée de develop par l'API", lot)
    verifier(all(c["idList"] == LISTES["wip"] for c in monde()["cartes"] if c["id"].startswith("k"))
             and next(c for c in monde()["cartes"] if c["id"] == "web1")["idList"] == LISTES["wip"],
             "cartes [M1.2.0-…] en WIP, carte web intacte", lot)
    lot.noter_transition(None, "dev")
    lot2 = Lot("prevol-autre", version="M1.3.0")
    lot2.d = lot.d  # même base : un autre lot mobile en cours
    lot2.etat_ipad = lot.etat_ipad
    s = lot2.lancer("debut", "M1.3.0", "--session-key", CLE, par="dev", attendu=2)
    verifier("un autre lot mobile est en cours : M1.2.0" in s, "un seul lot mobile à la fois", lot)
    lot.lancer("arret", lot.v, "--motif", "autre", "--message", "lot remplacé", par="dev")
    s = lot.lancer("reprise", lot.v, "--etape", "abandonne", "--decision", "court", par="dev", attendu=2)
    verifier("texte de Camille" in s, "abandon sans décision écrite refusé", lot)
    lot.lancer("reprise", lot.v, "--etape", "abandonne", "--decision", "Camille : on abandonne M1.2.0 (fil 1.2)", par="dev")
    lot.noter_transition("arret", "abandonne")
    s = lot2.lancer("debut", "M1.3.0", "--session-key", CLE, par="dev")
    verifier("Cycle du lot M1.3.0 créé" in s, "lot abandonné : un autre lot mobile démarre", lot)


@scenario
def s_cycle_complet():
    """cycle complet vert de debut à livre, livraison automatique complète"""
    lot = Lot("complet")
    jusqua_revue(lot)
    e = lot.etat()
    verifier(e["etape"] == "revue" and e["tour"] == "relecteur", "CI verte : revue ouverte, main à Relecteur", lot)
    lot.noter_transition("ci-pr", "revue")
    verifier(any(r["sessionKey"].startswith("agent:relecteur:") for r in lot.reveils()), "Relecteur réveillée pour la revue", lot)
    ev = monde().get("evenements", [])
    verifier({"pr": 11, "type": "ready_for_review"} in ev, "passe : PR rendue prête (ready_for_review)", lot)
    verifier(not any(a["args"][:2] in (["pr", "close"], ["pr", "reopen"]) for a in monde()["appels"]),
             "jamais de close/reopen", lot)
    verifier("ci-en-pause" not in monde()["prs"]["11"]["labels"], "ci-en-pause retirée par l'API des étiquettes", lot)
    verifier(e["banc"]["prs"]["11"]["exige"] and e["banc"]["prs"]["11"]["etat"] == "attente-installation",
             "banc ouvert en parallèle : branche suivie demandée", lot)
    verifier(json.loads((lot.etat_ipad / "reglages.json").read_text())["branche_suivie"] == "feat/M120-lot-ios",
             "file_ipad.py suivre <branche de la PR>", lot)
    verifier(LISTE_DE[next(c for c in monde()["cartes"] if c["id"] == "k1")["idList"]] == "review",
             "Trello : cartes en Under review au début de la revue", lot)
    banc_vert_sur(lot, "1" * 40)
    verifier(lot.etat()["banc"]["prs"]["11"]["etat"] == "vert", "banc vert sur la tête ", lot)
    verifier(["banc", "D"] in monde()["file_ipad"] and ["parcours", "demarrage"] in monde()["file_ipad"],
             "séries et parcours mis en file après l'installation de la tête, par file_ipad.py du veilleur", lot)
    verdict_merger(lot)
    e = lot.etat()
    verifier(e["etape"] == "ci-release" and e["prs_lot"][0]["merge"], "verdict --merger : merge gardé, ci-release", lot)
    lot.noter_transition("revue", "ci-release")
    m = monde()
    verifier(m["merges"][0] == {"pr": 11, "methode": "--squash", "sha": "1" * 40}, "squash --match-head-commit sur la tête revue", lot)
    verifier(any("MARKETING_VERSION: \"1.2.0\"" in b for b in m.get("blobs", []))
             and any('name = "coeur"\nversion = "1.2.0"' in b and 'name = "serde"\nversion = "0.1.0"' in b for b in m["blobs"])
             and any('versionName = "1.2.0"' in b for b in m["blobs"]),
             "commit de release : project.yml, Cargo.toml + Cargo.lock (crate du lot seule), versionName", lot)
    verifier(LISTE_DE[next(c for c in m["cartes"] if c["id"] == "k1")["idList"]] == "finished", "cartes en Finished au merge", lot)
    rel = m["refs"]["release/1.2.0"]
    verifier(rel.startswith("r"), "release avancée au commit de release", lot)
    verifier(e["veilleur"]["avance"]["etat"] == "a-faire", "avance du worktree du veilleur demandée", lot)
    lot.avancer(5)
    lot.veille()
    verifier(lot.etat()["veilleur"]["avance"]["etat"] == "redemarre" and monde()["wt_head"] == rel,
             "worktree du veilleur avancé (checkout --detach), veilleur redémarré", lot)
    lot.run(500, rel, event="push")
    lot.avancer(5)
    lot.veille()
    e = lot.etat()
    verifier(e["veilleur"]["avance"]["etat"] == "faite", "veilleur actif après l'avance", lot)
    # la tête de release a une autre empreinte que la PR : banc de release exigé
    verifier(e["etape"] == "banc-release", f"CI de la release verte : banc de release exigé (étape {e['etape']})", lot)
    lot.noter_transition("ci-release", "banc-release")
    m = monde()
    verifier(sorted((p["base"], p["branche"]) for p in m["prs"].values() if p["num"] >= 100)
             == [("develop", "release/1.2.0"), ("master", "release/1.2.0")], "PR de livraison ouvertes d'abord (master, develop)", lot)
    banc_vert_sur(lot, rel)
    e = lot.etat()
    verifier(e["etape"] == "ci-livraison", f"banc de release vert : ci-livraison ({e['etape']})", lot)
    lot.noter_transition("banc-release", "ci-livraison")
    pm = next(p for p in monde()["prs"].values() if p["num"] >= 100 and p["base"] == "master")
    pd = next(p for p in monde()["prs"].values() if p["num"] >= 100 and p["base"] == "develop")
    modifier(lambda m: m["compare"].update({f"master...{lot.rel}": {"status": "ahead", "ahead_by": 2, "total_commits": 2,
                                                                     "commits": [{"sha": "m" + "1" * 39}, {"sha": rel}]}}))
    lot.juge(pm["num"], 0)
    lot.avancer(5)
    lot.veille()
    m = monde()
    verifier(any(x["pr"] == pm["num"] and x["methode"] == "--merge" for x in m["merges"]), "PR vers master mergée par le relais", lot)
    lot.avancer(5)
    lot.veille()
    verifier(any("projet=release" in x for x in monde().get("dispatchs", [[]])[0]), "dispatch mobile.yml projet=release pour develop", lot)
    modifier(lambda m: m["compare"].update({f"develop...{lot.rel}": {"status": "ahead", "ahead_by": 2, "total_commits": 2,
                                                                      "commits": [{"sha": "m" + "1" * 39}, {"sha": rel}]}}))
    lot.juge(pd["num"], 0)
    lot.avancer(5)
    lot.veille()
    e = lot.etat()
    verifier(e["etape"] == "installation-validation", f"les deux PR mergées : installation-validation ({e['etape']})", lot)
    lot.noter_transition("ci-livraison", "installation-validation")
    verifier("compilation de" in lot.journal() or lot.etat()["etape"] == "installation-validation", "livraison : installation sur l'iPad ouverte", lot)
    lot.avancer(5)
    lot.veille()
    sr = monde().get("systemd_run", [])
    master = monde()["refs"]["master"]
    verifier(sr and "lancer --branche master --sha " + master in " ".join(sr[0]), "compiler_ipa.py lancer --branche master --sha <tête>", lot)
    (lot.etat_ipad / "xcode-cloud" / "201").mkdir()
    (lot.etat_ipad / "xcode-cloud" / "201" / "construction.json").write_text(json.dumps({"commit": master, "build": 201}))
    lot.avancer(50)
    lot.veille()
    verifier(any(x[:2] == ["installer", "master"] for x in monde()["file_ipad"]), "file_ipad.py installer master", lot)
    lot.avancer(10)
    lot.installer(master)
    lot.veille()
    e = lot.etat()
    verifier(e["etape"] == "liste-validation" and e["tour"] == "dev", "installée : liste-validation à Dev", lot)
    lot.noter_transition("installation-validation", "liste-validation")
    lot.lancer("passe", lot.v, "--vers", "relecteur", "--etape", "validation-ipad", "--fichier", fichier(lot, "liste.md"),
               "--parcours", "alerte-reglage,demarrage", par="dev")
    e = lot.etat()
    verifier(e["etape"] == "validation-ipad" and e["tour"] == "veille", "parcours en file, attente des verdicts", lot)
    lot.noter_transition("liste-validation", "validation-ipad")
    s = lot.lancer("validation", lot.v, "--ok", "--rapport", fichier(lot, "val.md"), par="relecteur", attendu=2)
    verifier("pas encore joués" in s, "validation refusée avant les verdicts", lot)
    lot.avancer(30)
    lot.parcours(["alerte-reglage", "demarrage"])
    lot.avancer(1)
    lot.veille()
    e = lot.etat()
    verifier(e["tour"] == "relecteur" and e["validation"]["etat"] == "vert", "verdicts rattachés à master : Relecteur réveillée", lot)
    lot.lancer("validation", lot.v, "--ok", "--rapport", fichier(lot, "val.md"), par="relecteur")
    verifier(lot.etat()["etape"] == "livre", "validation --ok : livre", lot)
    lot.noter_transition("validation-ipad", "livre")
    verifier(len([x for x in monde().get("trello_ecritures", []) if x[0] == "POST" and "comments" in x[1]]) == 2,
             "commentaire Trello sur chaque carte", lot)


@scenario
def s_ci_rouge_code():
    """CI rouge sur du code -> correction (::error:: du juge) ; contre-relecture non exigée après un rouge de CI"""
    lot = Lot("ci-rouge")
    debut(lot)
    lot.pr(11, "feat/M120-lot-ios", "1" * 40)
    lot.lancer("passe", lot.v, "--vers", "relecteur", par="dev")
    lot.juge(11, 1, "::error::PR 11, tête 1111 : run 7 : quality failure")
    lot.run(7, "1" * 40, conclusions={"quality": "failure", "android": "success", "sonar": "skipped"})
    modifier(lambda m: m.setdefault("logs", {}).__setitem__("7", "error[E0308]: mismatched types"))
    lot.avancer(5)
    lot.veille()
    e = lot.etat()
    verifier(e["etape"] == "correction" and "quality failure" in e["historique"][-1]["message"], "rouge de code : correction", lot)
    lot.noter_transition("ci-pr", "correction")
    verifier(not monde().get("relances"), "pas de relance d'un rouge de code", lot)
    verifier(lot.reveils("dev"), "Dev réveillé", lot)
    lot.pr(11, "feat/M120-lot-ios", "2" * 40, labels=(), draft=False)
    lot.lancer("passe", lot.v, "--vers", "relecteur", par="dev")
    verifier(lot.etat()["etape"] == "ci-pr", "correction d'un rouge de CI : passe sans contre-relecture", lot)
    lot.noter_transition("correction", "ci-pr")


@scenario
def s_ci_rouge_non_code():
    """rouge sans rapport avec le code -> une seule relance ciblée par run"""
    lot = Lot("non-code")
    debut(lot)
    lot.pr(11, "feat/M120-lot-ios", "1" * 40)
    lot.lancer("passe", lot.v, "--vers", "relecteur", par="dev")
    lot.juge(11, 1)
    lot.run(8, "1" * 40, conclusions={"quality": "failure", "android": "success", "sonar": "skipped"})
    modifier(lambda m: m.setdefault("logs", {}).__setitem__("8", "##[error] CI non lancée : verrou CI tenu"))
    lot.avancer(5)
    lot.veille()
    verifier(lot.etat()["etape"] == "ci-pr" and monde().get("relances") == [{"run": "8", "failed": True}],
             "relance unique des jobs rouges, on reste en ci-pr", lot)
    lot.avancer(5)
    lot.veille()
    verifier(len(monde()["relances"]) == 1 and lot.etat()["etape"] == "correction",
             "même run encore rouge : pas de 2e relance, correction", lot)


@scenario
def s_relance_ciblee_et_plafond():
    """aucun run n'a joué la tête : une bascule brouillon -> prête, puis avis au plafond, arrêt au double"""
    lot = Lot("relance-ciblee")
    debut(lot)
    lot.pr(11, "feat/M120-lot-ios", "1" * 40, draft=False, labels=())
    lot.lancer("passe", lot.v, "--vers", "relecteur", par="dev")
    lot.avancer(11)
    lot.veille()
    ev = [x for x in monde().get("evenements", []) if x["pr"] == 11]
    verifier(ev == [{"pr": 11, "type": "converted_to_draft"}, {"pr": 11, "type": "ready_for_review"}],
             "relance ciblée unique : brouillon puis prête (jamais reopen)", lot)
    lot.avancer(10)
    lot.veille()
    verifier(len([x for x in monde()["evenements"] if x["pr"] == 11]) == 2, "pas de seconde bascule sur la même tête", lot)
    lot.avancer(200)
    lot.veille()
    verifier(any("J'attends encore" in x for x in monde().get("avis", [])), "avis au plafond (3 h)", lot)
    lot.avancer(200)
    lot.veille()
    verifier(lot.etat()["etape"] == "arret", "arrêt au double du plafond (étape non iPad)", lot)
    lot.noter_transition("ci-pr", "arret")
    lot.lancer("reprise", lot.v, "--decision", "runner relancé", par="dev")
    verifier(lot.etat()["etape"] == "ci-pr", "reprise : retour à l'étape d'arrêt", lot)
    lot.noter_transition("arret", "ci-pr")


@scenario
def s_conflit_apres_merge():
    """conflit après merge : la 2e PR devient CONFLICTING -> correction (conflit)"""
    lot = Lot("conflit")
    jusqua_revue(lot, prs=((11, "feat/M120-lot-ios", "1" * 40), (12, "feat/M120-lot-commun", "3" * 40)))
    modifier(lambda m: m.update(conflit_apres_merge=[12]))
    for n in (11, 12):
        lot.modifier_etat(lambda e, n=n: e["banc"]["prs"][str(n)].update(etat="vert"))
    verdict_merger(lot)
    e = lot.etat()
    verifier(e["etape"] == "correction" and "conflit" in e["historique"][-1]["message"]
             and e["correction_motif"] == "conflit", "après le merge de #11, #12 en conflit : correction", lot)
    verifier([x["pr"] for x in monde()["merges"]] == [11], "seule #11 mergée", lot)


@scenario
def s_banc_rouge_pendant_revue():
    """banc rouge pendant la revue -> correction, la revue est caduque"""
    lot = Lot("banc-rouge")
    jusqua_revue(lot)
    lot.avancer(10)
    lot.installer("1" * 40)
    lot.veille()
    lot.avancer(10)
    lot.banc("1" * 40, vert=False)
    lot.veille()
    e = lot.etat()
    verifier(e["etape"] == "correction" and e["correction_motif"] == "banc", "banc rouge : correction même si la revue court", lot)
    lot.noter_transition("revue", "correction")
    s = verdict_merger(lot, attendu=2)
    verifier("correction" in s, "le verdict de Relecteur est refusé (étape changée)", lot)


@scenario
def s_banc_absent_trois_jours():
    """banc absent 3 jours : jamais d'arrêt, avis à l'ouverture, rappels à 48 h"""
    lot = Lot("banc-absent")
    jusqua_revue(lot)
    verdict_merger(lot)
    e = lot.etat()
    verifier(e["etape"] == "attente-banc", "verdict avant banc vert : attente-banc", lot)
    lot.noter_transition("revue", "attente-banc")
    avis0 = len(monde().get("avis", []))
    for h in range(0, 74, 2):
        lot.avancer(120)
        lot.veille()
    e = lot.etat()
    avis = [x for x in monde().get("avis", [])[avis0:] if "iPad" in x]
    verifier(e["etape"] == "attente-banc", "3 jours sans iPad : pas d'arrêt", lot)
    verifier(sum("rappel n°" in x for x in avis) == 1 and len(avis) == 2,
             f"avis à l'ouverture puis un rappel à 48 h ({len(avis)} avis iPad)", lot)
    verifier(not [r for r in lot.reveils() if r["sessionKey"].startswith("agent:dev")], "aucun réveil de Dev", lot)


@scenario
def s_merger_avant_banc():
    """verdict --merger avant banc vert -> merge au banc vert sur la tête épinglée ; refus si la tête a bougé"""
    lot = Lot("merger-avant-banc")
    jusqua_revue(lot)
    verdict_merger(lot)
    verifier(lot.etat()["etape"] == "attente-banc" and not monde().get("merges"), "verdict enregistré, pas de merge", lot)
    jug0 = len(monde().get("jugements", []))
    banc_vert_sur(lot, "1" * 40)
    e = lot.etat()
    verifier(e["etape"] == "ci-release" and monde()["merges"][0]["sha"] == "1" * 40,
             "banc vert : merge mécanique sur la même tête", lot)
    lot.noter_transition("attente-banc", "ci-release")
    verifier(len(monde()["jugements"]) > jug0, "juge rejoué juste avant le merge", lot)
    lot2 = Lot("tete-bougee")
    jusqua_revue(lot2)
    verdict_merger(lot2)
    lot2.pr(11, "feat/M120-lot-ios", "9" * 40, labels=(), draft=False)
    lot2.avancer(5)
    lot2.veille()
    e = lot2.etat()
    verifier(e["etape"] == "ci-pr" and not monde().get("merges") and e["verdict_merge"] is None,
             "tête bougée : pas de merge, verdict caduc, CI rejugée", lot2)
    lot2.noter_transition("attente-banc", "ci-pr")
    lot3 = Lot("tete-bougee-verdict")
    jusqua_revue(lot3)
    lot3.pr(11, "feat/M120-lot-ios", "8" * 40, labels=(), draft=False)
    s = verdict_merger(lot3, attendu=2)
    verifier("a bougé" in s and lot3.etat()["etape"] == "revue", "verdict --merger refusé si la tête a bougé pendant la revue", lot3)


@scenario
def s_hors_perimetre():
    """PR hors périmètre (docs, outillage) : pas de banc, merge immédiat"""
    lot = Lot("hors-perimetre")
    jusqua_revue(lot, fichiers=["docs/ci/PIPELINE.md", "ios/outils/le veilleur"])
    e = lot.etat()
    verifier(e["banc"]["prs"]["11"]["etat"] == "hors-perimetre" and not monde().get("file_ipad"),
             "hors périmètre : aucun banc, rien en file iPad", lot)
    verdict_merger(lot)
    verifier(lot.etat()["etape"] == "ci-release", "merge immédiat", lot)


@scenario
def s_derogation():
    """dérogation de banc écrite de l'humain : le merge ne l'attend plus"""
    lot = Lot("derogation")
    jusqua_revue(lot)
    s = lot.lancer("derogation-banc", lot.v, "--pr", "11", "--motif", "court", "--source", "", par="dev", attendu=2)
    verifier("décision écrite" in s, "dérogation sans motif ni source refusée", lot)
    lot.lancer("derogation-banc", lot.v, "--pr", "11", "--motif", "ne bloque rien en attente de l'iPad",
               "--source", "1700000000.000100", par="dev")
    e = lot.etat()
    verifier(e["banc"]["prs"]["11"]["etat"] == "derogation" and "DÉROGATION DE BANC #11" in lot.journal(),
             "dérogation notée dans l'état et au journal", lot)
    verdict_merger(lot)
    verifier(lot.etat()["etape"] == "ci-release", "merge sans banc", lot)


@scenario
def s_revue2_non_bloquants():
    """tout se corrige ; revue 2 avec non bloquants -> cartes"""
    lot = Lot("revue2")
    jusqua_revue(lot)
    s = lot.lancer("verdict", lot.v, "--merger", "--non-bloquants", "1", "--rapport", rapport(lot, "r1.md"), par="relecteur", attendu=2)
    verifier("revue 1" in s, "revue 1 : --merger avec un non bloquant refusé", lot)
    s = lot.lancer("verdict", lot.v, "--a-reprendre", "--bloquants", "0", "--non-bloquants", "1", "--rapport",
                   fichier(lot, "sans-verdict.md", "rapport coupé"), "--cartes-ko", "1,2", par="relecteur", attendu=2)
    verifier("revue avortée" in s, "rapport sans ligne VERDICT refusé (revue avortée)", lot)
    lot.lancer("verdict", lot.v, "--a-reprendre", "--bloquants", "0", "--non-bloquants", "1", "--rapport",
               rapport(lot, "r1.md", "VERDICT: À REPRENDRE (0 bloquants, 1 non bloquant)"), "--cartes-ko", "1,2", par="relecteur")
    verifier(lot.etat()["etape"] == "correction" and lot.etat()["aller_retours"] == 1, "revue 1 : À REPRENDRE", lot)
    s = lot.lancer("passe", lot.v, "--vers", "relecteur", "--contre-relecture", fichier(lot, "cr.md"), par="dev", attendu=2)
    verifier("aucune PR du lot n'a bougé" in s, "têtes inchangées depuis la revue : passe refusée", lot)
    lot.pr(11, "feat/M120-lot-ios", "4" * 40, labels=(), draft=False)
    s = lot.lancer("passe", lot.v, "--vers", "relecteur", par="dev", attendu=2)
    verifier("--contre-relecture" in s, "correction de revue : contre-relecture exigée", lot)
    lot.lancer("passe", lot.v, "--vers", "relecteur", "--contre-relecture", fichier(lot, "cr.md"), par="dev")
    lot.juge(11, 0)
    lot.avancer(5)
    lot.veille()
    verifier(lot.etat()["etape"] == "revue", "retour en revue", lot)
    s = lot.lancer("verdict", lot.v, "--a-reprendre", "--bloquants", "0", "--non-bloquants", "2", "--rapport",
                   rapport(lot, "r2.md"), "--cartes-ko", "1", par="relecteur", attendu=2)
    verifier("dès la revue 2" in s, "revue 2 sans bloquant : À REPRENDRE refusé", lot)
    s = verdict_merger(lot, 2, attendu=2, extra=("--non-bloquants", "2"))
    verifier("2 point(s) non bloquant(s), 0 carte(s)" in s, "revue 2 : non bloquants sans cartes refusés", lot)
    for t in ("libellé", "test voisin"):
        lot.lancer("carte-report", lot.v, "--titre", t, "--appli", "ios", "--gravite", "faible",
                   "--description-fichier", fichier(lot, "d.md"), par="relecteur")
    noms = [c["name"] for c in monde()["cartes"] if "Fix" in c["name"]]
    verifier(noms == ["[M1.2.1-Fix-iOS] 1. libellé", "[M1.2.1-Fix-iOS] 2. test voisin"], f"cartes [M1.2.1-Fix-iOS] : {noms}", lot)
    lot.modifier_etat(lambda e: e["banc"]["prs"]["11"].update(etat="vert"))
    verdict_merger(lot, 2, extra=("--non-bloquants", "2"))
    verifier(lot.etat()["etape"] == "ci-release", "revue 2 : merge avec cartes reportées", lot)


@scenario
def s_cinq_a_reprendre():
    """5e À REPRENDRE -> arrêt, reprise refusée sans --rallonge"""
    lot = Lot("cinq")
    jusqua_revue(lot)
    for n in range(1, 6):
        lot.lancer("verdict", lot.v, "--a-reprendre", "--bloquants", "1", "--non-bloquants", "0", "--rapport",
                   rapport(lot, f"r{n}.md", "VERDICT: À REPRENDRE (1 bloquant)"), "--cartes-ko", "1,2",
                   par="relecteur")
        if n < 5:
            sha = str(n + 4) * 40
            lot.pr(11, "feat/M120-lot-ios", sha, labels=(), draft=False)
            lot.lancer("passe", lot.v, "--vers", "relecteur", "--contre-relecture", fichier(lot, "cr.md"), par="dev")
            lot.avancer(5)
            lot.veille()
    e = lot.etat()
    verifier(e["etape"] == "arret" and e["arret"]["motif"] == "aller-retours", "5e À REPRENDRE : arrêt", lot)
    lot.noter_transition("revue", "arret")
    verifier(not any("⛔" in x for x in monde().get("dm", [])), "la commande n'envoie rien elle-même (planifié)", lot)
    lot.veille()
    verifier(any("⛔" in x for x in monde().get("dm", [])), "avis en DM à Camille, envoyé par la veille", lot)
    s = lot.lancer("reprise", lot.v, "--decision", "continue", par="dev", attendu=2)
    verifier("--rallonge" in s, "reprise sans rallonge refusée", lot)
    lot.lancer("reprise", lot.v, "--decision", "une de plus", "--rallonge", par="dev")
    verifier(lot.etat()["etape"] == "correction", "reprise avec rallonge : correction", lot)
    lot.noter_transition("arret", "correction")


@scenario
def s_voie_courte():
    """voie courte : correctif d'après merge (CI, tests, doc) sans banc et hors compteur"""
    lot = Lot("voie-courte")
    jusqua_revue(lot)
    lot.modifier_etat(lambda e: e["banc"]["prs"]["11"].update(etat="vert"))
    verdict_merger(lot)
    rel = monde()["refs"]["release/1.2.0"]
    lot.run(600, rel, event="push", conclusions={"quality": "failure", "android": "success", "sonar": "skipped"})
    lot.avancer(5)
    lot.veille()
    e = lot.etat()
    verifier(e["etape"] == "correction" and e["ci_rouges"] == 1, "rouge de la CI de la release : correction (compteur)", lot)
    lot.pr(20, "fix/Mm120-ci", "6" * 40, fichiers=[".github/workflows/mobile.yml", "ios/AppTests/VueTests.swift"],
           labels=(), draft=False)
    lot.lancer("passe", lot.v, "--vers", "relecteur", par="dev")
    e = lot.etat()
    verifier(e["etape"] == "ci-pr" and e["attente"]["voie_courte"], "voie courte reconnue", lot)
    lot.juge(20, 0)
    lot.avancer(5)
    lot.veille()
    e = lot.etat()
    verifier(e["etape"] == "revue" and e["banc"]["prs"]["20"]["etat"] == "hors-perimetre", "voie courte : revue sans banc", lot)
    lot.lancer("verdict", lot.v, "--a-reprendre", "--bloquants", "1", "--rapport", rapport(lot, "vc.md", "VERDICT: À REPRENDRE"),
               par="relecteur")
    e = lot.etat()
    verifier(e["etape"] == "correction" and e["aller_retours"] == 0 and e["voie_courte_tours"] == 1,
             "voie courte : hors compteur d'aller-retours", lot)


@scenario
def s_ecart_livraison():
    """écart de contenu de la livraison -> revue-livraison (le relecteur) ; le relecteur merge -> la livraison reprend"""
    lot = Lot("ecart")
    jusqua_revue(lot, fichiers=["docs/x.md"])
    verdict_merger(lot)
    rel = monde()["refs"]["release/1.2.0"]
    lot.run(700, rel, event="push")
    lot.avancer(5)
    lot.veille()
    e = lot.etat()
    verifier(e["etape"] == "ci-livraison", f"pas de banc exigé : ci-livraison ({e['etape']})", lot)
    lot.noter_transition("ci-release", "ci-livraison")
    pm = next(p for p in monde()["prs"].values() if p["num"] >= 100 and p["base"] == "master")
    modifier(lambda m: m["compare"].update({f"master...{lot.rel}": {"status": "ahead", "ahead_by": 1, "total_commits": 1,
                                                                     "commits": [{"sha": "f" * 40}]},
                                             f"master...{'f' * 40}": {"status": "ahead"}}))
    lot.juge(pm["num"], 0)
    lot.avancer(5)
    lot.veille()
    e = lot.etat()
    verifier(e["etape"] == "revue-livraison" and "hors du lot revu" in e["historique"][-1]["message"],
             "commit hors du lot revu : revue-livraison, main à Relecteur", lot)
    lot.noter_transition("ci-livraison", "revue-livraison")
    verifier(not any(x["pr"] == pm["num"] for x in monde().get("merges", [])), "le relais ne merge pas un écart", lot)
    lot.lancer("merge", lot.v, "--pr", str(pm["num"]), par="relecteur")
    e = lot.etat()
    verifier(e["etape"] == "ci-livraison" and any(x["pr"] == pm["num"] for x in monde()["merges"]),
             "Relecteur merge après revue de l'écart : la livraison reprend", lot)
    lot.noter_transition("revue-livraison", "ci-livraison")


@scenario
def s_livraison_rouge_et_retenue():
    """livraison : rouge -> diagnostic (le dev) -> attendre-ci ; intervention ouverte -> livraison (le dev)"""
    lot = Lot("livraison-rouge")
    jusqua_revue(lot, fichiers=["docs/x.md"])
    lot.lancer("intervention", lot.v, "--ajouter", "poser la clé Sonar", par="dev")
    verdict_merger(lot)
    lot.run(700, monde()["refs"]["release/1.2.0"], event="push")
    lot.avancer(5)
    lot.veille()
    e = lot.etat()
    verifier(e["etape"] == "livraison" and e["tour"] == "dev", "intervention ouverte : livraison retenue, main à Dev", lot)
    lot.noter_transition("ci-release", "livraison")
    lot.lancer("intervention", lot.v, "--faite", "1", par="dev")
    lot.lancer("attendre-ci", lot.v, par="dev")
    verifier(lot.etat()["etape"] == "ci-livraison", "attendre-ci : PR de livraison ouvertes, ci-livraison", lot)
    lot.noter_transition("livraison", "ci-livraison")
    pm = next(p for p in monde()["prs"].values() if p["num"] >= 100 and p["base"] == "master")
    lot.juge(pm["num"], 1, "::error::PR x : run 9 : sonar failure")
    lot.run(9, pm["sha"], conclusions={"quality": "success", "android": "success", "sonar": "failure"})
    lot.avancer(5)
    lot.veille()
    e = lot.etat()
    verifier(e["etape"] == "diagnostic" and e["tour"] == "dev", "rouge de la CI de livraison : diagnostic, main à Dev", lot)
    lot.noter_transition("ci-livraison", "diagnostic")
    lot.lancer("attendre-ci", lot.v, "--message", "gate Sonar relancée", par="dev")
    verifier(lot.etat()["etape"] == "ci-livraison", "attendre-ci : retour en ci-livraison", lot)
    lot.noter_transition("diagnostic", "ci-livraison")


@scenario
def s_base_sans_juge_ci():
    """PR de livraison dont la base n'a pas juge_ci.py : copie de la tête, sans plantage"""
    lot = Lot("sans-ci-mobile")
    jusqua_revue(lot, fichiers=["docs/x.md"])
    verdict_merger(lot)
    lot.run(700, monde()["refs"]["release/1.2.0"], event="push")
    modifier(lambda m: m.update(sans_juge_ci=["a" * 40]))
    lot.avancer(5)
    lot.veille()
    pm = next(p for p in monde()["prs"].values() if p["num"] >= 100 and p["base"] == "master")
    lot.juge(pm["num"], 1, "::error::PR x : run 1 : quality absent")
    lot.avancer(5)
    lot.veille()
    verifier(lot.etat()["etape"] == "ci-livraison" and pm["sha"] in monde().get("copies_ci", []),
             "base sans juge_ci.py : copie de la tête jugée, attente sans plantage", lot)


@scenario
def s_derogation_release_et_budget():
    """dérogation du banc de release ; budget de temps de la veille : les PR non jugées le sont au passage suivant"""
    lot = Lot("derog-release")
    jusqua_revue(lot)
    lot.modifier_etat(lambda e: e["banc"]["prs"]["11"].update(etat="vert"))
    verdict_merger(lot)
    lot.run(900, monde()["refs"]["release/1.2.0"], event="push")
    lot.avancer(5)
    lot.veille()
    verifier(lot.etat()["etape"] == "banc-release", "banc de release exigé", lot)
    lot.lancer("derogation-banc", lot.v, "--pr", "release", "--motif", "pas d'iPad pendant les vacances",
               "--source", "https://slack/p1", par="dev")
    lot.avancer(5)
    lot.veille()
    verifier(lot.etat()["etape"] == "ci-livraison", "dérogation du banc de release : livraison", lot)
    lot2 = Lot("budget")
    debut(lot2)
    for n in (11, 12):
        lot2.pr(n, f"feat/b{n}", str(n % 10) * 40)
    lot2.lancer("passe", lot2.v, "--vers", "relecteur", par="dev")
    for n in (11, 12):
        lot2.juge(n, 0)
    lot2.avancer(5)
    lot2.veille(extra={"CYCLE_MOBILE_BUDGET_VEILLE_S": "0"})
    e = lot2.etat()
    verifier(e["etape"] == "ci-pr" and not monde().get("jugements"), "budget épuisé : aucun juge, l'état est écrit", lot2)
    lot2.veille()
    verifier(lot2.etat()["etape"] == "revue", "passage suivant : jugées, revue", lot2)


@scenario
def s_livraison_mergee_a_la_main():
    """PR de livraison mergées hors relais : reconnues, aucun dispatch, installation"""
    lot = Lot("livraison-main")
    jusqua_revue(lot, fichiers=["docs/x.md"])
    verdict_merger(lot)
    lot.run(700, monde()["refs"]["release/1.2.0"], event="push")
    lot.avancer(5)
    lot.veille()
    modifier(lambda m: [p.update(state="MERGED", merge="z" * 40) for p in m["prs"].values() if p["num"] >= 100])
    lot.avancer(5)
    lot.veille()
    e = lot.etat()
    verifier(e["etape"] == "installation-validation" and not monde().get("dispatchs") and not any(
        x["pr"] >= 100 for x in monde().get("merges", [])), "mergées à la main : reconnues, ni dispatch ni merge", lot)
    verifier("mergée hors relais" in lot.journal(), "noté au journal", lot)


@scenario
def s_parcours_sans_commit():
    """parcours sans `commit` : attribué par l'installation vue ; ambigu sinon (pas vert) ; rejeu"""
    lot = Lot("attribution")
    jusqua_revue(lot)
    sha = "1" * 40
    lot.avancer(10)
    lot.installer(sha)
    lot.veille()
    lot.avancer(10)
    lot.banc(sha)
    lot.parcours(["demarrage"])
    lot.veille()
    verifier(lot.etat()["banc"]["prs"]["11"]["etat"] == "vert", "installation vue avant et après le dossier : attribué", lot)
    lot2 = Lot("ambigu")
    jusqua_revue(lot2)
    lot2.avancer(10)
    lot2.installer("e" * 40)
    lot2.veille()  # le relais voit une AUTRE installation
    lot2.avancer(10)
    t_parcours = lot2.t
    lot2.avancer(10)
    lot2.installer(sha)  # réinstallation après le parcours, entre deux lectures
    lot2.parcours(["demarrage"], t=t_parcours)
    lot2.banc(sha)
    lot2.veille()
    x = lot2.etat()["banc"]["prs"]["11"]
    verifier(x["etat"] != "vert" and x["rejeux"] == 1, "installation inconnue au moment du parcours : ambigu, rejoué une fois", lot2)
    lot2.avancer(10)
    lot2.veille()
    lot2.avancer(10)
    lot2.parcours(["demarrage"], t=lot2.t - dt.timedelta(minutes=31))  # avant le rejeu : ne compte pas
    lot2.veille()
    verifier(lot2.etat()["banc"]["prs"]["11"]["etat"] in ("ambigu", "en-file", "attente-installation"),
             "un parcours d'avant le rejeu ne compte pas", lot2)
    lot2.avancer(5)
    lot2.parcours(["demarrage"])
    lot2.avancer(1)
    lot2.veille()
    verifier(lot2.etat()["banc"]["prs"]["11"]["etat"] == "vert", "rejeu joué sur l'installation vue : vert", lot2)
    lot3 = Lot("commit-explicite")
    jusqua_revue(lot3)
    lot3.avancer(10)
    lot3.installer("e" * 40)
    lot3.veille()
    lot3.avancer(5)
    lot3.banc(sha)
    lot3.parcours(["demarrage"], commit=sha)
    lot3.veille()
    verifier(lot3.etat()["banc"]["prs"]["11"]["etat"] == "vert", "parcours qui porte `commit` == tête : vert", lot3)


@scenario
def s_meme_empreinte():
    """dispense « même empreinte de périmètre » : banc vert sur un autre commit de même empreinte"""
    lot = Lot("empreinte")
    modifier(lambda m: m.update(empreintes={"1" * 40: "E1"}))
    jusqua_revue(lot)
    lot.modifier_etat(lambda e: e.update(bancs_verts=[{"commit": "7" * 40, "empreinte": "E1", "series": ["D"],
                                                       "dossier": "/x/banc-1", "instant": lot.iso()}]))
    lot.avancer(5)
    lot.installer("1" * 40)
    lot.veille()
    lot.parcours(["demarrage"])
    lot.avancer(1)
    lot.veille()
    verifier(lot.etat()["banc"]["prs"]["11"]["etat"] == "vert", "séries dispensées par la même empreinte", lot)


@scenario
def s_pause_quota():
    """pause-quota : heure lue, un seul avis, aucun réveil ni relance, reprise à l'heure + 5 min"""
    lot = Lot("quota")
    debut(lot)
    lot.avancer(30)
    (lot.d / "lot" / "pause-quota.json").write_text(json.dumps({"reprise": (lot.t + dt.timedelta(hours=10)).isoformat(),
                                                               "motif": "You've hit your weekly limit · resets 7pm"}))
    lot.veille()
    e = lot.etat()
    verifier(e["etape"] == "pause-quota" and e["pause"]["etape"] == "dev", "pause-quota depuis pause-quota.json", lot)
    lot.noter_transition("dev", "pause-quota")
    for _ in range(12):
        lot.avancer(50)
        lot.veille()
    verifier(sum("pause-quota" in x for x in monde().get("avis", [])) == 1, "un seul avis", lot)
    verifier(not lot.reveils(), "aucun réveil ni relance pendant la pause", lot)
    lot.avancer(10)
    lot.veille()
    e = lot.etat()
    verifier(e["etape"] == "dev" and e["tour"] == "dev" and lot.reveils("dev"), "reprise à l'heure dite, Dev réveillé", lot)
    lot.noter_transition("pause-quota", "dev")
    verifier("reprends là où ça s'est arrêté" in lot.reveils("dev")[-1]["message"], "consigne de reprise", lot)
    lot2 = Lot("quota-journal")
    jusqua_revue(lot2)
    attendue = lot2.t + dt.timedelta(hours=3)
    modifier(lambda m: m.update(journal_units=["Claude AI usage limit reached|" + str(int(attendue.timestamp()))]))
    lot2.avancer(5)
    lot2.veille()
    e = lot2.etat()
    verifier(e["etape"] == "pause-quota" and abs((dt.datetime.fromisoformat(e["pause"]["reprise"]) - attendue).total_seconds()) < 2,
             "limite lue dans le journal d'une unit relecteur-m120 (heure epoch)", lot2)
    modifier(lambda m: m.update(journal_units=[]))
    lot2.avancer(190)
    lot2.veille()
    verifier(lot2.etat()["etape"] == "revue" and len(lot2.reveils("relecteur")) == 2, "fin de la pause : revue, Relecteur réveillée", lot2)
    lot2.noter_transition("pause-quota", "revue")
    lot4 = Lot("quota-faux")
    debut(lot4)
    modifier(lambda m: m.update(journal_units=["Note de la passe : « You've hit your weekly limit » arrête le lot ; the counter resets at 7pm"]))
    lot4.avancer(30)
    lot4.veille()
    verifier(lot4.etat()["etape"] == "dev", "une ligne qui cite le message de limite ne met pas le lot en pause", lot4)
    modifier(lambda m: m.update(journal_units=[]))
    lot3 = Lot("quota-illisible")
    debut(lot3)
    modifier(lambda m: m.update(journal_units=["You've hit your weekly limit"]))
    lot3.avancer(30)
    lot3.veille()
    e = lot3.etat()
    verifier(e["etape"] == "pause-quota" and not e["pause"]["lu"] and "+1 h" in monde()["avis"][-1],
             "heure illisible : +1 h", lot3)
    modifier(lambda m: m.update(journal_units=[]))


@scenario
def s_exception_injectee():
    """exception injectée dans la veille : aucun réveil envoyé, puis un seul au passage suivant ; avis au 3e échec"""
    lot = Lot("exception")
    debut(lot)
    lot.pr(11, "feat/M120-lot-ios", "1" * 40, fichiers=["docs/a.md"])
    lot.lancer("passe", lot.v, "--vers", "relecteur", par="dev")
    lot.juge(11, 0)
    lot.avancer(5)
    for _ in range(3):
        lot.veille(extra={"CYCLE_MOBILE_PANNE": "veille"})
    verifier(not lot.reveils(), "la veille plante après avoir planifié : aucun réveil envoyé", lot)
    verifier(lot.etat()["etape"] == "ci-pr", "état non écrit (planifier -> écrire -> exécuter)", lot)
    verifier(sum("la veille de ce lot échoue" in x for x in monde().get("avis", [])) == 1, "avis unique au 3e échec de suite", lot)
    lot.veille()
    lot.veille()
    verifier(len(lot.reveils("relecteur")) == 1, "un seul réveil de Relecteur une fois la panne levée", lot)
    lot2 = Lot("panne-gateway")
    debut(lot2)
    lot2.pr(11, "feat/M120-lot-ios", "1" * 40, fichiers=["docs/a.md"])
    lot2.lancer("passe", lot2.v, "--vers", "relecteur", par="dev")
    lot2.juge(11, 0)
    modifier(lambda m: m.update(gateway_en_panne=True))
    for _ in range(6):
        lot2.avancer(3)
        lot2.veille()
    modifier(lambda m: m.update(gateway_en_panne=False))
    r = lot2.etat()["a_reveiller"]
    verifier(r and r["essais"] == 4 and r["signale"], "gateway en panne : 4 essais puis avis, pas de boucle", lot2)


@scenario
def s_agent_inactif():
    """agent inactif : 2 relances à 45 min, puis alerte fil + DM, rappel à 2 h"""
    lot = Lot("inactif")
    debut(lot)
    modifier(lambda m: m.update(sessions={"dev": []}))
    for _ in range(3):
        lot.avancer(50)
        lot.veille()
        lot.avancer(1)
        lot.veille()
    rel = [r for r in lot.reveils("dev") if "Relance automatique" in r["message"]]
    verifier(len(rel) == 2, f"deux relances ({len(rel)})", lot)
    verifier(any("ne répond pas" in x for x in monde().get("dm", [])), "alerte à Camille en DM", lot)
    lot.avancer(125)
    lot.veille()
    verifier(any("rappel n° 1" in x for x in monde().get("avis", [])), "rappel de l'alerte à 2 h", lot)
    modifier(lambda m: m.update(units=["dev-m120-impl.service"]))
    lot.avancer(5)
    lot.veille()
    verifier(not lot.etat()["relances"].get("alerte"), "unit dev-m120-… vue (préfixe minuscule) : relances réarmées", lot)
    modifier(lambda m: m.update(units=[]))


@scenario
def s_essai_n_ecrit_rien():
    """mode --essai : vrais lecteurs, aucune écriture (gh, Trello, réveil, avis, file iPad, git, systemctl)"""
    lot = Lot("essai")
    jusqua_revue(lot)
    verdict_merger(lot)
    lot.essai = True
    avant = (lot.d / "base/cycles/M1.2.0/etat.json").read_text()
    m0 = monde()
    n_appels, n_trello = len([a for a in m0["appels"] if a["ecriture"]]), len(m0.get("trello_ecritures", []))
    n_rev, n_file = len(m0.get("reveils", [])), len(m0.get("file_ipad", []))
    banc_vert_sur(lot, "1" * 40)  # en vrai, ceci mergerait
    lot.lancer("passe", lot.v, "--vers", "relecteur", par="dev", attendu=2)
    m = monde()
    verifier((lot.d / "base/cycles/M1.2.0/etat.json").read_text() == avant, "etat.json intact", lot)
    verifier(len([a for a in m["appels"] if a["ecriture"]]) == n_appels, "aucune écriture GitHub", lot)
    verifier(len(m.get("trello_ecritures", [])) == n_trello and len(m.get("reveils", [])) == n_rev
             and len(m.get("file_ipad", [])) == n_file and not m.get("redemarrages") and not m.get("systemd_run"),
             "ni Trello, ni réveil, ni file iPad, ni systemctl, ni systemd-run", lot)
    j = lot.journal()
    verifier("ESSAI : gh pr merge 11" in j and "ESSAI : file_ipad.py banc D" in j, "actions écrites `ESSAI : …` au journal", lot)
    verifier((lot.d / "base/cycles/M1.2.0/etat.essai.json").exists(), "état d'essai dans etat.essai.json", lot)


@scenario
def s_worktree_sale():
    """worktree du veilleur sale : avance refusée, avis au dev, le cycle continue ; échec de redémarrage : retour"""
    lot = Lot("wt-sale")
    jusqua_revue(lot, fichiers=["docs/x.md"])
    modifier(lambda m: m.update(wt_sale=" M ios/outils/ipad_veilleur.py\n"))
    verdict_merger(lot)
    lot.avancer(5)
    lot.veille()
    e = lot.etat()
    verifier(e["veilleur"]["avance"]["etat"] == "refusee" and not any(x[0] == "checkout" for x in monde().get("appels_git", [])),
             "worktree sale : refus, aucun checkout ni reset", lot)
    verifier(e["etape"] == "ci-release" and any("REFUSÉE" in x for x in monde().get("avis", [])), "avis, cycle non arrêté", lot)
    modifier(lambda m: m.update(wt_sale="", veilleur_ne_redemarre_pas=True))
    lot.lancer("ipad", lot.v, "--avancer", par="dev")
    lot.avancer(3)
    lot.veille()
    lot.avancer(3)
    lot.veille()
    m = monde()
    verifier(lot.etat()["veilleur"]["avance"]["etat"] == "echec" and m["wt_head"] == "c" * 40,
             "veilleur inactif après l'avance : retour au commit précédent", lot)
    (lot.d / "slots/ipad.lock").write_text("123")
    with open(lot.d / "slots/ipad.lock") as f:
        fcntl.flock(f, fcntl.LOCK_EX)
        lot.lancer("ipad", lot.v, "--avancer", par="dev")
        modifier(lambda m: m.update(veilleur_ne_redemarre_pas=False, appels_git=[]))
        lot.avancer(3)
        lot.veille()
        verifier(not any(x[0] == "checkout" for x in monde().get("appels_git", [])), "verrou iPad tenu : avance différée", lot)


@scenario
def s_installation_echec():
    """installation-validation : build rouge -> diagnostic ; budget Xcode Cloud dépassé -> arrêt budget-mac"""
    lot = Lot("installation")
    jusqua_revue(lot, fichiers=["docs/x.md"])
    lot.modifier_etat(lambda e: e.update(etape="installation-validation", tour="veille", attente={},
                                         installation={"sha": "a" * 40, "lance": None, "installer": None, "relances": 0}))
    lot.veille()
    log = lot.etat()["installation"]["log"]
    Path(log).write_text("build rouge\nrc=2\n")
    lot.avancer(30)
    lot.veille()
    e = lot.etat()
    verifier(e["etape"] == "diagnostic" and e["ci_rouge"]["origine"] == "installation", "build rouge : diagnostic à Dev", lot)
    lot.noter_transition("installation-validation", "diagnostic")
    lot.lancer("attendre-ci", lot.v, "--message", "workflow Xcode Cloud réparé", par="dev")
    verifier(lot.etat()["etape"] == "installation-validation" and lot.etat()["installation"]["lance"] is None,
             "attendre-ci : compilation relancée", lot)
    lot.noter_transition("diagnostic", "installation-validation")
    (lot.etat_ipad / "xcode-cloud" / "durees-builds.json").write_text(json.dumps({"b1@2027-01-01": 21 * 3600}))
    lot.avancer(5)
    lot.veille()
    e = lot.etat()
    verifier(e["etape"] == "arret" and e["arret"]["motif"] == "budget-mac", "budget Xcode Cloud dépassé : arrêt budget-mac", lot)
    verifier(any("80 %" in x for x in monde().get("avis", [])), "avis à 80 % des heures du mois", lot)


@scenario
def s_validation_ko():
    """validation --ko --bloquant -> correction ; carte-bug [M<suivante>-Fix-Commun]"""
    lot = Lot("validation-ko")
    debut(lot)
    lot.modifier_etat(lambda e: e.update(etape="validation-ipad", tour="relecteur", validation={"sha": "a" * 40, "etat": "rouge",
                                                                                       "parcours": ["rotation"]}))
    lot.lancer("carte-bug", lot.v, "--titre", "écran coupé", "--appli", "commun", "--gravite", "important",
               "--description-fichier", fichier(lot, "bug.md"), par="relecteur")
    verifier(any(c["name"] == "[M1.2.1-Fix-Commun] 1. écran coupé" for c in monde()["cartes"]), "carte-bug de la version suivante", lot)
    lot.lancer("validation", lot.v, "--ko", "--bloquant", "--rapport", fichier(lot, "v.md"), par="relecteur")
    verifier(lot.etat()["etape"] == "correction", "KO bloquant : correction", lot)
    lot.noter_transition("validation-ipad", "correction")


@scenario
def s_merge_refuse():
    """merge refusé par GitHub -> merge-lot (le relecteur) ; `merge --pr` -> ci-release"""
    lot = Lot("merge-refuse")
    jusqua_revue(lot, fichiers=["docs/x.md"])
    modifier(lambda m: m.update(merge_refuse=True))
    verdict_merger(lot)
    e = lot.etat()
    verifier(e["etape"] == "merge-lot" and e["tour"] == "relecteur", "merge refusé : merge-lot, main à Relecteur", lot)
    lot.noter_transition("revue", "merge-lot")
    modifier(lambda m: m.update(merge_refuse=False))
    lot.lancer("merge", lot.v, "--pr", "mobile#11", par="relecteur")
    verifier(lot.etat()["etape"] == "ci-release", "merge --pr mobile#11 : ci-release", lot)
    lot.noter_transition("merge-lot", "ci-release")


@scenario
def s_ci_release_rouges_diagnostic():
    """3e rouge de suite de la release : diagnostic écrit exigé par attendre-ci"""
    lot = Lot("rouges")
    jusqua_revue(lot, fichiers=["docs/x.md"])
    verdict_merger(lot)
    rel = monde()["refs"]["release/1.2.0"]
    for i in range(3):
        lot.modifier_etat(lambda e: e.update(etape="ci-release", tour="veille", attente={"relances": []}))
        modifier(lambda m: m.update(runs=[r for r in m["runs"] if r["head_sha"] != rel]))
        lot.run(800 + i, rel, event="push", conclusions={"quality": "failure", "android": "success", "sonar": "skipped"})
        lot.avancer(5)
        lot.veille()
    e = lot.etat()
    verifier(e["etape"] == "correction" and e["ci_rouges"] == 3, "3 rouges de suite comptés", lot)
    s = lot.lancer("attendre-ci", lot.v, "--message", "relance", par="dev", attendu=2)
    verifier("diagnostic" in s, "3e rouge : diagnostic exigé", lot)
    lot.lancer("attendre-ci", lot.v, "--message", "cause : runner saturé ; journal du job quality ; relance seule", par="dev")
    verifier(lot.etat()["etape"] == "ci-release", "attendre-ci avec diagnostic : ci-release", lot)
    lot.noter_transition("correction", "ci-release")


@scenario
def s_arret_rappels_et_pause_levee():
    """arrêt : rappels toutes les 2 h (5 au plus) ; pause-quota levée avant l'heure par `reprise`"""
    lot = Lot("arret-rappels")
    debut(lot)
    lot.lancer("arret", lot.v, "--motif", "arbitrage", "--message", "choix à trancher", par="dev")
    lot.veille()
    for _ in range(14):
        lot.avancer(121)
        lot.veille()
    verifier(sum("rappel n°" in x and "arrêté" in x for x in monde().get("dm", [])) == 5, "5 rappels de l'arrêt, puis plus rien", lot)
    verifier(not lot.reveils(), "aucun réveil d'agent pendant l'arrêt", lot)
    lot.lancer("reprise", lot.v, "--decision", "maquette B", par="dev")
    verifier(lot.etat()["etape"] == "dev", "reprise : retour en dev", lot)
    lot.noter_transition("arret", "dev")
    (lot.d / "lot" / "pause-quota.json").write_text(json.dumps({"reprise": (lot.t + dt.timedelta(hours=40)).isoformat(),
                                                               "motif": "weekly limit"}))
    lot.avancer(5)
    lot.veille()
    verifier(lot.etat()["etape"] == "pause-quota", "pause-quota", lot)
    lot.lancer("reprise", lot.v, "--decision", "Camille a rechargé le quota", par="mainteneur")
    e = lot.etat()
    verifier(e["etape"] == "dev" and e["a_reveiller"]["agent"] == "dev", "pause levée par reprise : dev, Dev à réveiller", lot)


@scenario
def s_tete_poussee_pendant_revue():
    """tête poussée pendant la revue : revue caduque, CI rejugée puis nouvelle revue ; PR fermée en attente de merge"""
    lot = Lot("pousse-revue")
    jusqua_revue(lot)
    lot.pr(11, "feat/M120-lot-ios", "5" * 40, labels=(), draft=False)
    lot.avancer(5)
    lot.veille()
    e = lot.etat()
    verifier(e["etape"] == "ci-pr" and e["prs_lot"][0]["sha"] == "5" * 40 and e["aller_retours"] == 0,
             "revue caduque : ci-pr sur la nouvelle tête, hors compteur", lot)
    lot.noter_transition("revue", "ci-pr")
    lot.avancer(5)
    lot.veille()
    verifier(lot.etat()["etape"] == "revue" and len(lot.reveils("relecteur")) == 2, "nouvelle revue, Relecteur réveillée", lot)
    lot2 = Lot("pr-fermee")
    jusqua_revue(lot2)
    verdict_merger(lot2)
    modifier(lambda m: m["prs"]["11"].update(state="CLOSED"))
    lot2.avancer(5)
    lot2.veille()
    verifier(lot2.etat()["etape"] == "correction", "PR fermée en attente de merge : correction, pas d'attente sans fin", lot2)
    lot2.noter_transition("attente-banc", "correction")


@scenario
def s_heure_reprise():
    """lecture de l'heure de reprise dans les messages de limite"""
    import importlib.machinery
    import importlib.util
    os.environ["CYCLE_MOBILE_CONFIG"] = str(ICI.parent / "cycle-mobile.example.json")  # lue au chargement du module
    chargeur = importlib.machinery.SourceFileLoader("cm", str(OUTIL))
    spec = importlib.util.spec_from_loader("cm", chargeur)
    cm = importlib.util.module_from_spec(spec)
    chargeur.exec_module(cm)
    ref = dt.datetime(2027, 1, 4, 15, 0, tzinfo=dt.timezone.utc)
    lot = Lot("heure")
    cas = {"resets 7pm": (19, 0, 4), "resets at 17:30": (17, 30, 4), "resets 9am": (9, 0, 5),
           "resets Jan 6, 5pm": (17, 0, 6)}
    for texte, (h, mn, j) in cas.items():
        t = cm.heure_reprise(texte, ref)
        verifier(t is not None and (t.hour, t.minute, t.day) == (h, mn, j), f"« {texte} » -> {t}", lot)
    verifier(cm.heure_reprise("You've hit your weekly limit", ref) is None, "sans heure : illisible", lot)
    verifier(cm.prefixe_de("M1.2.0") == "m120" and cm.release_de("M1.10.3") == "release/1.10.3", "préfixe et release", lot)


# ---------------------------------------------------------------- robustesse : un scénario par défaut corrigé

def jusqua_ci_livraison(lot):
    """Lot hors périmètre (pas de banc) jusqu'à ci-livraison : PR #100 vers master et #101 vers develop ouvertes."""
    jusqua_revue(lot, fichiers=["docs/x.md"])
    verdict_merger(lot)
    lot.run(700, monde()["refs"][lot.rel], event="push")
    lot.avancer(5)
    lot.veille()
    prs = [p for p in monde()["prs"].values() if p["num"] >= 100]
    return next(p for p in prs if p["base"] == "master"), next(p for p in prs if p["base"] == "develop")


def compare_lot(lot, base, shas):
    modifier(lambda m: m["compare"].update({f"{base}...{lot.rel}": {"status": "ahead", "ahead_by": len(shas),
                                                                    "total_commits": len(shas),
                                                                    "commits": [{"sha": x} for x in shas]}}))


def livrer_par_le_relais(lot, pm, pd):
    """CI verte, contrôle conforme : le relais merge #master, lance le dispatch, puis merge #develop."""
    rel = monde()["refs"][lot.rel]
    for base in ("master", "develop"):
        compare_lot(lot, base, [rel])
    for p in (pm, pd):
        lot.juge(p["num"], 0)
    for _ in range(3):
        lot.avancer(5)
        lot.veille()


@scenario
def s_relivraison_apres_ko():
    """validation KO bloquante après livraison -> correction complète -> PR NEUVE vers master, jugée et mergée"""
    lot = Lot("relivraison")
    pm, pd = jusqua_ci_livraison(lot)
    livrer_par_le_relais(lot, pm, pd)
    e = lot.etat()
    verifier(e["etape"] == "installation-validation" and {x["pr"] for x in monde()["merges"]} >= {pm["num"], pd["num"]},
             f"première livraison faite par le relais ({e['etape']})", lot)
    master1 = monde()["refs"]["master"]
    lot.modifier_etat(lambda e: e.update(etape="validation-ipad", tour="relecteur", validation={
        "sha": master1, "etat": "rouge", "parcours": ["rotation"], "demande": lot.iso()}))
    lot.lancer("validation", lot.v, "--ko", "--bloquant", "--rapport", fichier(lot, "v.md"), par="relecteur")
    lot.noter_transition("validation-ipad", "correction")
    lot.pr(30, "fix/Mm120-correctif", "3" * 40, fichiers=["docs/fix.md"], labels=(), draft=False)
    lot.lancer("passe", lot.v, "--vers", "relecteur", "--message", "correctif du KO", par="dev")
    lot.juge(30, 0)
    lot.avancer(5)
    lot.veille()
    verdict_merger(lot, 2)
    e = lot.etat()
    verifier(e["etape"] == "ci-release" and any(x["pr"] == 30 for x in monde()["merges"]), "correctif mergé dans la release", lot)
    rel2 = monde()["refs"][lot.rel]
    lot.run(701, rel2, event="push")
    lot.avancer(5)
    lot.veille()
    e = lot.etat()
    nums = {p["num"] for p in e["prs_livraison"]}
    verifier(e["etape"] == "ci-livraison" and not nums & {pm["num"], pd["num"]} and len(nums) == 2,
             f"release en avance sur master : PR de livraison NEUVES {sorted(nums)} (étape {e['etape']})", lot)
    verifier({p["num"] for p in e.get("prs_livraison_historique") or []} == {pm["num"], pd["num"]},
             "anciennes PR de livraison archivées (prs_livraison_historique)", lot)
    verifier(not any(a["args"][:2] in (["pr", "reopen"], ["pr", "close"]) for a in monde()["appels"]), "jamais de reopen", lot)
    pm2 = next(p for p in e["prs_livraison"] if p["base"] == "master")
    compare_lot(lot, "master", ["m" + "3" * 39, rel2])
    lot.juge(pm2["num"], 0)
    lot.avancer(5)
    lot.veille()
    verifier(any(x["pr"] == pm2["num"] and x["methode"] == "--merge" for x in monde()["merges"]),
             "nouvelle PR vers master jugée, contrôlée et mergée par le relais", lot)
    lot.avancer(5)
    lot.veille()
    verifier(len(monde().get("dispatchs", [])) == 2, "nouveau dispatch pour la nouvelle PR vers develop", lot)


@scenario
def s_attente_banc_ci():
    """attente-banc sur une CI absente : avis au plafond (3 h), arrêt au double ; juge en erreur : avis au 3e passage"""
    lot = Lot("ci-absente")
    jusqua_revue(lot, fichiers=["docs/x.md"])
    lot.juge(11, 1, "::error::PR 11 : aucun run de la PR n'a joué quality")
    verdict_merger(lot)
    verifier(lot.etat()["etape"] == "attente-banc", "banc fini, CI absente : attente-banc", lot)
    lot.noter_transition("revue", "attente-banc")
    a0 = len(monde().get("avis", []))
    lot.avancer(120)
    lot.veille()
    verifier(len(monde().get("avis", [])) == a0, "avant le plafond : pas d'avis", lot)
    lot.avancer(70)
    lot.veille()
    verifier(any("J'attends encore" in x and "CI fraîche" in x for x in monde().get("avis", [])[a0:]),
             "avis au plafond de la CI (3 h), plus de silence", lot)
    lot.avancer(180)
    lot.veille()
    e = lot.etat()
    verifier(e["etape"] == "arret" and e["arret"]["motif"] == "ci", "arrêt « ci » au double du plafond (6 h)", lot)
    lot.noter_transition("attente-banc", "arret")
    lot.lancer("reprise", lot.v, "--decision", "Camille : la CI est relancée, attends", par="dev")
    e = lot.etat()
    verifier(e["etape"] == "attente-banc" and e["verdict_merge"], "reprise : retour en attente-banc, verdict gardé", lot)
    lot.noter_transition("arret", "attente-banc")
    lot.juge(11, 0)
    lot.avancer(5)
    lot.veille()
    verifier(lot.etat()["etape"] == "ci-release", "CI verte : merge mécanique, ci-release", lot)
    lot2 = Lot("juge-erreur")
    jusqua_revue(lot2, fichiers=["docs/x.md"])
    lot2.juge(11, 2, "Traceback (most recent call last): KeyError 'jobs'")
    verdict_merger(lot2)
    for _ in range(2):
        lot2.avancer(5)
        lot2.veille()
    verifier(any("juge de la CI en erreur 3 passages" in x for x in monde().get("dm", [])),
             "juge en erreur 3 passages de suite : avis en DM", lot2)


@scenario
def s_etat_illisible():
    """etat.json tronqué : avis au 3e passage par fil.json ; sans fil lisible : DM à l'humain ; etat.json.prec gardé"""
    lot = Lot("etat-illisible")
    debut(lot)
    lot.lancer("intervention", lot.v, "--ajouter", "clé Sonar", par="dev")
    d = lot.d / "base/cycles" / lot.v
    verifier((d / "fil.json").exists() and (d / "etat.json.prec").exists(), "fil.json écrit au debut, etat.json.prec gardé", lot)
    p = d / "etat.json"
    p.write_text(p.read_text()[:80])
    for _ in range(4):
        lot.avancer(2)
        lot.veille()
    avis = [x for x in monde().get("avis", []) if "la veille de ce lot échoue" in x]
    verifier(len(avis) == 1 and "etat.json.prec" in avis[0], "un avis dans le fil au 3e passage, qui cite etat.json.prec", lot)
    verifier(any("la veille de ce lot échoue" in x for x in monde().get("dm", [])), "copie en DM à Camille", lot)
    lot2 = Lot("sans-fil")
    debut(lot2)
    d = lot2.d / "base/cycles" / lot2.v
    (d / "fil.json").unlink()
    (d / "etat.json").write_text("{\"version\": \"M1.2.0\", \"fil\"")
    for _ in range(3):
        lot2.veille()
    verifier(any("fil du lot illisible" in x for x in monde().get("dm", [])) and
             not any("la veille de ce lot échoue" in x for x in monde().get("avis", [])),
             "aucun fil lisible : DM à Camille seul", lot2)


SCRIPT_MARQUES = r'''
set -uo pipefail
RL=$1 DJ=$2 T=$3
printf '#!/bin/sh\n{ tr "\\0" " " </proc/$$/cmdline; echo; tr "\\0" " " </proc/$PPID/cmdline; echo; } >"%s/cmdline"\n' "$T" >"$T/claude"
printf '#!/bin/bash\nwhile [ $# -gt 0 ] && [ "${1#-}" != "$1" ]; do case $1 in --unit|-p|--working-directory|--setenv) shift 2 ;; *) shift ;; esac; done\nexec "$@"\n' >"$T/systemd-run"
chmod +x "$T/claude" "$T/systemd-run"; echo p >"$T/prompt"
( REPO_MOBILE=$T/depot PREFIX=m120 AGENT_DEV=dev MODELE=x CLAUDE=$T/claude SYSTEMD_RUN=$T/systemd-run CARGO_BUILD_JOBS=4
  eval "$(sed -n '/^voie_nom()/p; /^wt_de()/p; /^passe_claude() {/,/^}/p' "$RL")"; passe_claude a1 A "$T/prompt" "$T/log" )
sed -n 2p "$T/cmdline" | grep -q '^/bin/bash -c .*run-lot\.sh:mobile-passe' && echo "PASSE-MARQUEE"
export RL DJ SLOTS=$T/slots; mkdir -p "$SLOTS"
( exec -a "run-lot.sh(mobile)" bash -c '
  PREFIX=m120 MECA_PAS_S=1 QUI=$SLOTS/ci-locale.qui
  eval "$(sed -n "/^prendre_meca() {/,/^}/p; /^rendre_meca() {/,/^}/p" "$RL")"
  eval "$(sed -n "/^tenu_par_ci() {/,/^}/p" "$DJ")"
  prendre_meca FIN-A; d=$(tenu_par_ci) && echo "TENU : $d"; rendre_meca
  [ -e "$SLOTS/ci-locale.qui" ] || [ -e "$SLOTS/meca.qui" ] || echo "MARQUES-EFFACEES"' )
'''


@scenario
def s_marques_web():
    """la passe porte « run-lot.sh » dans son unit ; ci-locale.qui reconnue par tenu_par_ci du vrai ci-runner/debut-job.sh"""
    lot = Lot("marques")
    dj = ICI.parent / "ci-runner/debut-job.sh"
    if not dj.is_file():
        verifier(False, f"debut-job.sh introuvable ({dj})", lot)
        return
    r = subprocess.run(["bash", "-c", SCRIPT_MARQUES, "marques", str(ICI.parent / "run-lot-mobile.sh"), str(dj), str(lot.d / "tmp")],
                       capture_output=True, text=True, timeout=60, env={"PATH": "/usr/bin:/bin", "HOME": str(lot.d / "home")})
    verifier("PASSE-MARQUEE" in r.stdout, "le bash de l'unit de la passe reste parent de claude avec « run-lot.sh » : "
                                         "jobs_lourds_externes du web ne la compte pas en plus du créneau", lot)
    verifier("TENU : partie mécanique m120 FIN-A" in r.stdout, "ci-locale.qui au format du web, reconnue par tenu_par_ci", lot)
    verifier("MARQUES-EFFACEES" in r.stdout, "marques effacées (rm -f) en rendant les verrous", lot)


@scenario
def s_quota_et_passe_prete_en_correction():
    """en correction, pause-quota.json et passe-prete du dossier du cycle lus ; ligne PAUSE-QUOTA du lanceur lue"""
    lot = Lot("quota-cycle")
    debut(lot)
    lot.modifier_etat(lambda e: e.update(etape="correction", tour="dev", depuis=lot.iso(), correction_motif="revue"))
    q = json.dumps({"reprise": None, "motif": "You've hit your weekly limit · resets 7pm", "etape": "c1", "id": "m120r1-c1-1"})
    (lot.d / "base/cycles" / lot.v / "pause-quota.json").write_text(q)
    (lot.d / "lot" / "pause-quota.json").write_text(q)  # même fichier aussi dans le dossier du lot : un seul passage en pause
    lot.avancer(5)
    lot.veille()
    e = lot.etat()
    verifier(e["etape"] == "pause-quota" and e["pause"]["etape"] == "correction" and e["pause"]["lu"]
             and "T19:00:00" in e["pause"]["reprise"], "pause-quota depuis le dossier du cycle, heure relue dans le motif ", lot)
    lot.noter_transition("correction", "pause-quota")
    lot.modifier_etat(lambda e: e["pause"].update(reprise=lot.iso()))
    lot.avancer(6)
    lot.veille()
    lot.noter_transition("pause-quota", "correction")
    lot.avancer(5)
    lot.veille()
    verifier(lot.etat()["etape"] == "correction", "même pause-quota.json (même id) en deux endroits : pas de seconde pause", lot)
    lot2 = Lot("journal-lanceur")
    debut(lot2)
    modifier(lambda m: m.update(journal_units=[f"{lot2.iso()} PAUSE-QUOTA : étape c1 non notée faite, arrêt propre ; reprise "
                                               f"illisible ; motif : You've hit your weekly limit · resets 7pm"]))
    lot2.avancer(30)
    lot2.veille()
    e = lot2.etat()
    verifier(e["etape"] == "pause-quota" and "T19:00:00" in e["pause"]["reprise"],
             "ligne PAUSE-QUOTA du lanceur (précédée de la date) reconnue, heure lue dans le motif", lot2)
    modifier(lambda m: m.update(journal_units=[]))
    lot3 = Lot("passe-prete")
    debut(lot3)
    modifier(lambda m: m.update(sessions={"dev": []}))
    lot3.modifier_etat(lambda e: e.update(etape="correction", tour="dev", depuis=lot3.iso(), dossier_lot=None))
    p = lot3.d / "base/cycles" / lot3.v / "passe-prete"
    p.write_text(lot3.iso())
    t = (lot3.t + dt.timedelta(minutes=1)).timestamp()
    os.utime(p, (t, t))
    lot3.avancer(20)
    lot3.veille()
    verifier(any("Réveil ciblé n°1" in r["message"] for r in lot3.reveils("dev")),
             "passe-prete du dossier du cycle : réveil ciblé de Dev (même sans --dossier-lot)", lot3)


@scenario
def s_budget_mac_reprise():
    """arrêt budget-mac, `reprise` sur décision de l'humain : le seuil est levé pour la période, la compilation part"""
    lot = Lot("budget-reprise")
    debut(lot)
    (lot.etat_ipad / "xcode-cloud" / "durees-builds.json").write_text(json.dumps({"b1@2027-01-01": 21 * 3600}))
    lot.modifier_etat(lambda e: e.update(etape="installation-validation", tour="veille", attente={},
                                         installation={"sha": "a" * 40, "lance": None, "installer": None, "relances": 0}))
    lot.veille()
    e = lot.etat()
    verifier(e["etape"] == "arret" and e["arret"]["motif"] == "budget-mac" and "lève le seuil" in e["arret"]["message"],
             "arrêt budget-mac, le message dit quelle commande lève le seuil", lot)
    lot.lancer("reprise", lot.v, "--decision", "Camille : compile quand même, je paie", par="dev")
    lot.noter_transition("arret", "installation-validation")
    lot.avancer(5)
    lot.veille()
    e = lot.etat()
    verifier(e["etape"] == "installation-validation" and len(monde().get("systemd_run", [])) == 1,
             "après la reprise : pas de ré-arrêt, compilation lancée", lot)


@scenario
def s_prevol_apres_livraison():
    """pré-vol après une livraison du relais (veilleur sur le merge de master) accepté ; vrai retard refusé"""
    wt = "5" * 40
    lot = Lot("prevol-livraison")
    modifier(lambda m: m.update(wt_head=wt) or m["compare"].update({
        f"develop...{wt}": {"status": "diverged", "ahead_by": 1, "behind_by": 1},
        f"{wt}...develop": {"status": "diverged", "ahead_by": 1, "behind_by": 1, "files": []}}))
    s = debut(lot)
    verifier("Cycle du lot M1.2.0 créé" in s, "veilleur sur le merge de master (diverged, aucun fichier de develop) : accepté", lot)
    lot2 = Lot("retard")
    modifier(lambda m: m.update(wt_head=wt) or m["compare"].update({
        f"develop...{wt}": {"status": "behind", "ahead_by": 0, "behind_by": 3},
        f"{wt}...develop": {"status": "ahead", "ahead_by": 3, "files": [{"filename": "ios/App/Vue.swift"}]}}))
    s = debut(lot2, attendu=2)
    verifier("en retard sur develop" in s and "fetch -q origin && git" in s,
             "vrai retard refusé, commande avec fetch avant le checkout", lot2)


@scenario
def s_reveil_rate_sans_gel():
    """4 réveils ratés : avis en DM, le banc continue, nouvel essai à 30 min"""
    lot = Lot("gateway")
    debut(lot)
    lot.pr(11, "feat/M120-lot-ios", "1" * 40)
    lot.lancer("passe", lot.v, "--vers", "relecteur", par="dev")
    lot.juge(11, 0)
    modifier(lambda m: m.update(gateway_en_panne=True))
    for _ in range(5):
        lot.avancer(2)
        lot.veille()
    verifier(any("impossible de réveiller relecteur" in x for x in monde().get("dm", [])), "4 essais ratés : avis en DM", lot)
    lot.installer("1" * 40)
    lot.avancer(2)
    lot.veille()
    verifier(["banc", "D"] in monde().get("file_ipad", []), "le lot n'est pas gelé : le banc avance (série en file)", lot)
    modifier(lambda m: m.update(gateway_en_panne=False))
    lot.avancer(31)
    lot.veille()
    verifier(len(lot.reveils("relecteur")) == 1, "nouvel essai du réveil à 30 min : Relecteur réveillée", lot)


@scenario
def s_avis_interrompu():
    """passage interrompu pendant l'envoi des avis : aucun avis en double"""
    lot = Lot("avis")
    debut(lot)
    lot.lancer("derogation-banc", lot.v, "--pr", "11", "--motif", "pas d'iPad cette semaine", "--source", "1.2", par="dev")
    lot.lancer("arret", lot.v, "--motif", "arbitrage", "--message", "choix à trancher", par="dev")
    lot.veille(extra={"CYCLE_MOBILE_PANNE": "pendant-avis"})
    lot.veille()
    lot.veille()
    a = monde().get("avis", [])
    verifier(sum("dérogation de banc pour #11" in x for x in a) == 1 and sum("⛔" in x for x in a) == 1,
             "chaque avis posté une fois (celui en cours d'envoi est abandonné, jamais rejoué)", lot)


@scenario
def s_pannes_au_milieu_du_passage():
    """panne juste après un effet (relance, bascule, file iPad, checkout) ou en début de passage : effet jamais rejoué"""
    lot = Lot("relance")
    debut(lot)
    lot.pr(11, "feat/M120-lot-ios", "1" * 40)
    lot.lancer("passe", lot.v, "--vers", "relecteur", par="dev")
    lot.juge(11, 1)
    lot.run(8, "1" * 40, conclusions={"quality": "failure", "android": "success", "sonar": "skipped"})
    modifier(lambda m: m.setdefault("logs", {}).__setitem__("8", "##[error] CI non lancée : verrou CI tenu"))
    lot.avancer(5)
    lot.veille(extra={"CYCLE_MOBILE_PANNE": "apres-effet"})
    lot.avancer(5)
    lot.veille()
    verifier(len(monde().get("relances", [])) == 1 and lot.etat()["etape"] == "correction",
             "panne après la relance : pas de 2e relance du même run", lot)
    lot = Lot("bascule")
    debut(lot)
    lot.pr(11, "feat/M120-lot-ios", "1" * 40, draft=False, labels=())
    lot.lancer("passe", lot.v, "--vers", "relecteur", par="dev")
    lot.avancer(11)
    lot.veille(extra={"CYCLE_MOBILE_PANNE": "apres-bascule"})
    lot.avancer(5)
    lot.veille()
    verifier(len([x for x in monde().get("evenements", []) if x["pr"] == 11]) == 2, "panne après la bascule : une seule bascule", lot)
    lot = Lot("file")
    jusqua_revue(lot)
    lot.avancer(10)
    lot.installer("1" * 40)
    lot.veille(extra={"CYCLE_MOBILE_PANNE": "apres-file"})
    lot.avancer(5)
    lot.veille()
    verifier(monde()["file_ipad"].count(["banc", "D"]) == 1, "panne après la mise en file : banc mis en file une fois", lot)
    lot = Lot("checkout")
    jusqua_revue(lot, fichiers=["docs/x.md"])
    verdict_merger(lot)
    modifier(lambda m: m.update(veilleur_ne_redemarre_pas=True))
    lot.avancer(3)
    lot.veille(extra={"CYCLE_MOBILE_PANNE": "apres-checkout"})
    av = lot.etat()["veilleur"]["avance"]
    verifier(av["etat"] == "checkout" and av["precedent"] == "c" * 40, "panne après le checkout : commit précédent déjà écrit", lot)
    for _ in range(2):
        lot.avancer(3)
        lot.veille()
    verifier(lot.etat()["veilleur"]["avance"]["etat"] == "echec" and monde()["wt_head"] == "c" * 40,
             "retour en arrière vers le VRAI commit précédent", lot)
    lot = Lot("debut")
    debut(lot)
    lot.pr(11, "feat/M120-lot-ios", "1" * 40, fichiers=["docs/a.md"])
    lot.lancer("passe", lot.v, "--vers", "relecteur", par="dev")
    lot.juge(11, 0)
    for _ in range(3):
        lot.avancer(2)
        lot.veille(extra={"CYCLE_MOBILE_PANNE": "debut"})
    verifier(lot.etat()["etape"] == "ci-pr" and not lot.reveils(), "panne en début de passage : rien d'écrit ni d'envoyé", lot)
    lot.veille()
    verifier(lot.etat()["etape"] == "revue" and len(lot.reveils("relecteur")) == 1, "panne levée : un seul réveil", lot)


@scenario
def s_parcours_propres_avance_refusee():
    """banc de release : parcours propres au lot, avance du veilleur refusée : jamais vert sans eux, avis au dev"""
    lot = Lot("propres")
    jusqua_revue(lot)
    lot.modifier_etat(lambda e: e["banc"]["prs"]["11"].update(etat="vert") or e["banc"].update(reportes=["propre-du-lot"]))
    modifier(lambda m: m.update(wt_sale=" M ios/outils/ipad_veilleur.py\n"))
    verdict_merger(lot)
    lot.avancer(5)
    lot.veille()
    rel = monde()["refs"][lot.rel]
    lot.run(900, rel, event="push")
    lot.avancer(5)
    lot.veille()
    verifier(lot.etat()["etape"] == "banc-release", "banc de release exigé (parcours propre au lot)", lot)
    lot.avancer(5)
    lot.installer(rel)
    lot.banc(rel)
    lot.parcours(["demarrage"])
    lot.veille()
    lot.avancer(5)
    lot.veille()
    verifier(lot.etat()["etape"] == "banc-release", "séries et parcours connus verts, parcours propre jamais joué : pas vert", lot)
    verifier(any("parcours propres au lot absents" in x and "--avancer" in x for x in monde().get("avis", [])),
             "avis à Dev : ranger le worktree et `ipad --avancer`, ou dérogation", lot)


@scenario
def s_trello_en_panne_au_verdict():
    """Trello en panne au verdict : merge et retour au dev faits, cartes déplacées au passage suivant"""
    lot = Lot("trello")
    jusqua_revue(lot, fichiers=["docs/x.md"])
    modifier(lambda m: m.update(trello_panne=True))
    verdict_merger(lot)
    verifier(lot.etat()["etape"] == "ci-release", "verdict --merger accepté, merge fait malgré Trello", lot)
    modifier(lambda m: m.update(trello_panne=False))
    lot.avancer(11)
    lot.veille()
    verifier(LISTE_DE[next(c for c in monde()["cartes"] if c["id"] == "k1")["idList"]] == "finished",
             "carte en Finished au passage suivant", lot)
    lot2 = Lot("trello-reprendre")
    jusqua_revue(lot2, fichiers=["docs/x.md"])
    modifier(lambda m: m.update(trello_panne=True))
    lot2.lancer("verdict", lot2.v, "--a-reprendre", "--bloquants", "1", "--non-bloquants", "0", "--cartes-ko", "1,2",
                "--rapport", rapport(lot2, "r1.md", "VERDICT: À REPRENDRE"), par="relecteur")
    verifier(lot2.etat()["etape"] == "correction", "verdict --a-reprendre accepté malgré Trello", lot2)
    modifier(lambda m: m.update(trello_panne=False))
    lot2.avancer(11)
    lot2.veille()
    verifier(LISTE_DE[next(c for c in monde()["cartes"] if c["id"] == "k1")["idList"]] == "wip", "carte refusée en WIP ensuite", lot2)


@scenario
def s_tete_bougee_en_revue_livraison():
    """tête de la PR de livraison poussée pendant la revue de l'écart : pas de merge, retour en ci-livraison"""
    lot = Lot("livraison")
    pm, pd = jusqua_ci_livraison(lot)
    compare_lot(lot, "master", ["f" * 40])
    modifier(lambda m: m["compare"].update({f"master...{'f' * 40}": {"status": "ahead"}}))
    lot.juge(pm["num"], 0)
    lot.avancer(5)
    lot.veille()
    verifier(lot.etat()["etape"] == "revue-livraison", "écart : revue-livraison", lot)
    modifier(lambda m: m["prs"][str(pm["num"])].update(sha="8" * 40))
    s = lot.lancer("merge", lot.v, "--pr", str(pm["num"]), par="relecteur", attendu=2)
    verifier("a bougé" in s and lot.etat()["etape"] == "ci-livraison" and
             not any(x["pr"] == pm["num"] for x in monde().get("merges", [])),
             "commit non revu : merge refusé, CI et contrôle rejoués", lot)


@scenario
def s_livraison_retenue_au_banc_release():
    """banc de release dont la PR vers master ne s'ouvre pas (intervention) : avis + réveil du dev, puis reprise"""
    lot = Lot("retenue")
    jusqua_revue(lot)
    lot.modifier_etat(lambda e: e["banc"]["prs"]["11"].update(etat="vert"))
    lot.lancer("intervention", lot.v, "--ajouter", "poser la clé ASC", par="dev")
    verdict_merger(lot)
    lot.run(900, monde()["refs"][lot.rel], event="push")
    for _ in range(2):
        lot.avancer(5)
        lot.veille()
    verifier(lot.etat()["etape"] == "banc-release" and any("banc de release retenu" in x for x in monde().get("avis", [])),
             "PR vers master refusée : avis (plus seulement le journal)", lot)
    verifier(any("Banc de release retenu" in r["message"] for r in lot.reveils("dev")), "Dev réveillé avec le motif", lot)
    verifier(any("ipad-veilleur.service : active" in x for x in monde().get("avis", [])), "état du veilleur dans l'avis iPad", lot)
    lot.lancer("intervention", lot.v, "--faite", "1", par="dev")
    lot.avancer(5)
    lot.veille()
    verifier(any(p["base"] == "master" and p["num"] >= 100 for p in monde()["prs"].values()),
             "cause levée : la PR vers master s'ouvre au passage suivant", lot)


@scenario
def s_juge():
    """un merge ne coûte qu'un jugement  ; jamais la copie de la tête d'une branche de travail"""
    lot = Lot("un-juge")
    jusqua_revue(lot, fichiers=["docs/x.md"])
    j0 = len(monde().get("jugements", []))
    verdict_merger(lot)
    verifier(lot.etat()["etape"] == "ci-release" and len(monde()["jugements"]) - j0 == 1,
             f"verdict --merger : un seul jugement ({len(monde()['jugements']) - j0})", lot)
    lot2 = Lot("tete")
    debut(lot2)
    modifier(lambda m: m.update(sans_juge_ci=["d" * 40]))
    lot2.pr(11, "feat/M120-lot-ios", "1" * 40)
    lot2.lancer("passe", lot2.v, "--vers", "relecteur", par="dev")
    lot2.juge(11, 0)
    lot2.avancer(5)
    lot2.veille()
    e = lot2.etat()
    verifier(e["etape"] == "ci-pr" and "1" * 40 not in monde().get("copies_ci", []) and
             "repli sur la tête refusé" in " ".join(e["attente"]["suivi"]),
             "base sans juge_ci.py, branche feat/ : le code de la tête n'est pas exécuté", lot2)
    verifier((lot2.d / "home/.cache/cycle-mobile").is_dir(), "cache sous ~/.cache/cycle-mobile", lot2)


@scenario
def s_trello_lent_borne():
    """Trello qui pend au rattrapage du début de passage : budget borné, report au passage suivant"""
    import time
    lot = Lot("trello-lent")
    jusqua_revue(lot, fichiers=["docs/x.md"])
    modifier(lambda m: m.update(trello_panne=True))
    verdict_merger(lot)
    lot.modifier_etat(lambda e: e.update(cartes_a_deplacer=(e.get("cartes_a_deplacer") or [])[:1] * 4))
    verifier(len(lot.etat()["cartes_a_deplacer"]) == 4, "quatre déplacements reportés (Trello en panne au verdict)", lot)
    modifier(lambda m: m.update(trello_panne=False, trello_lent=1.5))
    lot.avancer(11)
    t0 = time.monotonic()
    lot.veille(extra={"CYCLE_MOBILE_BUDGET_RATTRAPAGE_TRELLO_S": "3", "CYCLE_MOBILE_DELAI_RATTRAPAGE_TRELLO_S": "1"})
    duree = time.monotonic() - t0
    modifier(lambda m: m.update(trello_lent=0))
    e = lot.etat()
    verifier(duree < 20, f"passage borné malgré Trello qui pend ({duree:.1f} s ; sans borne : plus de 4 × 30 s)", lot)
    verifier("rattrapage arrêté (budget de 3 s épuisé" in lot.journal() and len(e.get("cartes_a_deplacer") or []) >= 1,
             "au-delà du budget : ligne au journal, déplacements gardés pour le passage suivant", lot)
    verifier(e["etape"] == "ci-release" and e.get("veille_derniere") != "", "état écrit, la veille de l'étape a eu lieu", lot)
    lot.avancer(11)
    lot.veille()
    verifier("Trello : déplacements reportés faits" in lot.journal() and not lot.etat().get("cartes_a_deplacer")
             and LISTE_DE[next(c for c in monde()["cartes"] if c["id"] == "k1")["idList"]] == "finished",
             "Trello revenu : déplacements faits au passage suivant", lot)


def ranger(**listes):
    """Déplace des cartes du faux tableau à la main : ranger(k1="waiting")."""
    modifier(lambda m: [c.update(idList=LISTES[listes[c["id"]]]) for c in m["cartes"] if c["id"] in listes])


def a_l_heure(lot, texte):
    """Heure écrite par l'outil (fuseau local) égale à l'horloge fictive du lot (UTC)."""
    return bool(texte) and dt.datetime.fromisoformat(texte) == lot.t


@scenario
def s_avancement_normal():
    """avancement : cartes faites / total, par liste, en dev, en arrêt et en pause-quota ; une lecture par passage"""
    lot = Lot("avancement", cartes=(1, 2, 3))
    debut(lot)
    verifier("avancement" not in lot.etat(), "pas d'avancement avant le premier passage", lot)
    ranger(k1="waiting", k2="finished")
    n0 = len(monde().get("trello_lectures", []))
    lot.avancer(5)
    avant = lot.etat()
    lot.veille()
    e, av = lot.etat(), lot.etat().get("avancement") or {}
    verifier(a_l_heure(lot, av.get("heure")) and av == {"heure": av["heure"], "faites": 2, "total": 3,
                    "par_liste": {"Work in progress": 1, "Waiting for review": 1, "Finished": 1},
                    "cartes": {"1": "waiting", "2": "finished", "3": "wip"}}, f"avancement 2/3, format du web ({av})", lot)
    verifier(len(monde().get("trello_lectures", [])) - n0 == 1, "une seule lecture de Trello par passage", lot)
    verifier(all(e[k] == avant[k] for k in ("etape", "tour", "depuis", "seq", "cartes")), "étape, main et cartes intactes", lot)
    ranger(k2="wip", k3="review")
    lot.lancer("arret", lot.v, "--motif", "autre", "--message", "x", par="dev")
    lot.avancer(5)
    lot.veille()
    av = lot.etat().get("avancement") or {}
    verifier(av.get("cartes") == {"1": "waiting", "2": "wip", "3": "review"} and av.get("faites") == 2,
             "lot arrêté : avancement tenu à jour, carte renvoyée en WIP dans le reste à faire", lot)
    lot.modifier_etat(lambda e: e.update(etape="pause-quota", tour=None, pause={
        "etape": "dev", "tour": "dev", "reprise": lot.iso(lot.t + dt.timedelta(hours=5)), "motif": "limite", "attente": None}))
    ranger(k2="waiting")
    lot.avancer(5)
    lot.veille()
    e = lot.etat()
    verifier(e["etape"] == "pause-quota" and (e.get("avancement") or {}).get("faites") == 3,
             "pause-quota : avancement tenu à jour, pause gardée", lot)
    lot.modifier_etat(lambda e: e.update(etape="livre", tour=None))
    n0 = len(monde().get("trello_lectures", []))
    lot.avancer(5)
    lot.veille()
    verifier(len(monde().get("trello_lectures", [])) == n0, "lot livré : Trello n'est plus lu", lot)


@scenario
def s_avancement_carte_annulee_reportee():
    """avancement : carte annulée, fermée ou reportée à une autre version hors du total ; elle y revient"""
    lot = Lot("avancement-hors", cartes=(1, 2, 3, 4))
    debut(lot)
    ranger(k1="waiting", k2="canceled")
    fermee = next(c for c in monde()["cartes"] if c["id"] == "k3")
    modifier(lambda m: m.update(cartes=[c for c in m["cartes"] if c["id"] != "k3"]))
    modifier(lambda m: next(c for c in m["cartes"] if c["id"] == "k4").update(name="[M1.3.0-iOS] 4. carte 4"))
    lot.avancer(5)
    lot.veille()
    e = lot.etat()
    av = e.get("avancement") or {}
    verifier((av.get("faites"), av.get("total")) == (1, 1) and av.get("par_liste") == {"Waiting for review": 1}
             and av.get("cartes") == {"1": "waiting", "2": "canceled", "3": "archived"},
             f"annulée et fermée hors du total, reportée hors du lot ({av})", lot)
    verifier([c["num"] for c in e["cartes"]] == [1, 2, 3] and "carte 4 sortie du lot" in lot.journal(),
             "carte renommée [M1.3.0-…] : sortie du lot, au journal", lot)
    modifier(lambda m: m["cartes"].append(fermee))
    modifier(lambda m: next(c for c in m["cartes"] if c["id"] == "k4").update(name="[M1.2.0-iOS] 4. carte 4"))
    lot.avancer(5)
    lot.veille()
    av = lot.etat().get("avancement") or {}
    verifier((av.get("faites"), av.get("total")) == (1, 3), "carte rouverte et carte rendue à la version : de retour", lot)


@scenario
def s_avancement_trello_en_panne():
    """avancement : Trello en panne, lent ou illisible : dernier compte gardé, erreur notée sans clé, passage intact"""
    import time
    lot = Lot("avancement-panne")
    debut(lot)
    ranger(k1="waiting")
    lot.avancer(5)
    lot.veille()
    bon = lot.etat().get("avancement") or {}
    cles = {"TRELLO_API_KEY": "CLESECRETE", "TRELLO_TOKEN": "JETONSECRET"}

    def pouls():
        return json.loads((lot.d / "base/cycles/.veille.json").read_text())
    modifier(lambda m: m.update(trello_panne=True))
    for _ in range(2):
        lot.avancer(5)
        lot.veille(extra=cles)
    av = lot.etat().get("avancement") or {}
    verifier(av.get("erreur") and {k: x for k, x in av.items() if k != "erreur"} == bon and bon.get("faites") == 1,
             f"dernier compte gardé avec son heure, erreur notée ({av})", lot)
    verifier(pouls()["erreurs"] == [] and a_l_heure(lot, pouls()["derniere"]), "aucune erreur de passage, pouls à l'heure", lot)
    verifier(lot.journal().count("avancement : lecture de Trello impossible") == 1, "une seule ligne au journal par panne", lot)
    modifier(lambda m: m.update(trello_panne=False, trello_lent=4))
    lot.avancer(5)
    t0 = time.monotonic()
    lot.veille(extra={**cles, "CYCLE_MOBILE_DELAI_AVANCEMENT_TRELLO_S": "0.5"})
    duree = time.monotonic() - t0
    modifier(lambda m: m.update(trello_lent=0))
    verifier(duree < 3.5 and (lot.etat().get("avancement") or {}).get("erreur"),
             f"Trello qui pend : un seul essai court ({duree:.1f} s)", lot)
    modifier(lambda m: m.update(trello_reponse={"message": "inattendu"}))
    lot.avancer(5)
    lot.veille(extra=cles)
    av = lot.etat().get("avancement") or {}
    verifier("illisible" in (av.get("erreur") or "") and av.get("faites") == 1 and pouls()["erreurs"] == [],
             "réponse inattendue : erreur d'affichage, passage intact", lot)
    tout = "".join(p.read_text() for p in (lot.d / "base").rglob("*") if p.is_file())
    verifier("CLESECRETE" not in tout and "JETONSECRET" not in tout, "aucune clé Trello dans l'état ni les journaux", lot)
    modifier(lambda m: m.pop("trello_reponse"))
    lot.avancer(5)
    lot.veille()
    av = lot.etat().get("avancement") or {}
    verifier("erreur" not in av and a_l_heure(lot, av.get("heure")), "Trello revenu : compte frais, erreur effacée", lot)


@scenario
def s_avancement_mode_essai():
    """avancement en --essai : lu et écrit dans etat.essai.json seulement, etat.json intact, journal marqué ESSAI"""
    lot = Lot("avancement-essai")
    debut(lot)
    ranger(k1="waiting")
    modifier(lambda m: next(c for c in m["cartes"] if c["id"] == "k2").update(name="[M1.3.0-iOS] 2. carte 2"))
    p = lot.d / "base/cycles/M1.2.0/etat.json"
    avant, j0, ecr0 = p.read_bytes(), lot.journal(), len(monde().get("trello_ecritures", []))
    lot.essai = True
    lot.avancer(5)
    lot.veille()
    essai = json.loads(p.with_name("etat.essai.json").read_text())
    verifier(p.read_bytes() == avant and len(monde().get("trello_ecritures", [])) == ecr0,
             "etat.json intact, aucune écriture Trello", lot)
    verifier((essai.get("avancement") or {}).get("faites") == 1 and essai["avancement"]["total"] == 1,
             "avancement dans etat.essai.json", lot)
    neuves = lot.journal()[len(j0):].splitlines()
    verifier(neuves and all(" ESSAI : " in x for x in neuves), f"lignes du journal marquées ESSAI ({neuves})", lot)


@scenario
def s_attente_banc_budget():
    """attente-banc, passage à court de temps : l'horloge de la CI n'est pas remise à zéro"""
    lot = Lot("horloge")
    jusqua_revue(lot, fichiers=["docs/x.md"])
    lot.juge(11, 1, "::error::PR 11 : aucun run de la PR n'a joué quality")
    verdict_merger(lot)
    d0 = lot.etat()["attente"].get("ci_depuis")
    verifier(lot.etat()["etape"] == "attente-banc" and d0, "attente-banc sur la CI, horloge posée", lot)
    for _ in range(3):
        lot.avancer(60)
        lot.veille(extra={"CYCLE_MOBILE_BUDGET_VEILLE_S": "0"})
    e = lot.etat()
    verifier(e["attente"].get("ci_depuis") == d0 and "budget de temps" in " ".join(e["attente"].get("raison") or []),
             "trois passages à court de temps : ci_depuis inchangé", lot)
    a0 = len(monde().get("avis", []))
    lot.avancer(10)
    lot.veille()
    verifier(any("J'attends encore" in x and "CI fraîche" in x for x in monde().get("avis", [])[a0:]),
             "plafond compté depuis la vraie entrée (3 h 10) : avis au passage suivant", lot)


@scenario
def s_avis_rate_garde():
    """avis raté puis passage tué sur l'avis suivant : le raté reste en file (compteur), 3 essais au plus"""
    lot = Lot("avis-rate")
    debut(lot)
    lot.lancer("derogation-banc", lot.v, "--pr", "11", "--motif", "pas d'iPad cette semaine", "--source", "1.2", par="dev")
    lot.lancer("arret", lot.v, "--motif", "arbitrage", "--message", "choix à trancher", par="dev")
    file0 = [x["texte"] for x in lot.etat().get("avis_en_attente") or []]
    premier = "dérogation de banc pour #11" if "dérogation de banc pour #11" in file0[0] else "⛔"
    modifier(lambda m: m.update(avis_en_panne=premier))
    lot.veille(extra={"CYCLE_MOBILE_PANNE": "avant-envoi-2"})
    f = lot.etat().get("avis_en_attente") or []
    verifier(len(f) == 2 and premier in f[0]["texte"] and f[0]["essais"] == 1 and not f[0].get("envoi")
             and f[1].get("envoi"), "état écrit avant l'envoi suivant : avis raté gardé (1 essai), suivant marqué", lot)
    lot.avancer(5)
    lot.veille()
    modifier(lambda m: m.update(avis_en_panne=None))
    lot.avancer(5)
    lot.veille()
    m = monde()
    verifier(sum(premier in x for x in m.get("avis_rates", [])) == 2 and sum(premier in x for x in m.get("avis", [])) == 1,
             "avis raté deux fois puis posté une fois : jamais perdu, jamais en double", lot)
    verifier("avis abandonné (passage interrompu pendant son envoi)" in lot.journal(), "avis tué pendant l'envoi : abandonné", lot)
    lot2 = Lot("avis-plafond")
    debut(lot2)
    lot2.lancer("arret", lot2.v, "--motif", "arbitrage", "--message", "choix à trancher", par="dev")
    modifier(lambda m: m.update(avis_en_panne="⛔", avis_rates=[]))
    for _ in range(5):
        lot2.avancer(5)
        lot2.veille()
    modifier(lambda m: m.update(avis_en_panne=None))
    verifier(sum("⛔" in x for x in monde().get("avis_rates", [])) == 3 and "avis abandonné après 3 essais" in lot2.journal()
             and not lot2.etat().get("avis_en_attente"), "avis toujours raté : 3 essais, puis abandon noté au journal", lot2)


@scenario
def s_budget_avant_merge_livraison():
    """ci-livraison à court de temps : pas de merge commencé, merge au passage suivant"""
    lot = Lot("livraison-budget")
    pm, pd = jusqua_ci_livraison(lot)
    rel = monde()["refs"][lot.rel]
    for base in ("master", "develop"):
        compare_lot(lot, base, [rel])
    lot.juge(pm["num"], 0)
    lot.avancer(5)
    lot.veille(extra={"CYCLE_MOBILE_BUDGET_VEILLE_S": "0"})
    e = lot.etat()
    verifier(e["etape"] == "ci-livraison" and not any(x["pr"] == pm["num"] for x in monde().get("merges", []))
             and "budget de temps" in " ".join(e["attente"].get("suivi") or []),
             "budget épuisé après le jugement : pas de merge, raison au suivi", lot)
    lot.avancer(5)
    lot.veille()
    verifier(any(x["pr"] == pm["num"] for x in monde().get("merges", [])), "merge au passage suivant", lot)


@scenario
def s_prefixe_sans_ambiguite():
    """préfixe : M1.11.1 et M1.1.11 ne donnent plus le même préfixe (m1-11-1, m1-1-11) ; M1.2.0 reste m120"""
    vus = {}
    for v in ("M1.11.1", "M1.1.11"):
        lot = Lot(f"prefixe-{v}", version=v)
        debut(lot)
        vus[v] = lot.etat()["prefixe"]
    verifier(vus == {"M1.11.1": "m1-11-1", "M1.1.11": "m1-1-11"}, f"préfixes distincts : {vus}")
    modifier(lambda m: m.update(appels_journalctl=[]))
    lot.avancer(5)
    lot.veille()
    a = [x for c in monde().get("appels_journalctl", []) for x in c]
    verifier("dev-m1-1-11-*" in a and "dev-m1-1-11r*" in a and not any(x.endswith("m1-1-11*") for x in a),
             f"journal units du lot seulement (pas « dev-m1-1-11* », qui prendrait m1-1-111…) ; {a[:6]}", lot)
    lot = Lot("prefixe-units", version="M1.11.1")
    r = subprocess.run([sys.executable, "-I", "-c", r"""
import importlib.machinery, importlib.util, sys
ld = importlib.machinery.SourceFileLoader("cm", sys.argv[1]); s = importlib.util.spec_from_loader("cm", ld)
m = importlib.util.module_from_spec(s); ld.exec_module(m)
import re
p = m.prefixe_de("M1.11.1")
motif = re.compile(rf"^dev-{re.escape(p)}([^0-9]|$)")
print(m.prefixe_de("M1.2.0"), p, bool(motif.match("dev-m1-11-1-impl.service")), bool(motif.match("dev-m1-11-1r1-impl.service")),
      bool(motif.match("dev-m1-11-11-impl.service")))
""", str(OUTIL)], capture_output=True, text=True, env=lot.env(), timeout=60)
    verifier(r.stdout.split() == ["m120", "m1-11-1", "True", "True", "False"],
             f"m120 inchangé ; units du lot m1-11-1 (et reprise r1) vues, pas celles de m1-11-11 ({r.stdout.strip() or r.stderr[-200:]})")


@scenario
def s_parcours_modifies_au_banc_release():
    """parcours modifiés : un JSON commun/scenarios changé par le lot est rejoué au banc de release"""
    lot = Lot("parcours-modifies")
    jusqua_revue(lot)
    lot.modifier_etat(lambda e: e["banc"]["prs"]["11"].update(etat="vert"))
    verdict_merger(lot)
    rel = monde()["refs"][lot.rel]
    modifier(lambda m: m["compare"].update({f"develop...{rel}": {"status": "ahead", "files": [
        {"filename": "commun/scenarios/rotation.json", "status": "modified"},
        {"filename": "commun/scenarios/vieux.json", "status": "removed"},
        {"filename": "ios/App/Vue.swift", "status": "modified"}]}}))
    lot.avancer(5)
    lot.veille()
    lot.run(900, rel, event="push")
    lot.avancer(5)
    lot.veille()
    e = lot.etat()
    x = (e.get("banc") or {}).get("release") or {}
    verifier(e["etape"] == "banc-release" and "rotation" in (x.get("parcours") or []) and "vieux" not in x.get("parcours"),
             f"banc de release : parcours déclarés + parcours modifiés ({x.get('parcours')})", lot)
    verifier("parcours modifiés par le lot, rejoués au banc de release : rotation" in lot.journal(), "noté au journal", lot)
    for _ in range(2):
        lot.avancer(5)
        lot.veille()
    lot.installer(rel)
    lot.banc(rel)
    lot.parcours(["demarrage"])
    lot.veille()
    lot.avancer(5)
    lot.veille()
    verifier(lot.etat()["etape"] == "banc-release", "parcours modifié pas encore joué : pas vert", lot)
    lot.avancer(1)
    lot.parcours(["rotation"])
    lot.veille()
    lot.avancer(5)
    lot.veille()
    verifier(lot.etat()["etape"] == "ci-livraison", "parcours modifié joué vert : livraison", lot)
    verifier(any(a[:2] == ["parcours", "demarrage,rotation"] or (a[0] == "parcours" and "rotation" in a[1])
                 for a in monde().get("file_ipad", [])), "rotation mis en file du veilleur", lot)


@scenario
def s_uitests_hors_voie_courte():
    """voie courte : un correctif qui ne touche que l'UITest (runner du banc) n'est PAS en voie courte"""
    lot = Lot("uitests")
    jusqua_revue(lot)
    lot.modifier_etat(lambda e: e["banc"]["prs"]["11"].update(etat="vert"))
    verdict_merger(lot)
    rel = monde()["refs"]["release/1.2.0"]
    lot.run(600, rel, event="push", conclusions={"quality": "failure", "android": "success", "sonar": "skipped"})
    lot.avancer(5)
    lot.veille()
    verifier(lot.etat()["etape"] == "correction", "rouge de la release : correction", lot)
    lot.pr(20, "fix/M120-uitest", "6" * 40, fichiers=["ios/App/UITests/ParcoursUITests.swift", "docs/banc.md"],
           labels=(), draft=False)
    lot.lancer("passe", lot.v, "--vers", "relecteur", par="dev")
    e = lot.etat()
    verifier(e["etape"] == "ci-pr" and not e["attente"]["voie_courte"], "UITests/ : voie normale (banc, compteur)", lot)


@scenario
def s_transitions_restantes():
    """transitions du code sans scénario avant la revue : diagnostic, revue-livraison, merge-lot, arrêts, banc-release"""
    lot = Lot("t-diagnostic")
    debut(lot)
    lot.modifier_etat(lambda e: e.update(etape="diagnostic", tour="dev"))
    lot.pr(30, "fix/Mm120-x", "3" * 40, labels=(), draft=False)
    lot.lancer("passe", lot.v, "--vers", "relecteur", par="dev")
    lot.noter_transition("diagnostic", "ci-pr")
    lot = Lot("t-revue-livraison")
    pm, pd = jusqua_ci_livraison(lot)
    compare_lot(lot, "master", ["f" * 40])
    modifier(lambda m: m["compare"].update({f"master...{'f' * 40}": {"status": "ahead"}}))
    lot.juge(pm["num"], 0)
    lot.avancer(5)
    lot.veille()
    lot.lancer("verdict", lot.v, "--a-reprendre", "--bloquants", "1", "--rapport",
               rapport(lot, "rl.md", "VERDICT: À REPRENDRE"), par="relecteur")
    lot.noter_transition("revue-livraison", "correction")
    lot = Lot("t-merge-refuse-veille")
    jusqua_revue(lot)
    verdict_merger(lot)
    modifier(lambda m: m.update(merge_refuse=True))
    banc_vert_sur(lot, "1" * 40)
    lot.noter_transition("attente-banc", "merge-lot")
    modifier(lambda m: m.update(merge_refuse=False))
    lot = Lot("t-ci-release-arret")
    jusqua_revue(lot, fichiers=["docs/x.md"])
    verdict_merger(lot)
    for _ in range(2):
        lot.avancer(190)
        lot.veille()
    lot.noter_transition("ci-release", "arret")
    lot = Lot("t-livraison-conflit")
    pm, pd = jusqua_ci_livraison(lot)
    lot.juge(pm["num"], 0)
    modifier(lambda m: m["prs"][str(pm["num"])].update(mergeable="CONFLICTING"))
    lot.avancer(5)
    lot.veille()
    lot.noter_transition("ci-livraison", "livraison")
    lot = Lot("t-livraison-arret")
    jusqua_ci_livraison(lot)
    for _ in range(3):
        lot.avancer(130)
        lot.veille()
    lot.noter_transition("ci-livraison", "arret")
    lot = Lot("t-banc-release")
    jusqua_revue(lot)
    lot.modifier_etat(lambda e: e["banc"]["prs"]["11"].update(etat="vert"))
    verdict_merger(lot)
    lot.run(900, monde()["refs"][lot.rel], event="push")
    lot.avancer(5)
    lot.veille()
    lot.avancer(5)
    lot.veille()
    modifier(lambda m: m["refs"].update({lot.rel: "9" * 40}))
    lot.avancer(5)
    lot.veille()
    lot.noter_transition("banc-release", "ci-release")
    lot.run(901, "9" * 40, event="push")
    lot.avancer(5)
    lot.veille()
    lot.avancer(5)
    lot.installer("9" * 40)
    lot.veille()
    lot.avancer(5)
    lot.banc("9" * 40, vert=False)
    lot.veille()
    lot.noter_transition("banc-release", "correction")


# ---------------------------------------------------------------- transitions exigées (table des étapes)

# Transitions que le code peut produire (relevées dans chaque appel de changer_etape), toutes exigées dans les
# historiques des lots joués. Non exigées : les retours d'une pause-quota ou d'une reprise
# vers chacune des étapes possibles (mêmes fonctions : quelques cas représentatifs sont exigés), et les
# boucles sur soi-même (merge-lot -> merge-lot, livraison -> livraison).
TRANSITIONS_ATTENDUES = {
    (None, "dev"), ("dev", "ci-pr"), ("correction", "ci-pr"), ("diagnostic", "ci-pr"),
    ("ci-pr", "revue"), ("ci-pr", "correction"), ("ci-pr", "arret"),
    ("revue", "correction"), ("revue", "attente-banc"), ("revue", "ci-release"), ("revue", "merge-lot"),
    ("revue", "arret"), ("revue", "ci-pr"), ("revue", "pause-quota"),
    ("attente-banc", "ci-release"), ("attente-banc", "ci-pr"), ("attente-banc", "correction"),
    ("attente-banc", "merge-lot"), ("attente-banc", "arret"), ("merge-lot", "ci-release"),
    ("ci-release", "banc-release"), ("ci-release", "ci-livraison"), ("ci-release", "livraison"),
    ("ci-release", "correction"), ("ci-release", "arret"),
    ("banc-release", "ci-livraison"), ("banc-release", "ci-release"), ("banc-release", "correction"),
    ("ci-livraison", "installation-validation"), ("ci-livraison", "revue-livraison"), ("ci-livraison", "diagnostic"),
    ("ci-livraison", "livraison"), ("ci-livraison", "arret"),
    ("revue-livraison", "ci-livraison"), ("revue-livraison", "correction"), ("livraison", "ci-livraison"),
    ("diagnostic", "ci-livraison"), ("diagnostic", "installation-validation"),
    ("installation-validation", "liste-validation"), ("installation-validation", "diagnostic"),
    ("installation-validation", "arret"), ("liste-validation", "validation-ipad"),
    ("validation-ipad", "validation-ipad"), ("validation-ipad", "livre"), ("validation-ipad", "correction"),
    ("correction", "ci-release"), ("dev", "pause-quota"), ("correction", "pause-quota"), ("pause-quota", "dev"),
    ("pause-quota", "revue"), ("pause-quota", "correction"),
    ("arret", "ci-pr"), ("arret", "correction"), ("arret", "dev"), ("arret", "abandonne"), ("arret", "attente-banc"),
    ("arret", "installation-validation"),
}


def relever_transitions():
    """transitions couvertes = celles de etat["historique"] de chaque lot joué."""
    for p in sorted({x.d for x in LOTS}):
        for f in (p / "base/cycles").glob("*/etat.json"):
            try:
                for h in json.loads(f.read_text()).get("historique") or []:
                    TRANSITIONS.add((h["de"], h["vers"]))
            except (OSError, ValueError):
                pass


def main_parallele():
    """-j N : N tranches des scénarios, chacune dans son processus et son dossier temporaire ; les transitions exigées
    sont vérifiées sur la réunion des tranches."""
    args = [x for i, x in enumerate(sys.argv[1:], 1) if x != "-j" and sys.argv[i - 1] != "-j"]
    RACINE.mkdir(exist_ok=True)
    fichiers = [RACINE / f"transitions-{i}.json" for i in range(PARALLELE)]
    procs = [subprocess.Popen([sys.executable, "-I", __file__, *args, "--tranche", f"{i}/{PARALLELE}:{f}"],
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True) for i, f in enumerate(fichiers)]
    for p in procs:
        sortie = p.communicate()[0]
        print(sortie, end="")
        if p.returncode != 0:
            ECHECS.append(f"une tranche est rouge (code {p.returncode}), voir plus haut")
    for f in fichiers:
        if f.is_file():
            TRANSITIONS.update(tuple(x) for x in json.loads(f.read_text()))


def main():
    if PARALLELE > 1:
        main_parallele()
        bilan()
        return
    BIN.mkdir(parents=True)
    for nom, texte in (("gh", FAUX_GH), ("openclaw", FAUX_OPENCLAW), ("systemctl", FAUX_SYSTEMCTL),
                       ("journalctl", FAUX_JOURNALCTL), ("git", FAUX_GIT), ("systemd-run", FAUX_SYSTEMD_RUN)):
        ecrire_faux(nom, texte)
    i, _, reste = (TRANCHE or "0/1:").partition("/")
    n, _, vers = reste.partition(":")
    for s in SCENARIOS[int(i)::int(n)]:
        if FILTRE and FILTRE not in s.__doc__ and FILTRE not in s.__name__:
            continue
        n = len(ECHECS)
        print(f"- {s.__doc__.strip()}")
        try:
            s()
        except Exception as e:  # noqa: BLE001
            import traceback
            ECHECS.append(f"[{s.__name__}] exception du banc : {type(e).__name__} : {e}\n{traceback.format_exc()[-1500:]}")
        if len(ECHECS) > n:
            print(f"  ÉCHEC ({len(ECHECS) - n})")
    relever_transitions()
    if vers:
        Path(vers).write_text(json.dumps(sorted(TRANSITIONS, key=str)))
    bilan()


def bilan():
    if not FILTRE and not TRANCHE:
        manquantes = TRANSITIONS_ATTENDUES - TRANSITIONS
        if manquantes:
            ECHECS.append("transitions non couvertes : " + ", ".join(f"{a}->{b}" for a, b in sorted(manquantes, key=str)))
    SERVEUR.shutdown()
    if ECHECS:
        print(f"\n{len(ECHECS)} ÉCHEC(S) :")
        for x in ECHECS:
            print(" * " + x.replace("\n", "\n   "))
        print(f"(dossier gardé : {RACINE})")
        sys.exit(1)
    shutil.rmtree(RACINE, ignore_errors=True)
    if TRANCHE:
        print(f"tranche {TRANCHE.split(':')[0]} : rien de rouge")
        return
    hors = sorted(TRANSITIONS - TRANSITIONS_ATTENDUES, key=str)
    print(f"\nTOUT PASSE ({len(SCENARIOS)} scénarios, {len(TRANSITIONS_ATTENDUES)} transitions exigées toutes relevées dans "
          f"les historiques ; {len(TRANSITIONS)} transitions relevées en tout"
          + (f", dont hors table : {', '.join(f'{a}->{b}' for a, b in hors)}" if hors else "") + ")")


if __name__ == "__main__":
    main()
