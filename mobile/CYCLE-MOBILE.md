# Cycle de lot mobile (`cycle-mobile`)

Le cycle d'un lot `M<x.y.z>` d'une application mobile (iOS, Android, code commun), entre un développeur, un relecteur
et un **veilleur** : un service qui joue les essais sur un iPad branché de temps en temps. Le cycle web (`cycle-lot`)
n'est pas concerné : `cycle-mobile` refuse une version web (`1.0.0`), et `cycle-lot` ne voit jamais un lot `M…`.

## Principes

- **Un lot a un état** : `mobile/cycles/M<v>/etat.json`, avec `journal.log` et `.verrou`. L'état est mis sur disque
  (fsync) à chaque écriture ; l'état précédent reste dans `etat.json.prec`, et le fil du lot dans `fil.json` (écrit une
  fois par `debut`).
- **Les commandes ne réveillent personne.** Elles écrivent l'état. C'est le relais qui réveille : il écrit l'état
  d'abord, puis il envoie (planifier → écrire → exécuter). Un plantage ne réveille donc jamais en boucle.
- **Aucun agent n'en attend un autre.** Les attentes (CI, iPad, Xcode Cloud) sont tenues par le relais
  `cycle-mobile-relais.timer`, qui passe toutes les 2 min.
- **Juge de CI unique** : le script `outils.juge_ci` du dépôt, exécuté depuis la copie de la **base** de la PR (une PR ne
  peut pas assouplir son propre juge). Il est complété par deux gardes : `MERGEABLE`, et une tête inchangée entre le
  jugement et l'action. Le run doit aussi être postérieur au dernier commit de la base.
- **Le veilleur est le seul acteur sur l'iPad.** Le relais écrit dans sa file par `outils.file_ipad` et lit son dossier
  d'état. Il ne prend jamais le verrou de l'iPad ; il ne fait que l'essai `flock -n` avant d'avancer le worktree.
- **Économie de compilations sur machine Apple** :
  - jamais de close/reopen ;
  - pendant les passes, la PR est en brouillon avec l'étiquette `ci-en-pause` ;
  - au `passe`, le relais retire l'étiquette par l'API puis rend la PR prête. L'événement `ready_for_review` lance
    toute la CI et une seule compilation ;
  - relance ciblée unique si aucun run n'a joué la tête : brouillon puis prête ;
  - avis à 80 % des heures de la période.
- **Noms** : préfixe des units `m120` pour `M1.2.0` (chiffres collés quand chaque composant tient en un chiffre),
  `m1-11-1` pour `M1.11.1` (joints par des tirets sinon : `M1.11.1` et `M1.1.11` ne se confondent pas). Units
  `<dev>-<préfixe>-impl|fin|pre`, passes `<dev>-<préfixe>-p-<étape>` (liées à l'unit du lanceur : `BindsTo`/`After`,
  elles s'arrêtent avec lui), revue `<relecteur>-<préfixe>-rev…`. Branches des voies : `feat/M120-lot-ios|commun|android`
  (`feat/M1-11-1-lot-…`) ; une reprise `m120r1` garde la branche du lot.
- **Preuves rattachées au commit.**
  - Un banc compte si `banc-verdict.json` porte la tête, ou un commit de même empreinte de périmètre.
  - Un parcours sans `commit` compte s'il est rattaché à la tête par les installations vues. Sinon il est « ambigu »,
    et ambigu n'est pas vert.
- **Mode essai** (`cycle-mobile --essai …` ou `CYCLE_MOBILE_ESSAI=1`) : les vrais lecteurs, aucune écriture. Chaque
  action devient `ESSAI : …` au journal, et l'état qui aurait été écrit va dans `etat.essai.json`.

## Les étapes

| Étape | Main (plafond) | Ce qui se passe | Sortie |
|---|---|---|---|
| `dev` | dev (16 h) | `run-lot-mobile.sh <lot> pre\|impl\|fin` | `passe --vers <relecteur>` → `ci-pr` |
| `ci-pr` | relais (3 h) | Juge sur chaque PR, au plus toutes les 4 min. Rouge sans rapport au code : une relance par run. Pas de run : une bascule brouillon → prête | tout vert → `revue` et banc ; rouge ou conflit → `correction` ; double plafond → `arret` |
| `revue` | relecteur (6 h) | Banc en parallèle : suivre la branche, installation vue, séries et parcours en file | `verdict --merger` → merge (`ci-release`), ou `attente-banc`, ou `merge-lot` si GitHub refuse ; `--a-reprendre` → `correction` ; dernier aller-retour permis → `arret` ; banc rouge → `correction` ; tête poussée → `ci-pr` |
| `attente-banc` | relais (iPad : jamais d'arrêt tant qu'un banc exigé n'est pas fini ; CI : 3 h) | Merge mécanique au banc vert, sur la tête épinglée, juge rejoué, CI fraîche | merges faits → `ci-release` ; banc rouge, conflit ou PR fermée → `correction` ; tête bougée → `ci-pr` ; merge refusé par GitHub → `merge-lot` ; bancs finis mais CI sans vert : avis à 3 h, `arret` à 6 h |
| `merge-lot` | relecteur (2 h) | Merge refusé par GitHub | `merge --pr N` |
| `correction` | dev (10 h) | Mêmes PR, ou nouvelles PR après le merge. Contre-relecture exigée après une revue ; voie courte (CI, tests, doc ; jamais le runner UITests du banc) sans banc et hors compteur | `passe` → `ci-pr` ; après un rouge de la release : `attendre-ci` → `ci-release` |
| `ci-release` | relais (3 h) | Commit de release (`fichiers_version`), puis run `push` : `depot.jobs_requis_push` | banc exigé → `banc-release` ; sinon → `ci-livraison` ; rouge → `correction` (diagnostic écrit au 3e rouge) |
| `banc-release` | relais (iPad) | PR de livraison ouvertes d'abord, puis banc et tous les parcours du lot sur la tête de la release, y compris ceux dont le fichier est ajouté ou modifié par le lot. Parcours que le worktree du veilleur ne connaît pas encore : jamais vert, avis au dev (`ipad --avancer` ou dérogation) | vert ou dérogation → `ci-livraison` ; rouge → `correction` ; release bougée → `ci-release` |
| `ci-livraison` | relais (3 h) | PR vers `master` jugée, contrôle de contenu, merge ; dispatch du workflow ; PR vers `develop` jugée et mergée. Une PR de livraison déjà mergée n'est reprise que si la release n'a rien de plus que sa base ; sinon une PR neuve est ouverte | les deux mergées → `installation-validation` ; écart → `revue-livraison` ; rouge → `diagnostic` ; retenue ou conflit → `livraison` ; double plafond → `arret` |
| `livraison` | dev (2 h) | Intervention ou réglage ouvert, conflit, ouverture impossible | `attendre-ci` |
| `revue-livraison` | relecteur (4 h) | Commits hors du lot revu | `merge --pr N` (tête bougée : refus, retour en `ci-livraison`) ou `verdict --a-reprendre` → `correction` |
| `diagnostic` | dev (4 h) | Rouge de la CI de livraison ou de la compilation sur `master` | `attendre-ci`, ou `passe` |
| `installation-validation` | relais (iPad) | `outils.compiler_ipa` sur la tête de `master`, dans une unit à part (un build par commit), puis mise en file de l'installation | installée → `liste-validation` ; build rouge → `diagnostic` ; budget dépassé → `arret` (`budget-mac`) |
| `liste-validation` | dev (3 h) | Liste des parcours de validation | `passe --etape validation-ipad --fichier … --parcours …` |
| `validation-ipad` | relais, puis relecteur (6 h) | Parcours sur la tête de `master` | `validation --ok` → `livre` ; `--ko --bloquant` → `correction` |
| `pause-quota` | — | Limite de Claude atteinte : un seul avis, aucun réveil. Heure illisible : +1 h, puis la limite est recherchée de nouveau avant de réveiller l'agent | à l'heure + 5 min, ou `reprise` |
| `arret` | humain | Avis dans le fil et en message direct, rappel toutes les 2 h (5 fois) | `reprise [--etape …] [--rallonge]` ; `--etape abandonne` |

Les étapes qui attendent l'iPad ne s'arrêtent jamais : personne ne sait quand il sera branché. Un avis « iPad attendu »
part à l'ouverture, puis un rappel toutes les 48 h ; il dit si le service du veilleur n'est pas actif. On en sort par le
banc, une dérogation écrite de l'humain, `ipad --rejouer` ou un arrêt.

Les étapes tenues par un agent ne s'arrêtent jamais d'elles-mêmes : au plafond, un avis « travaille encore » si un job
tourne ; sans signe de vie, 2 relances puis l'alerte à l'humain.

Le relais avance le worktree du veilleur après `merge-lot` et après la livraison, quand le verrou de l'iPad est libre et
qu'aucune session n'est en cours : `fetch`, `checkout --detach`, redémarrage du service, contrôle au passage suivant ;
en cas d'échec, retour au commit précédent. Worktree sale : refus, avis, le cycle continue (`ipad --avancer` après
rangement).

## Commandes

| Commande | Qui | Effet |
|---|---|---|
| `debut M<v> --session-key <clé> [--dossier-lot D]` | dev, sur demande de l'humain | Pré-vol (gh, veilleur, runners, disque, autre lot), branche de release, cartes en Work in progress |
| `passe M<v> --vers <relecteur> [--banc S,D] [--parcours a,b] [--contre-relecture F]` | dev | Libère la CI des PR, puis la revue |
| `passe M<v> --vers <relecteur> --etape validation-ipad --fichier F --parcours a,b` | dev | Parcours de validation en file |
| `verdict M<v> --merger\|--a-reprendre --rapport F [--bloquants N] [--non-bloquants N] [--cartes-ok …] [--cartes-ko …]` | relecteur | Fin de revue. Le rapport finit par une ligne `VERDICT: …`, sinon la revue est tenue pour avortée |
| `merge M<v> --pr N` | relecteur | Merge gardé, après un refus ou un écart de livraison |
| `derogation-banc M<v> --pr N\|release --motif … --source …` | sur décision écrite de l'humain | Le merge n'attend plus le banc |
| `ipad M<v> --etat \| --rejouer a,b \| --avancer` | tous | État de l'iPad, parcours rejoués, worktree du veilleur |
| `validation M<v> --ok\|--ko --rapport F [--bloquant]` | relecteur | Fin de la validation |
| `attendre-ci M<v> [--message …]` | dev, relecteur | Rend l'attente au relais |
| `carte-bug`, `carte-report` `--titre … --appli … --gravite … --description-fichier F` | relecteur | Carte `[M<suivante>-Fix-<Appli>]` en Not Ready |
| `intervention`, `reglage`, `arret`, `reprise`, `etat [--json]` | | Comme `cycle-lot` |
| `veille` | le timer | Un passage du relais |

Codes de sortie : 0 ok, 2 refus (le message dit quoi faire), 1 erreur (réseau, GitHub, Trello : réessayer).

**Règle de revue.** `max_aller_retours` (5) verdicts À REPRENDRE au plus. Avant la revue `revue_report_non_bloquants`
(2), tout se corrige ; à partir d'elle, seul un point bloquant renvoie le lot et chaque point non bloquant devient une
carte.

**Trello.** Cartes `[M<v>-<Appli>] <n>. <titre>`, listes de `cycle-lot`. Work in progress au `debut`, Waiting for review
dès que la passe d'une carte est poussée, Under review à l'entrée en revue, Finished ou de nouveau Work in progress au
verdict. Renommer une carte vers une autre version la sort du lot. Un Trello en panne ne retient jamais un lot : les
déplacements sont refaits par le relais, dans un budget borné. L'état porte `avancement` (cartes faites, total, compte
par liste), au même format que `cycle-lot`, pour un tableau de bord.

## Le lanceur : `run-lot-mobile.sh`

```
run-lot-mobile.sh <dossier-du-lot> pre|impl|fin|etat
```

Une carte = une passe Claude Code, dans sa propre unit. Trois voies au plus, chacune avec son worktree, sa branche et sa
PR : A = iOS, B = commun, C = Android (ou `APPLI_C`). `impl` joue les étapes d'`etapes.txt` ; `fin` joue, par voie, une
passe de relecture, la partie mécanique (`fin-mecanique.sh` avec la liste `mobile/fin-mecanique-<appli>.txt`) et, s'il y
a du rouge, `MAX_CORRECTIONS_FIN` (2) passes de correction au plus. Exemple de dossier de lot :
[`exemple-lot-mobile/`](../exemple-lot-mobile).

Il partage avec `run-lot.sh` le fichier `run-lot.conf`, les créneaux et les verrous mécaniques (`slots/`) : un lot web et
un lot mobile peuvent tourner ensemble sans dépasser `MAX_VOIES` passes. Deux marques parlent au relais :
`pause-quota.json` (limite de Claude, avec l'heure de reprise) et `passe-prete` (`fin` verte), dans le dossier du lot et
dans celui du cycle.

## Installation

1. Copier [`cycle-mobile.example.json`](../cycle-mobile.example.json) en `cycle-mobile.json` et le remplir ; compléter
   `run-lot.conf` (section « Lots mobiles » de [`run-lot.example.conf`](../run-lot.example.conf)).
2. Adapter les listes `mobile/fin-mecanique-{ios,commun,android}.txt` aux commandes de la CI du dépôt.
3. Fournir les programmes décrits dans « Interfaces à fournir ».
4. `ln -s ~/agentic-dev/cycle-mobile ~/.local/bin/cycle-mobile`, puis copier
   `systemd/cycle-mobile-relais.{service,timer}` dans `~/.config/systemd/user/`, adapter le chemin et activer le timer.
5. Vérifier à blanc : `cycle-mobile --essai veille`.

## Configuration

`cycle-mobile.json`, ou le fichier désigné par `CYCLE_MOBILE_CONFIG`. `humain`, `agents`, `openclaw_bin`, `trello`,
`slack_archives`, `etiquette_pause`, `max_voie_courte` et `motif_voie_courte` ont le sens qu'ils ont dans `cycle-lot.json`.

| Clé | Défaut | Rôle |
|---|---|---|
| `depot.github`, `depot.workflow` | —, `mobile.yml` | Le dépôt de l'application et son workflow de CI |
| `depot.entree_dispatch` | `projet=release` | Entrée du `workflow_dispatch` qui rejoue la CI de la release pour la PR vers `develop` ; vide : aucune |
| `depot.jobs_requis_push` | `quality`, `android`, `sonar` | Jobs qui doivent être verts sur le push de la release |
| `depot.job_principal` | `quality` | Job sans lequel un run n'a pas joué la tête |
| `depot.etapes_gate` | `{}` | `{job: étape}` : étape à vérifier en plus du job |
| `depot.motif_check_xcode` | `PR et release` | Morceau du nom des check-runs de compilation exigés |
| `outils.*` | voir le modèle | Chemins, dans le dépôt, des programmes et du dossier des parcours |
| `veilleur.service`, `.worktree`, `.etat`, `.verrou` | voir le modèle | Le veilleur ; `verrou` absent : `slots/ipad.lock` |
| `fichier_env_asc` | `~/.config/app-mobile/asc.env` | Fichier d'environnement de la clé App Store Connect : jamais lu par le relais, seulement passé à l'unit de compilation |
| `nom_appli_essai` | l'application d'essai | Nom de la variante installée sur l'iPad, dans les messages |
| `series_defaut`, `parcours_defaut` | `D`, `demarrage` | Banc joué quand `passe` n'en demande pas d'autre |
| `runners` | aucun | Runners de CI attendus en ligne au pré-vol |
| `disque_min_gio` | 20 | Disque libre exigé au pré-vol |
| `periode_xcode_cloud_debut` | aucun | Début (AAAA-MM-JJ) de la période de facturation ; absent : heures non comptées |
| `quota_xcode_cloud_h`, `seuil_xcode_cloud_h` | 25, 20 | Avis à 80 % du quota ; au seuil, la compilation de `master` attend l'humain |
| `applis` | iOS, Commun, Android… | `--appli` des cartes créées et type écrit dans leur titre |
| `fichiers_version` | aucun | Fichiers du commit de release : `chemin` et `motif` avec un groupe `v`, `cargo_lock`, ou `type: changelog` |
| `max_aller_retours`, `revue_report_non_bloquants` | 5, 2 | Règle de revue |
| `motif_hors_voie_courte` | `UITests` | Fichiers qui excluent un correctif de la voie courte |
| `doc_procedure`, `grille_revue`, `grille_mobile` | ce dépôt | Documents cités aux agents |

## Interfaces à fournir

Le cycle ne sait ni juger la CI d'un dépôt, ni piloter un iPad, ni compiler une application : ces programmes vivent dans
le dépôt de l'application. Le banc `tests/scenario-mobile.py` contient un faux minimal de chacun (`FAUX_CI_MOBILE`,
`FAUX_IPAD_FILE`), qui peut servir de point de départ.

### Le juge de CI (`outils.juge_ci`)

Un fichier Python autonome (bibliothèque standard), lu sur la base de la PR par l'API GitHub et mis en cache sous
`~/.cache/cycle-mobile`.

- `python3 -I <juge> --verifier-merge --depot <org/dépôt> --pr <n>`, avec `GITHUB_TOKEN` dans l'environnement.
  Sortie 0 : la PR peut être mergée. Sortie 1 : refus, une ligne `::error::<motif>` par raison. Toute autre sortie :
  juge en erreur, le relais attend et prévient au 3e passage.
- Importé comme module (sans effet à l'import), il expose :
  - `dans_perimetre(chemin) -> bool` : ce fichier change-t-il l'application compilée ? Une PR hors périmètre n'a pas
    besoin de banc ;
  - `api_github(depot, jeton)` : objet passé tel quel à la fonction suivante ;
  - `empreinte_commit(api, sha) -> str | None` : empreinte des fichiers du périmètre. Deux commits de même empreinte
    partagent leurs preuves.

### La file du veilleur (`outils.file_ipad`)

Joué dans le worktree du veilleur, avec `IPAD_ETAT=<veilleur.etat>`. Sortie 0 : pris en compte.

| Appel | Effet attendu |
|---|---|
| `suivre <branche>` | Installer sur l'iPad chaque nouvelle tête de cette branche ; noter `branche_suivie` dans `reglages.json` |
| `banc <S,L,D>` | Ajouter ces séries de mesure à la file |
| `parcours <a,b>` | Ajouter ces parcours (`<outils.parcours>/<nom>.json` du worktree) à la file |
| `installer <branche>` | Installer la tête de cette branche |

Le veilleur tient dans `veilleur.etat` :

| Fichier | Contenu lu par le relais |
|---|---|
| `etat.json` | `applis.essai.commit`, `applis.essai.installee` (ISO), `applis.runner.expire` (facultatif) |
| `reglages.json`, `file.json` | `branche_suivie` ; la liste des tâches en attente |
| `series/banc-<AAAAMMJJ-HHMMSS>/banc-verdict.json` | `commit`, `vert` (booléen), `series_jouees` (liste) |
| `series/parcours-<AAAAMMJJ-HHMMSS>/parcours-verdict.json` | `parcours: [{nom, verdict}]` (`vert`, `rouge`, autre : non joué) et, de préférence, `commit` |
| `series/<banc\|parcours\|installer>-<AAAAMMJJ-HHMMSS>.echec.json` | `erreur` : tâche qui n'a pas pu se jouer |
| `journaux/veilleur.log` | « iPad attendu branché : session » à l'ouverture d'une session, « session : <résultat> » à sa fin |
| `xcode-cloud/<build>/construction.json` | `commit` d'une compilation rangée |
| `xcode-cloud/durees-builds.json` | `{"<build>@<début de période>": secondes}` |

Les horodatages des dossiers sont en UTC. Pendant une session, le veilleur tient `veilleur.verrou` par `flock`.

### La compilation (`outils.compiler_ipa`)

`python3 -I <outil> lancer --branche master --sha <sha> --delai-min 45`, joué dans le worktree du veilleur par une unit
à part, avec `IPAD_ETAT` et les variables de `fichier_env_asc`. Il compile l'application d'essai sur ce commit et range
`construction.json`. Sorties : 0 rangée, 2 build rouge, 3 refus, 4 délai dépassé (relancé une fois), 1 erreur.

### Le workflow de CI

- Les jobs de PR sautent quand l'étiquette `ci-en-pause` est posée, et partent sur
  `ready_for_review`.
- Le push sur `release/**` joue `depot.jobs_requis_push`.
- Un `workflow_dispatch` accepte `depot.entree_dispatch`.
- La compilation sur machine Apple pose des check-runs dont le nom contient `depot.motif_check_xcode`.

## Le relais (`cycle-mobile veille`, toutes les 2 min)

- Chaque lot est veillé à part : un lot en erreur n'arrête pas les autres. Au 3e passage en erreur de suite, un avis
  unique part, dans le fil lu dans `fil.json` même si `etat.json` est illisible.
- Chaque effet externe irréversible (relance d'un run, bascule brouillon → prête, dispatch, mise en file, checkout du
  veilleur, compilation) est noté dans l'état avant d'être fait : un passage qui plante ensuite ne le refait pas. Un avis
  raté reste en file avec son compteur (3 essais au plus).
- Un réveil raté 4 fois : avis en message direct à l'humain, nouvel essai toutes les 30 min (3 de plus) ; la veille de
  l'étape continue pendant ce temps.
- Relances d'un agent inactif à 45 min (2), puis alerte à l'humain, rappelée toutes les 2 h. Réveil ciblé du dev quand
  `fin` est verte sans passage de main.
- Limite de Claude : lue dans `pause-quota.json` et dans le journal des units du lot.
- Budget de 6 min par passage (le service est tué à 10 min) : ce qui n'est pas jugé l'est au passage suivant, et aucun
  merge n'est commencé en fin de budget.

## Interdits (relais et agents)

- Toucher l'iPad hors du veilleur.
- Fermer puis rouvrir une PR ; retirer `ci-en-pause` hors de `passe`.
- Modifier un seuil du banc, ou se passer du banc, sans décision écrite de l'humain.
