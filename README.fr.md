# agentic-dev

*[English version](README.md)*

Des outils pour faire développer, relire et livrer un lot de cartes par deux agents IA, un développeur et un
relecteur, de « lance le lot 1.0.0 » jusqu'à la validation en production. L'humain lance le lot et ne revient que
pour les décisions qu'il est seul à pouvoir prendre.

- **`run-lot.sh`** : le lanceur du développement. Il découpe le lot en passes [Claude Code](https://docs.claude.com/en/docs/claude-code)
  non interactives, une carte par passe, sur deux ou trois voies parallèles. Il fait tourner la suite complète une
  seule fois en fin de lot, en script et sans Claude, puis lance la CI des pull requests du lot.
- **`cycle-lot`** : le cycle complet, de la revue à la mise en production. Une machine à états par lot, que les agents
  font avancer par des commandes, et un relais systemd qui les réveille à leur tour et tient seul toutes les attentes
  (CI, déploiements).

- **`cycle-mobile`** et **`run-lot-mobile.sh`** : les mêmes pour une application mobile (iOS, Android, code commun),
  avec les essais sur un iPad branché de temps en temps ([Lots mobiles](#lots-mobiles)).

Ces outils ont été écrits pour des agents [OpenClaw](https://docs.openclaw.ai) qui travaillent dans Slack, sur
deux dépôts GitHub (back et front), avec un tableau Trello. Tout ce qui est propre à une installation passe par des
fichiers de configuration non versionnés.

## Le cycle d'un lot

| # | Étape | Qui | Ce qui se passe |
|---|---|---|---|
| 1 | Démarrage | dev | `cycle-lot debut` : cartes du lot en Work in progress, branches `release/<version>` tirées de `develop` |
| 2 | Développement | dev | `run-lot.sh pre`, puis `impl` : branches `feat/…` tirées de la release, pull requests vers la release |
| 3 | Arbitrages | dev | Le dev tranche lui-même avec les règles du projet (`regles-arbitrage.md`) et note ses décisions |
| 4 | Arbitrage bloquant | dev → humain | Une question que les règles ne tranchent pas arrête le cycle (`cycle-lot arret`) |
| 5 | CI de fin de lot | `run-lot.sh` | Tests unitaires et e2e, qualité et sécurité, une fois, sur les têtes finales des PR |
| 6 | CI rouge | dev | Le dev corrige avant de demander la revue : `cycle-lot passe` refuse une CI qui n'est pas verte |
| 7 | Revue | relecteur | Relecture, tests, parcours Playwright sur la version déployée du lot ; verdict À MERGER ou À REPRENDRE. La 1re revue exige les preuves en réel du dev (`passe --reel`), et chaque revue suivante les exige de nouveau sur la tête de la reprise. Une revue de correction ne relit que le diff depuis la tête revue |
| 8 | Correction | dev | Revues 1 et 2 : tous les points, bloquants et non bloquants. À partir de la 3e revue : les bloquants seuls, chaque non bloquant devient une carte du lot suivant. Le dev corrige la famille de chaque défaut, pas le seul cas, et une passe distincte relit le diff de la reprise (`passe --contre-relecture`) |
| 9 | 7 ↔ 8 | | Automatique jusqu'à À MERGER ; arrêt au 5e À REPRENDRE |
| 10 | Merge du lot | relecteur, relais | Le verdict À MERGER merge aussitôt chaque PR dans la release (squash, back d'abord) ; le relais pose le commit de release (CHANGELOG, version) |
| 10b | CI de la release rouge | dev | Chaque rouge rend la main au dev avec les runs, les jobs rouges et le compteur de rouges de suite : correctif par une PR, ou relance puis `cycle-lot attendre-ci`. À partir du 3e rouge de suite, un diagnostic écrit précède toute relance |
| 11 | Livraison | relais | Release verte : le relais ouvre les 4 PR, release vers `develop` et `master`, back et front. Le dev ne s'en charge que si une intervention de l'humain ou un réglage de déploiement d'avant livraison reste ouvert |
| 12 | Revue de livraison | relais ou relecteur | CI verte et contenu limité au lot revu : le relais merge les 4 PR. Sinon le relecteur vérifie et merge. Une PR de livraison en conflit avec sa base rend la main au dev, avec la résolution |
| 13 | Mise en production | relais, puis dev | CI de `develop` et `master` (déploiement compris), puis réglages de déploiement restants (ceux qui ne se posent qu'après le déploiement), posés et prouvés par le dev, et liste des validations visuelles à faire en production |
| 13b | Diagnostic de déploiement | dev | CI de mise en production rouge (étape `diagnostic-deploiement`) : le dev diagnostique, relance, puis `cycle-lot attendre-ci --message "<diagnostic>"` rend l'attente au relais |
| 14 | Validation en production | relecteur | Playwright sur la production, une carte Trello par défaut, dans la version suivante, en Not Ready |

Trello suit le cycle : Work in progress au démarrage, Waiting for review dès qu'une passe est poussée dans la PR du
lot (étapes A, B et FIN), Under review au début de la revue, Finished ou de nouveau Work in progress au verdict. À
MERGER ne passe en Finished que les cartes en cours de lot (Work in progress, Waiting for review, Under review) ; une
carte restée en Not Ready, Standby, Blocked ou Canceled ne bouge pas et la commande la signale. Une carte validée ne
bouge plus.

**Reporter une carte.** La renommer vers sa nouvelle version (`[V1.0.1-…]`) et la remettre en Not Ready. Jusqu'au
verdict À MERGER, chaque lecture du tableau (relais, `passe`, `verdict`) aligne la liste du lot sur les titres : la
carte sort du lot (une ligne au journal, hors du total de l'avancement, « Sorties du lot » dans `cycle-lot etat`) et y
revient si on lui rend la version du lot.

**Règle de revue.** 5 aller-retours au plus (`max_aller_retours`). Aux revues 1 et 2, tout se corrige : À REPRENDRE
dès qu'il reste un point bloquant ou non bloquant. À partir de la 3e revue (`revue_report_non_bloquants`), seul un
point bloquant renvoie le lot ; le relecteur fait de chaque point non bloquant une carte du lot suivant (`cycle-lot
carte-report`) pendant la revue, et le dev ne corrige que les bloquants. `verdict` prend `--bloquants` et
`--non-bloquants` et refuse les verdicts incohérents : À REPRENDRE sans le nombre de bloquants, À MERGER avec des non
bloquants aux revues 1 et 2, À REPRENDRE sans bloquant à partir de la 3e revue, plus de non bloquants que de cartes
créées pendant la revue. Un point découvert après la 1re revue dans du code inchangé depuis est non bloquant, sauf
s'il touche la sécurité.

**Avant la revue.** Le premier passage en revue exige les preuves en réel du lot : de préférence le dossier des
rapports des preuves scriptées (`passe --reel <dossier>`, voir « Preuves en réel scriptées » plus bas), sinon un
fichier (`passe --reel <fichier>`) qui donne, pour chaque carte qui dépend d'un service externe (modèle d'IA, base de
données hébergée, e-mail, captcha, source de données, stockage), la commande ou le parcours joué sur la préproduction
et son résultat, ou `--reel aucun`. Un dossier est refusé si un rapport est illisible, rouge (hors quarantaine datée)
ou joué sur un autre commit que la tête de la PR ; le refus donne alors la commande du rejeu (`run-reel.sh <dossier du
lot> --deployer`). Les preuves non jouées passent, listées avec leur motif dans le message de passe et dans la
consigne du relecteur, avec les preuves de classe M et les chemins des rapports : une preuve scriptée verte ne se
rejoue pas à la main, le relecteur lit son code dans le diff. Une
intervention de l'humain sans laquelle une carte ne peut pas être vérifiée en réel se déclare avec `intervention
--ajouter … --avant revue` : la revue est refusée tant qu'elle n'est pas faite, ou que les cartes qui en dépendent ne
sont pas reportées. Après une correction, `passe` exige le rapport d'une contre-relecture (`--contre-relecture
<fichier>`) : une passe distincte qui a relu le diff de la reprise avec la grille de revue, avec pour seule question
ce que la correction casse, oublie ou laisse passer. Quand le premier passage a donné un fichier de preuves, chaque
retour en revue apporte les siennes : `--reel <dossier|fichier>` avec les preuves rejouées sur la tête de la reprise, ou
`--reel inchange --motif "<pourquoi la reprise ne touche aucun critère joué en réel>"` (20 caractères au moins). La
consigne du relecteur cite le fichier, ou le motif à vérifier contre le diff ; un motif faux est un point bloquant. La
voie courte en est exemptée.

**Jouer les preuves : `run-reel.sh`.** `run-reel.sh <dossier> [<fichier des preuves>] [--deployer]` joue d'abord, sans
Claude, les listes scriptées du dossier (`reel-back.txt`, `reel-front.txt`, ou celles d'à côté du script quand le
`lot.conf` du dossier pose `REEL_FIN_DE_VOIE=1`), dans `REPO_BACK` et `REPO_FRONT` tels qu'ils sont, avec les mêmes
lignes stables que `run-lot.sh` et les rapports sous `<dossier>/reel-scripte/` (le dossier à donner à `passe --reel`).
Avec `--deployer`, le dossier est celui du lot, et c'est le rejeu final de `run-lot.sh` qui est joué à la demande
(`run-lot.sh <dossier> reel-final` : garde « préprod libre », déploiement de la tête du back, rejeu de toutes les
cartes) : la commande à lancer quand ce rejeu a été reporté, ou après la correction d'un rouge. Ensuite, il lance en
même temps une passe Claude par consigne `step-REEL<suffixe>.md` du dossier, pour les preuves que le script ne couvre
pas (classes M et X, preuves pas encore écrites) (par exemple une pour les tirages réels du back, une pour les
parcours Playwright de la preview), attend qu'elles aient toutes fini, puis ajoute leurs sections, dans l'ordre des
noms, à la fin du fichier des preuves. Chaque passe n'écrit que sa section (`<dossier>/reel-sections/reel<suffixe>.md`, sous-dossier à part : le lanceur refuse de partir si une section a le chemin du fichier des preuves). Le cadre
ajouté à chaque consigne demande de lancer en même temps les tirages indépendants. Quand un cache côté serveur
resservirait un tirage identique, chaque tirage doit être rendu distinct par une donnée d'entrée sans effet sur le
critère joué (une heure de départ décalée de quelques minutes), au lieu d'attendre l'expiration du cache : trois
tirages espacés de 31 min derrière un cache de 30 min faisaient une passe d'une heure, presque toute en attente.
`REEL_PARTAGE` cite les quotas que les passes se partagent. Sortie avec des listes : 1 si une liste est rouge ou une
passe en échec, sinon 3 si une liste n'a pas pu être jouée (jamais un vert), sinon 0. Essai : `bash
tests/essai-run-reel.sh`.

**Voie courte.** Après le merge du lot, un correctif qui ne touche que la CI, les tests ou la documentation est reconnu
à ses fichiers (`motif_voie_courte`, qui comprend les scripts que seule la CI exécute, `scripts/ci/`) : relu sur son diff, sans déploiement de preview ni contre-relecture, hors
compteur d'aller-retours. Le 3e À REPRENDRE de suite en voie courte arrête le cycle (`max_voie_courte`).

**Réglages de déploiement.** Les variables d'environnement, workflows à lancer, données à republier ou migrations
qu'une carte suppose se déclarent pendant le lot (`cycle-lot reglage <v> --ajouter …`), par le dev ou le relecteur,
avec qui doit les poser (`--qui dev`, par défaut, ou `--qui humain`). Un réglage écrit seulement dans une PR s'oublie à
la livraison, et la CI de livraison les découvre alors un par un, un rouge chacun. `ouvrir-livraison`, et le relais
quand il ouvre lui-même les PR de livraison, refusent donc tant qu'un réglage à poser avant la livraison reste à faire,
et listent chacun avec qui doit le poser ; le relais réveille alors le dev avec cette liste au lieu d'ouvrir les PR. Un
réglage qui ne peut se poser qu'après le déploiement (workflow à lancer sur `master`, données à publier sur la version
servie) se déclare `--apres-deploiement`, ou se reclasse (`reglage <v> --classer N --apres-deploiement`) : il
n'empêche pas la livraison. `ouvrir-livraison <v> --sans-reglages "<motif>"` passe outre, motif et réglages passés
outre notés au journal du lot ; le relais ne passe jamais outre. Tous les réglages, ceux d'après déploiement compris,
doivent être marqués faits avec leur preuve (`reglage <v> --fait N --preuve …`) avant le passage aux validations en
production, et le relecteur les vérifie en premier. Une **observation longue** (relevé de 12 ou 24 h, mesure après
déploiement) se déclare `--observation` (ou se reclasse, `--classer N --observation`) : listée partout, elle ne bloque
ni l'ouverture des PR de livraison, ni le passage aux validations en production, ni la fin du lot, qui la signalent
encore ouverte ; elle se prouve quand le relevé est fait. Sur un lot réel, un relevé de 24 h déclaré comme un réglage
ordinaire a retenu le passage aux validations en production pendant 12 h.

**PR de livraison en conflit.** GitHub ne lance aucune CI de PR sur une PR en conflit avec sa base : le relais
attendrait en silence, jusqu'au plafond de l'étape, un run qui ne viendra jamais. Le relais lit donc l'état de fusion
de chaque PR de livraison pendant qu'il attend leur CI : une PR en conflit (`CONFLICTING` ; un état pas encore calculé
n'est pas un conflit) ramène le cycle à l'étape `livraison` et réveille le dev avec la résolution, et
`ouvrir-livraison` refuse tant qu'un conflit reste (les PR restent ouvertes). Cause habituelle : un correctif poussé
directement sur `master` (hotfix), revenu dans `develop` par cherry-pick et non par une fusion de `master`.
Résolution : vérifier que chaque commit de `master` absent de la release y a son équivalent (même sujet, même effet),
puis, dans un worktree de la release, `git merge -s ours origin/master` (arbre inchangé : `git diff origin/<release>
HEAD` vide), pousser sur la release et lancer `cycle-lot ouvrir-livraison <v>` pour rafraîchir les têtes. Si `master`
apporte un changement absent de la release, le porter d'abord par une PR vers la release (voie courte). Le contrôle
du contenu qui laisse le relais merger seul accepte, outre les merges du lot revu et le commit de release, les commits
déjà sur `master` (déjà en production) et une fusion qui ne change aucun fichier (arbre de son premier parent) : une
telle résolution n'impose pas de revue de livraison.

**Rouge de CI.** Chaque rouge de la CI de la release ou de la mise en production rend la main au dev, avec le run, les
jobs rouges et le compteur de rouges de suite (`relais.diagnostic_ci_rouges`, remis à zéro au vert de ces CI). À partir
du 3e rouge de suite, la consigne exige un diagnostic écrit dans le fil avant toute relance : la cause de chaque job
rouge, en quoi elle diffère des rouges précédents, et pourquoi la suite passera ; `attendre-ci` refuse sans lui. Un
défaut de code passe par une PR et `passe` ; un rouge sans rapport avec le code se relance (`gh run rerun <id>
--failed`, ou sans `--failed` si sa machine a disparu), puis `cycle-lot attendre-ci <v> --message "<diagnostic>"` rend
l'attente au relais, sur la CI de la release (depuis l'étape de correction) ou sur celle de la mise en production
(depuis `diagnostic-deploiement`, mêmes commits). Le relais n'arrête jamais le cycle pour un rouge : seul le dev
l'arrête (`cycle-lot arret --motif ci|deploiement`) s'il lui faut une décision ou une action de l'humain.

**Arrêts.** Le cycle s'arrête sur un arbitrage bloquant, sur une intervention nécessaire de l'humain (variable
d'environnement, jeton, compte…), au 5e verdict À REPRENDRE, au 3e À REPRENDRE de suite en voie courte, et quand une
CI de release ou de mise en production n'a aucun verdict au double du plafond de l'étape. Une CI rouge ne l'arrête
jamais. Les
arbitrages et les interventions se signalent dès le démarrage du lot, pas au milieu. À l'arrêt, le relais poste un
avis dans le fil, nomme l'agent à mentionner et l'envoie aussi à l'humain en message direct ; l'humain répond dans le
fil en mentionnant cet agent, qui relance le cycle (`cycle-lot reprise`).

## Pourquoi un relais

Deux agents qui s'attendent mutuellement finissent par s'interbloquer. Il suffit que chacun écrive un script qui attend
l'autre (« j'attends la fin des jobs du dev », « j'attends le merge du relecteur ») pour que plus rien n'avance, en
silence. Ici, aucun agent n'attend jamais :

- un agent termine son étape par une commande `cycle-lot`, qui vérifie la transition, met à jour l'état du lot et
  planifie le réveil du suivant ;
- le relais (`cycle-lot veille`, toutes les 2 min, sous systemd) exécute les réveils et tient toutes les attentes, qui
  ne dépendent que de GitHub ;
- un agent qui ne donne plus signe de vie est relancé deux fois, puis l'humain est prévenu dans le fil et en message
  direct, de nouveau toutes les 2 h (5 rappels au plus). Tout signe de vie (un job ou un tour) réarme les relances ;
- quand la CI des PR du lot est verte sur des têtes que le relecteur n'a pas vues, sans job ni tour du dev et sans
  passage de main, le relais réveille le dev au bout de 15 min au lieu de 45 (deux fois au plus par jeu de têtes) ;
- un run rouge sur du code est traité aussitôt, sans attendre les runs de l'autre dépôt. Sans aucun rouge, une attente
  au-delà du plafond de l'étape ne donne qu'un avis ; l'arrêt vient au double du plafond (des runs en file sur un
  runner unique ne sont pas une panne) ;
- un déploiement du front refusé parce que le back de la même branche n'est pas encore déployé est l'ordre normal
  d'une livraison, pas un rouge. Il se reconnaît aux messages que le workflow du front écrit (`motif_front_attend_back`)
  quand le job de déploiement est le seul rouge et que le run du back de la même branche est en cours, pas encore
  créé, ou vert. Le relais attend le back, relance une fois les jobs rouges du front `relais.attente_back_min` après le
  vert du back, et ne réveille le dev que si le front rougit de nouveau ;
- quand la machine d'un run a disparu, relancer les seuls jobs rouges les renverrait vers la même machine : le relais
  relance le run en entier (`gh run rerun <id>` sans `--failed`), une fois par run, et le note au journal.
  Déclencheurs : runner perdu en plein run (« lost communication with the server », dans le journal ou les annotations
  des jobs), machine locale qui refuse le run faute de ressources (marque écrite par le workflow,
  `motif_machine_refusee`), ou jobs en file depuis `relais.file_hors_ligne_min` sur des étiquettes dont tous les
  runners sont hors ligne (le run est annulé, puis relancé en entier au passage suivant). Jamais quand un job de
  déploiement (`jobs_deploiement`) est déjà parti : le dev est prévenu une fois à la place ;
- un job requis en file depuis `relais.file_runner_libre_min` alors qu'un runner portant ses étiquettes est en ligne
  et libre est signalé une fois au dev (run, job, étiquette attendue, runners vus), sans action automatique ni message à
  l'humain. Cette surveillance couvre les attentes du relais et la CI des PR du lot pendant le dev et la correction ;
  elle lit `actions/runs/<id>/jobs` et `actions/runners`, ce qui demande un jeton autorisé à lister les runners du dépôt
  (sinon la lecture échoue sans bruit et rien n'est signalé) ;
- avec une CI qui aiguille ses runs (un job d'aiguillage en tête de run choisit la machine, les tests peuvent être
  découpés en tranches dans une matrice, un job d'analyse statique peut porter la gate), un run qui a le job
  d'aiguillage (`ci_aiguillage.job`, même sauté) exige en plus les `ci_aiguillage.jobs_requis` de son application et
  toutes les tranches de tests présentes (`ci_aiguillage.motif_tranches`) ; le job marqueur peut les faire sauter
  légitimement. Un run sans aiguillage garde les règles ci-dessus ;
- à la première CI de release verte d'un lot, le relais compare la plus longue durée mesurée de chaque job et de
  chaque étape plafonnée de la CI à son `timeout-minutes`, et poste un avis pour celles qui dépassent 80 % (`cycle-lot
  marges` donne le même tableau à la demande). Les jobs d'une matrice (`tests-1`, `tests-2`… d'un job nommé
  `tests-${{ matrix.tranche }}`) sont mesurés face au plafond de leur job.

Le réveil passe par le RPC `agent` du gateway OpenClaw, dans la session de l'agent pour le fil Slack du lot, et sa
réponse y est postée. Il part du service systemd et non de l'exec d'un agent : le gateway refuse qu'un agent réveille
lui-même une autre session.

## Économie de jetons

Au fil d'un lot, la session d'un agent dans le fil du lot dépasse vite 100 k jetons, et chaque tour réécrit ce
contexte en cache : c'est l'essentiel du coût d'un tour, bien plus que le travail lui-même. Le relais réduit les deux.

- **Contexte neuf à chaque étape.** Avant un réveil qui ouvre une étape (revue, correction, livraison…), le relais
  remet à zéro la session de l'agent dans le fil (RPC `sessions.reset`, sur le `sessionId` lu juste avant ; le routage
  vers le fil est conservé). L'agent repart du seul contexte de démarrage, et la consigne du relais se suffit : état
  du lot, PR, rapports, commandes. Si un tour de l'agent tourne, le relais attend sa fin (30 min au plus) plutôt que de
  l'interrompre. Les relances et les réveils de fin de job gardent la session. `CYCLE_LOT_CONTEXTE_NEUF=0` désactive.
- **Gestes mécaniques sans tour d'agent.** Le verdict À MERGER merge dans la même commande. Le relais pose le commit
  de release par l'API Git de GitHub (section `[Unreleased]` du CHANGELOG basculée dans `[<version>] - date`,
  version de `package.json`), ouvre les PR de livraison, puis les merge quand leur CI est verte et que les commits de
  la release absents de `develop` sont tous des merges revus ou ce commit de release. Chaque geste est annoncé dans le
  fil ; un écart ou une CI rouge réveille le relecteur.
- **Revue de correction ciblée.** Le verdict enregistre la tête de chaque PR revue ; à la revue suivante, le relais
  donne au relecteur la plage `git diff <tête revue>..<tête actuelle>` de chaque PR, et non une nouvelle revue complète.
- **Déploiement de preview seul.** Le dispatch de la preview passe `deploiement_seul=true` (nom de l'entrée :
  `deploiement_preview.entree_deploiement_seul`) : le workflow peut sauter ses tests quand le commit a déjà un run
  vert, ce qui est le cas après `passe`. Un workflow sans cette entrée refuse le dispatch, et le relais le relance
  sans elle.
- **Contenu déjà validé.** Un workflow peut sauter ses jobs de test quand le même arbre git a déjà un run vert (PR de
  livraison, push sur `develop` ou `master`). Il fait alors tourner un job marqueur (`job_deja_valide`, par défaut
  `contenu-deja-valide`) dont le succès rend acceptables les jobs sautés listés dans `jobs_sautables`. Sans le
  marqueur, un job requis sauté reste un manque.
- **Job de revue sans suivi d'avancement.** `claude --print --disallowedTools Monitor` : les notifications d'avancement
  réveillaient l'orchestrateur de revue pour rien ; seules les fins de sous-agents et de commandes le réveillent.

## `run-lot.sh`

```
run-lot.sh <dossier-du-lot> pre    # phase PRE seule : études, mesures, questions d'arbitrage
run-lot.sh <dossier-du-lot> impl   # voies A, B (et C) en parallèle, phase FIN, puis CI des PR du lot
run-lot.sh <dossier-du-lot> reel-final   # rejeu final des preuves en réel seul (run-reel.sh --deployer)
```

Le lanceur tourne dans une unit systemd dont le nom commence par l'identifiant de l'agent (`dev-100-impl`), avec un
plafond mémoire et un hook de fin qui réveille l'agent :

```
systemd-run --user --unit dev-100-impl --property=MemoryHigh=6G --property=MemoryMax=7G \
  --setenv=TRELLO_API_KEY=… --setenv=TRELLO_TOKEN=… \
  --property=ExecStopPost="<commande qui réveille l'agent>" \
  bash ~/agentic-dev/run-lot.sh ~/lots/1.0.0 impl
```

**Le dossier du lot** (exemple complet dans [`exemple-lot/`](exemple-lot)) :

| Fichier | Rôle |
|---|---|
| `lot.conf` | `VERSION`, `REL` (branche de release), `PREFIX` (préfixe des logs), `REPO_BACK`, `REPO_FRONT`, `LOGS`, et la table `CARTE` (numéro de carte → identifiant Trello) |
| `etapes.txt` | Une étape par ligne : `<nom> <phase> <repo> <carte\|-> <branche> <base> [opt] [rejeu]` (options dans n'importe quel ordre), relu à chaque étape (modifiable à chaud) |
| `step-<nom>.md` | La consigne de l'étape |
| `card-<n>.md` | Le texte de la carte |
| `common-back.md`, `common-front.md` | Le cadre commun des passes de chaque application |
| `arbitrages.md` | Les décisions de l'agent et les réponses de l'humain, jointes à chaque passe |
| `fin-mecanique-<app>.txt` | Facultatif : la liste propre au lot des commandes de fin de lot, à la place de celle qui est à côté de `fin-mecanique.sh` |
| `reel-<app>.txt` | Facultatif : la liste propre au lot des preuves en réel scriptées, à la place de celle qui est à côté du lanceur |
| `etudes/rejeu-<carte>.md` | Le scénario de rejeu d'une carte marquée `rejeu`, écrit en PRE |

**Phases.**

- **PRE** : études et mesures en tête de lot, sans implémentation. Les questions d'arbitrage vont dans
  `questions-arbitrage.md`. `impl` refuse de démarrer tant qu'elles ne sont pas tranchées dans `arbitrages.md`, ou
  qu'une question `[BLOQUANTE]` n'a pas de réponse de l'humain.
- **A, B et C** : deux ou trois voies en parallèle, une carte par passe. Une passe ne reçoit de la précédente que sa
  note de passation. Tests ciblés seulement (`WORKERS_VOIE` workers, `WORKERS_3VOIES` à trois voies). La voie C est
  facultative : une troisième file de cartes indépendantes des deux autres, qui ne part que si `etapes.txt` lui donne
  des étapes. Quand une voie touche un dépôt déjà pris par une voie d'avant, elle travaille dans son propre worktree,
  sur sa propre branche (`-vB`, `-vC`) ; `impl` refuse deux voies sur la même branche du même dépôt. Les gestes git du
  lanceur (fetch, worktree, checkout) passent un par un par dépôt, car les voies partagent le `.git` de chaque dépôt.
- **FIN** : fusion des branches `-vB` et `-vC` (étapes `FUSION…` ; Claude résout les conflits si git n'y arrive pas
  seul), cartes placées en fin de lot, puis fin de chaque application : une étape FIN sans carte.
- **Fin d'une application, en script** (quand `MECA`, par défaut `fin-mecanique.sh`, est exécutable) : d'abord une
  passe de relecture par Claude si l'étape a son `step-<nom>.md`, avec des tests ciblés seulement ; puis la partie
  mécanique, jouée par `fin-mecanique.sh` sans Claude : la liste de commandes `fin-mecanique-<app>.txt` (suite
  complète, lint, typage, build, e2e, audit…, `WORKERS_FIN` workers), plus l'état de conflit de la PR face à la
  release ; puis, seulement s'il y a du rouge, une passe de correction qui reçoit le rapport, et de nouveau le script,
  `MAX_TOURS_FIN` fois au plus. La suite complète ne tourne ainsi qu'une fois quand tout est vert, et une passe Claude
  ne garde plus pour elle des heures de commandes. Avec `MECA` vide, la passe FIN lance elle-même la suite, comme avant.
- **Garde des passes** : les passes de voie et la passe de relecture de fin tournent avec un hook `PreToolUse` de
  Claude Code, [`garde-passe.py`](garde-passe.py) (passé par `--settings`). Il refuse, avant qu'elles ne partent,
  toute suite large de tests (pytest ou vitest sans fichier, donc la suite entière, par motif, sur un dossier, ou sur
  plus de `GARDE_MAX_FICHIERS` fichiers, 25 par défaut) et toute tâche de fond (Bash `run_in_background`, Task, Agent,
  Monitor) ; Claude lit la raison et adapte sa commande. Une liste calculée (`$(cat …)`) passe. Une relecture qui
  jouait elle-même la suite complète, en arrière-plan, pouvait y passer l'essentiel de sa durée, avant que la partie
  mécanique ne la rejoue. La passe de correction (qui rejoue les commandes rouges du rapport) et une passe FIN sans
  script (`MECA` vide) n'ont pas de garde. `GARDE_PASSE=0` l'ôte. En écrivant un lot : les `step-FIN*.md` font jouer
  les mutants contre le seul fichier de test de la passe (et ceux du module muté), jamais contre une suite large ; un
  nombre de formes à vérifier se vérifie par un test paramétré, pas par la suite.
- **Passage allégé après une correction** : une commande marquée `long` dans `fin-mecanique-<app>.txt` (suite complète,
  e2e) n'est pas rejouée après une passe de correction si elle était verte au passage précédent, sur une tête ancêtre
  de la tête actuelle ; toutes les autres le sont. La CI de fin de lot la rejoue de toute façon. Un seul test unitaire
  rouge ne relance plus un quart d'heure d'e2e déjà verts.
- **Deux files en FIN** : la phase FIN suit une file par dépôt (fusions, cartes et fin du back d'un côté, fin du front
  de l'autre), dans l'ordre d'`etapes.txt` au sein de chaque file. Les passes Claude des deux files se chevauchent ;
  les parties mécaniques passent une à la fois (verrou du lot), pour ne pas jouer la suite complète d'une appli et les
  e2e de l'autre en même temps. `FIN_PARALLELE=0` dans `lot.conf` quand une étape FIN d'un dépôt doit attendre l'autre.
- **Relecture d'une reprise** : la relecture de fin d'application lit le diff complet du lot la première fois, et
  seulement le diff de la reprise (`git diff <tête d'avant>..HEAD`) quand le lot est une reprise. Dans un cycle
  `cycle-lot`, la tête d'avant est notée toute seule au premier lancement d'un `PREFIX` quand le cycle est en
  correction ; sinon, la donner dans `lot.conf` (`REPRISE_DEPUIS_BACK`, `REPRISE_DEPUIS_FRONT` ; `-` force la relecture
  du lot entier).
- **CI** : pendant le lot, une étiquette (`ci-en-pause`) fait sauter les jobs de PR et les runs déjà partis sont
  annulés. Les workflows doivent tester cette étiquette dans le `if:` de leurs jobs de PR. En fin de lot, le lanceur
  retire l'étiquette, rouvre les PR, attend les verdicts et les écrit dans son journal. Une seule relance par run,
  quel que soit le motif : un rouge sans rapport avec le code (`MOTIFS_NON_CODE` : tâche Sonar tombée ou analyseur à
  court de mémoire, coupure réseau, job refusé par le hook d'un runner auto-hébergé) est relancé une fois ; un run
  rouge sur des étapes de tests seulement (`CI_ETAPES_TESTS`, jamais `CI_ETAPES_AUTRES` : lint, typage, build…), sur
  une tête dont la partie mécanique locale était verte, aussi (test instable) : vert à la relance, chaque test rouge du
  premier essai est noté `INSTABLE <test>` dans le log de chaîne, une ligne au format stable, pour le mettre en
  quarantaine (`CI_RELANCE_INSTABLE=0` désactive). L'attente des verdicts (`CI_ATTENTE_MAX_S`, 3 h) est prolongée d'une
  heure à la fois (`CI_PROLONGATION_S`), jusqu'à `CI_ATTENTE_PLAFOND_S` (6 h), tant qu'un job est en cours ou s'est
  terminé dans l'heure (`CI_PROGRES_S`) ; une dernière lecture des verdicts précède tout « pas de verdict ». Relancer
  `impl` après « pas de verdict » ne rouvre pas une PR dont la tête n'a pas bougé : le run de l'étape CI précédente est
  adopté (en cours, en file, vert ; rouge avec `CI_ADOPTER_ROUGE=1`, qui relance ses jobs rouges), au lieu d'être
  annulé par une réouverture.

**Créneaux.** Au plus `MAX_VOIES` (3) passes Claude Code à la fois sur la machine, tous lots et tous agents confondus
(verrous `flock` dans `slots/`). Chaque passe exige `SEUIL_MIO` de mémoire disponible au démarrage. Un job lourd d'un
agent (unit dont le nom correspond à `AGENTS_RE`, et qui charge vraiment la machine) occupe un créneau.

Les passes tournent avec `claude --permission-mode bypassPermissions` : réservez le lanceur à une machine ou à un
compte dédiés aux agents.

Réglages de la machine : [`run-lot.example.conf`](run-lot.example.conf), à copier en `run-lot.conf`.

**`fin-mecanique.sh`.** `fin-mecanique.sh <back|front> <dépôt> <base> <dossier des journaux> [<liste>]` joue toutes les
commandes de la liste dans l'ordre, dans le dépôt, même après un rouge (la passe de correction reçoit la liste entière
d'un coup), et écrit un rapport Markdown sur sa sortie standard ; chaque commande a son journal. Une ligne par
commande : `<nom> [apres=<nom>[,<nom>…]] [sortie2=non-joue|attente] [long] [si-diff=<chemins>] [port=E2E_PORT] |
<commande shell>`, et des lignes compagnes `<nom> cible-de=<commande longue> [selection=…] | <commande>` :
- `apres=` saute la commande quand l'une de celles qui sont nommées n'est pas verte (e2e après build) ;
- `sortie2=non-joue` lit la sortie 2 comme « n'a pas pu tourner » et la compte verte (la CI jugera) ;
  `sortie2=attente` la lit de même mais ne la compte **jamais** verte : état non joué, motif lu dans son journal, et
  les commandes `apres=` sur elle sont sautées (préprod qui ne sert pas le bon commit, accès, budget) ;
- `long` marque une commande longue (suite complète, e2e) : passage allégé et forme ciblée, plus bas ;
- `si-diff=<chemin>[,<chemin>…]` ne joue la commande que si un fichier du diff du lot (`$BASE...HEAD`) ou, en reprise,
  de la reprise répond à l'un des chemins (motifs du shell) ; sinon elle compte verte, « sans objet ». Après une
  correction, une commande `long` verte n'est rejouée que si la correction touche ces chemins ;
- `port=E2E_PORT` vérifie le port de la commande avant de la jouer : tenu par un processus de l'unité du moteur dont
  le parent a disparu (serveur d'e2e laissé par une passe précédente du lot), il est arrêté (TERM, puis KILL après
  `MECA_PORT_KILL_S`), et le rapport le dit ; tenu par autre chose, `MECA_PORT_ESSAIS` nouveaux essais toutes les
  `MECA_PORT_PAS_S`, puis état non joué, jamais rouge, jamais de passe de correction. Sur un lot réel, des e2e rouges
  en 0 s pour un port tenu par un serveur orphelin avaient coûté une passe de correction de 47 min pour rien.

Les commandes reçoivent `$W` (workers), `$J` (dossier des journaux), `$T` (dossier temporaire du passage), `$BASE`,
`$E2E_PORT`, `$VERIF`, et pour une forme ciblée `$CIBLE` (la liste des tests) et `$DEPUIS`. `$T` vit sous `MECA_TMP`
(par défaut `~/.cache/run-lot/meca`), hors de `/tmp` (souvent un petit tmpfs) et hors de tout dépôt git (des tests qui
lancent `git ls-files` dans leur dossier temporaire verraient le dépôt englobant) : le script refuse de tourner dans un
dépôt git, et efface `$T` à la sortie. Il ne part pas non plus quand le disque de `$T` a moins de `MECA_DISQUE_MIO`
libres (sortie 2 : rien n'est joué), car un disque plein donnerait de faux rouges. Chaque commande est plafonnée à
`MECA_DELAI_S` secondes. Sortie 0 : tout est vert ; 1 : au moins un rouge ; 2 : rien n'a pu être joué ; 3 : aucun
rouge, mais au moins une commande non jouée (ni vert ni rouge : le lanceur ne lance pas de passe de correction, et
l'étape n'est pas notée faite). `MECA_TITRE` remplace le titre du rapport. Listes d'exemple pour un back Python et un
front Node : [`fin-mecanique-back.txt`](fin-mecanique-back.txt), [`fin-mecanique-front.txt`](fin-mecanique-front.txt).

**Reprise allégée : forme ciblée des commandes longues.** Sur un lot réel, une reprise d'un seul défaut a rejoué trois
fois la suite complète du back (plus de 65 min chacune) alors que 2 tests rouges étaient connus dès le premier passage.
Une commande `long` qui a une ligne compagne `cible-de=<nom>` est donc jouée dans sa forme ciblée, sur la liste de
tests que calcule [`cible-tests.py`](cible-tests.py) :
- en reprise (`MECA_REPRISE`, posé par le lanceur à chaque passage d'une reprise reconnue) : les tests touchés par le
  diff de la reprise ; la suite complète n'est jouée qu'une fois, par la CI de fin de reprise ;
- après une correction, pour une commande longue rouge au passage précédent : ses tests rouges (lus dans son journal)
  et les tests touchés depuis ; les rouges sont **rejoués seuls d'abord**, et s'il en reste un rouge, la commande
  s'arrête là : on sait en quelques minutes si la correction tient ;
- sélection vide : rien n'est lancé (« rien à jouer ») ; hors reprise, une sélection trop large (plus de
  `MECA_CIBLE_MAX` fichiers de test, 400) ou un fichier de configuration des tests modifié retombe sur la commande
  complète, dit au rapport. En reprise, jamais de suite complète locale : la sélection est **réduite** par étages
  entiers sous le plafond (rouges, tests modifiés, importeurs directs, puis de profondeur 2…), le reste est laissé à
  la CI, et une configuration modifiée donne un avertissement en tête du rapport. Dès qu'un module atteint depuis le
  point d'entrée de l'application change, la fermeture transitive donne vite plus de la moitié des fichiers de test.

Sélection du back : fichiers `test_*.py` modifiés et leurs importeurs transitifs, par analyse statique des `import`
(rien du dépôt n'est exécuté) dans les sources (`CIBLE_SOURCES`, `app` par défaut) et `tests/` ; front unitaire :
`vitest --changed` choisit lui-même, la liste ne porte que les rouges ; e2e : fichiers e2e modifiés (`CIBLE_E2E_DOSSIER`,
`CIBLE_E2E_SUFFIXE`) et rouges, si le lanceur des e2e (`CIBLE_E2E_LANCEUR`) lit `E2E_FICHIERS`. Le premier passage
d'un lot qui n'est pas une reprise ne change pas. `MECA_CIBLE=0` revient aux commandes complètes,
`MECA_REPRISE_COMPLETE=1` au repli complet en reprise. Le log de chaîne dit en une ligne ce qui a été joué
(« commandes longues : tests ciblée : 3 fichiers, 2 tests rouges »).

**Preuves en réel scriptées.** Une preuve en réel (un critère qui dépend d'un service externe, joué sur la
préproduction) s'écrit avec la carte, par la passe de la carte, dans le dossier des preuves du dépôt
(`REEL_PREUVES_DOSSIER`, `tests/reel` par défaut), et se joue en script. Sur un lot réel, les premières preuves du back
avaient tourné 11 h après la fin de la voie, et la plupart des défauts trouvés en réel relevaient de preuves
scriptables, au prix de trois reprises. Classes : **S**, scriptable et déterministe ; **T**, scriptable mais
dépendante d'une situation réelle (elle vérifie sa situation en tête, et, absente, se dit « non jouée ») ; **M**,
jugement d'un modèle ou d'un humain (la structure se scripte, le jugement reste au relecteur) ; **X**, non
automatisable (à l'œil, en revue ou en production).

Les listes [`reel-back.txt`](reel-back.txt) et [`reel-front.txt`](reel-front.txt) (exemples : à remplacer par les
lanceurs de votre application) sont jouées par `fin-mecanique.sh` : attente du commit servi par la préproduction, puis
lanceur des preuves, en `sortie2=attente`. Contrat d'un lanceur : sortie 0 vert, 1 au moins une preuve rouge, 2 « n'a
pas pu tourner » avec le motif en première ligne ; il écrit `rapport.md` et `rapport.json` (format : en-tête de
[`reel-bilan.py`](reel-bilan.py)) dans `$J`. Le chemin du fichier d'accès (`REEL_ACCES`) passe aux lanceurs, jamais son
contenu ; une passe Claude ne le lit jamais. Les variables nommées par `REEL_EXPORTS` (comptes de test) sont exportées
depuis `lot.conf`.

Avec `REEL_FIN_DE_VOIE=1` dans `lot.conf` (défaut 0 : rien ne change), `run-lot.sh impl` :
1. **à la fin des voies**, avant la FIN : garde « préprod libre » (un autre cycle de `CYCLES` en `deploiement-revue`,
   `revue` ou `validation-prod` : preuves reportées après la FIN, sans bloquer le lot) ; déploiement de la branche back
   du lot (`gh workflow run $REEL_DEPLOIEMENT_WORKFLOW --ref <branche> -f $REEL_DEPLOIEMENT_ENTREE=true`, branches
   `REEL_BRANCHES_ADMISES` seulement, une fois par tête, sauté quand la route de santé `REEL_SANTE` sert déjà la tête ;
   sans étape back, le front se joue contre le commit servi) ; listes back puis front, jamais pendant une partie
   mécanique ; le front attend un créneau libre. Un côté rouge reçoit une passe de correction (code ou preuve, sans
   jamais affaiblir le critère), puis nouveau déploiement et rejeu des seules cartes rouges, `MAX_TOURS_REEL` tours ;
   un non joué ne reçoit jamais de passe. Une ligne stable par côté et par tour : `REEL : <app> : vert|rouge|non joué,
   tour <n>, commit <sha>, <k> preuves, <r> rouges, <j> non jouées, rapport <chemin>` ;
2. **après une CI de fin de lot verte des deux côtés** : rejeu final de toutes les cartes sur les têtes finales, sans
   passe de correction, sous `<LOGS>/<PREFIX>-reel/final/`. Dernière ligne du log de chaîne : `REEL : dossier pour
   cycle-lot passe --reel : <chemin>` ; ou `REEL : final rouge …` (sortie en échec, la main revient à l'agent comme
   après une CI rouge) ; ou `REEL : final reporté …` suivi de la commande exacte (`run-reel.sh <lot> --deployer`) ; ou
   `REEL : pas de rejeu final : CI de fin de lot pas verte …`. L'agent ne déploie ni ne rejoue à la main.

La grille de revue a une famille « Preuve qui ne prouve pas son critère » : une preuve verte ne se rejoue pas, son code
se relit dans le diff.

**Scénario de rejeu.** Une carte qui touche une partie du code jugée sur la durée (ingestion de données, traitement en
flux, ordonnancement) est marquée `rejeu` dans `etapes.txt`. Son scénario s'écrit en PRE, avant son premier commit,
dans `<lot>/etudes/rejeu-<carte>.md` : les données enregistrées à rejouer, les événements ajoutés (décalage, panne,
redémarrage), le critère qui doit passer à chaque pas, et la tête actuelle sur laquelle il doit rougir si la carte
corrige un défaut. Le cadre de la passe PRE nomme les cartes marquées ; `impl` refuse de démarrer sans ce fichier non
vide, en nommant la carte ; la passe de la carte reçoit son scénario, qui devient un cas du banc de rejeu du dépôt
(`REJEU_BANC`), jamais un nouveau banc écrit à la main. La base et la tête se comparent à graine égale (la graine de
référence du banc, s'il en a une). En fin de lot, le rejeu complet est une commande `long si-diff=<chemins surveillés>`
de la liste du back (exemple dans [`fin-mecanique-back.txt`](fin-mecanique-back.txt)) : il n'est joué que si le diff
touche ces chemins. La revue vérifie trois choses ([`GRILLE-REVUE.md`](GRILLE-REVUE.md), « Scénario de rejeu »). Sur un
lot réel, de tels défauts ne se voyaient en réel qu'au bout de 4 à 12 h d'observation, au prix de trois reprises.

**Verrous de la machine.** Une partie mécanique à la fois sur la machine, tous lots confondus : `mecanique()` prend
`slots/meca.lock`, puis `slots/ci-locale.lock` (celui du hook des runners, plus bas), après le verrou du lot et avant le
créneau, et écrit la marque `<pid> <début> partie-mecanique <PREFIX> <étape>` ; aucun processus lancé n'hérite des
verrous. Sur une machine partagée, deux lots avaient joué leur partie mécanique en même temps, et un e2e vert seul
avait rougi au dernier passage permis. Les ports des e2e sont `E2E_PORT_A`, `_B`, `_C` (par défaut `E2E_PORT_BASE`,
+1, +2), un par voie et par file de FIN.

**Hook des runners auto-hébergés : [`ci-runner/`](ci-runner).** Quand la même machine porte des runners GitHub
auto-hébergés, [`debut-job.sh`](ci-runner/debut-job.sh) et [`fin-job.sh`](ci-runner/fin-job.sh) se posent en hooks
`ACTIONS_RUNNER_HOOK_JOB_STARTED` et `_COMPLETED` (réglages dans le `.env` du runner : modèle
[`runner.example.env`](ci-runner/runner.example.env)). Un job de CI prend un créneau de `run-lot.sh`, avec les mêmes
règles qu'une passe, et un seul job de CI tourne à la fois (`slots/ci-locale.lock`). Au bout de son attente
(`CI_ATTENTE_S`), il part sans créneau s'il reste de la mémoire, sinon il échoue avec la marque `CI-LOCALE-RESSOURCES`,
que l'étape CI du lanceur relance une fois. Derrière un autre job de CI vivant, ou une partie mécanique de lot vivante,
une PR de lot attend jusqu'au plafond de son job (`CI_PLAFONDS_JOBS`, sous son `timeout-minutes`) au lieu d'être
refusée, et après cette attente, le délai des créneaux et de la mémoire repart de la prise du verrou. Le run d'une PR
d'un lot en cours, parti avant que le lanceur ne pose l'étiquette de pause, échoue aussitôt
(`CI-LOCALE-LOT-EN-COURS`), sauf pendant l'étape CI du lot (`<lot>/.ci-fin`). Un runner qui porte un analyseur de code
gourmand en mémoire (l'analyseur JS/TS de Sonar, par exemple) peut demander une borne `MemoryHigh` / `MemoryMax` plus
haute que les autres pour son unit.

## `cycle-lot`

| Commande | Qui | Effet |
|---|---|---|
| `debut <v> --session-key <clé>` | dev, sur demande de l'humain | Crée l'état du lot, cartes en Work in progress |
| `passe <v> --vers <relecteur> --message … [--reel <dossier>\|<f>\|aucun\|inchange --motif …] [--contre-relecture <f>]` | dev | Fin du dev ou d'une correction : CI verte exigée, preuves en réel à la 1re revue et de nouveau à chaque retour en revue (`--reel <dossier>` des preuves scriptées, `--reel <f>`, ou `--reel inchange --motif "<motif>"`), contre-relecture après une correction, back du lot déployé sur la preview (si `deploiement_preview` est configuré), puis revue. Un correctif en voie courte se passe de preview et de contre-relecture |
| `verdict <v> --merger\|--a-reprendre --rapport <f> [--bloquants N] [--non-bloquants N] [--cartes-ok …] [--cartes-ko …]` | relecteur | Fin de revue ; `--merger` merge aussitôt les PR du lot ; verdicts incohérents refusés ; arrêt automatique au 5e À REPRENDRE |
| `merge <v> --pr back#N` | relecteur | Merge gardé : tête inchangée depuis la revue, CI verte, back avant front ; après un merge refusé au verdict, ou en revue de livraison |
| `ouvrir-livraison <v> [--sans-reglages "<motif>"]` | dev | Les 4 PR de livraison, quand le relais n'a pas pu les ouvrir ; refusé tant qu'une intervention de l'humain ou un réglage de déploiement d'avant livraison reste à faire (`--sans-reglages` passe outre le contrôle des réglages, avec un motif gardé au journal), ou qu'une PR de livraison est en conflit avec sa base (résolution dans le message) |
| `attendre-ci <v> --message "<diagnostic>"` | dev ou relecteur | Après une relance, rend l'attente de la CI au relais : le relecteur en revue de livraison ; le dev après un rouge de la CI de la release (étape de correction) ou de la mise en production (`diagnostic-deploiement`). À partir du 3e rouge de suite, le diagnostic est exigé |
| `passe <v> --vers <relecteur> --etape validation-prod --fichier <liste>` | dev | Liste des validations visuelles en production |
| `carte-bug <v> --titre … --appli … --gravite … --description-fichier … [--version-cible <v>]` | relecteur | Carte de bug dans la version suivante (ou celle donnée, postérieure), en Not Ready |
| `carte-report <v> --titre … --appli … --gravite … --description-fichier … [--version-cible <v>]` | relecteur ou dev | Point reporté à un lot suivant, à toute étape : non bloquant à partir de la 3e revue, défaut ancien hors périmètre, reste décidé par l'humain |
| `reglage <v> [--ajouter … [--apres-deploiement \| --observation] [--qui dev\|humain] \| --fait N --preuve … \| --classer N [--apres-deploiement \| --observation] [--qui …]]` | dev ou relecteur | Réglages de déploiement : déclarés pendant le lot, exigés avant l'ouverture des PR de livraison (ou, déclarés `--apres-deploiement`, avant les validations en production ; une observation longue, `--observation`, n'est jamais bloquante) ; `--classer` en reclasse un ; sans option, la liste avec qui pose chacun et quand |
| `marges [--ref develop]` | tous | Plus longue durée mesurée de chaque job et de chaque étape plafonnée de la CI sur les derniers runs verts, face à son `timeout-minutes` |
| `fin <v> --rapport <f>` | relecteur | Lot livré et validé |
| `arret`, `reprise`, `intervention [--avant revue]`, `programmer`, `reveiller` | | Arrêt et reprise, interventions de l'humain (exigées avant la revue avec `--avant revue`, avant la livraison par défaut), lancement différé, réveil manuel |
| `etat [<v>] [--json]` | tous | Lecture seule |
| `veille` | relais | Le passage du timer |

L'état d'un lot vit dans `cycles/<version>/etat.json`, avec son journal `journal.log`. Le pouls du relais est dans
`cycles/.veille.json` (dernier passage, erreurs). La vue Graph d'[openclaw-task-monitor](https://github.com/proxydis/openclaw-task-monitor)
les lit pour montrer chaque lot, l'agent qui a la main, les runs que le relais attend et l'avancement du lot.

**Avancement.** À chaque passage, le relais lit le tableau Trello (une lecture, hors verrou) et écrit dans l'état de
chaque lot en cours `avancement` : cartes faites par le dev sur cartes du lot, compte par liste, liste de chaque carte
et heure de lecture. Une carte est faite dès que `run-lot.sh` l'a passée en Waiting for review (sa passe est poussée),
ou plus loin (Under review, Finished) ; renvoyée en Work in progress au verdict, elle repasse dans le reste à faire ;
annulée ou archivée, elle sort du total. Une lecture ratée garde le dernier compte et note l'erreur, sans compter
comme une erreur du relais.

**Installation.**

1. Copier [`cycle-lot.example.json`](cycle-lot.example.json) en `cycle-lot.json` et le remplir : les identifiants
   OpenClaw des deux agents et du compte qui poste les avis du relais, l'humain (nom, identifiant Slack), les dépôts
   GitHub et les jobs de CI exigés, les URL de production et de preview, les listes et étiquettes Trello. Les clés
   Trello se lisent dans l'environnement (`TRELLO_API_KEY`, `TRELLO_TOKEN`) ou dans la config d'OpenClaw. Clés
   facultatives, avec leur valeur par défaut :

   | Clé | Défaut | Rôle |
   |---|---|---|
   | `max_aller_retours` | 5 | Verdicts À REPRENDRE avant l'arrêt du cycle |
   | `revue_report_non_bloquants` | 3 | Revue à partir de laquelle les non bloquants deviennent des cartes du lot suivant |
   | `max_voie_courte` | 3 | Verdicts À REPRENDRE de suite en voie courte avant l'arrêt |
   | `motif_voie_courte` | CI, tests, docs | Expression régulière sur les chemins : un correctif d'après merge dont tous les fichiers y répondent passe en voie courte |
   | `job_deja_valide` | `contenu-deja-valide` | Job marqueur d'un workflow qui a sauté ses tests sur un contenu déjà validé |
   | `jobs_sautables` | `["quality", "e2e"]` | Jobs requis qui peuvent être sautés quand le job marqueur a réussi |
   | `deploiement_preview.entree_deploiement_seul` | `deploiement_seul` | Entrée `workflow_dispatch` d'un déploiement seul ; vide : dispatch simple |
   | `relais.ci_verte_min` | 15 | Minutes de CI verte sans passage de main avant le réveil ciblé du dev |
   | `relais.rappel_alerte_min`, `relais.nb_rappels_alerte` | 120, 5 | Rappels d'une alerte restée sans réponse, dans le fil et en message direct |
   | `relais.seuil_marge` | 0.8 | Part d'un `timeout-minutes` au-delà de laquelle une durée de CI donne un avis |
   | `relais.diagnostic_ci_rouges` | 3 | Rouges de suite de la CI de la release ou de la mise en production à partir desquels un diagnostic écrit est exigé avant toute relance |
   | `relais.attente_back_min` | 10 | Minutes après le vert du back avant de relancer le déploiement du front qui l'attendait |
   | `relais.file_hors_ligne_min` | 10 | Minutes de jobs en file sur des machines hors ligne avant d'annuler le run et de le relancer en entier |
   | `relais.file_runner_libre_min` | 15 | Minutes qu'un job requis peut rester en file alors qu'un runner qui lui convient est libre, avant de prévenir le dev |
   | `jobs_deploiement` | `["deploy"]` | Jobs qui déploient : un run où l'un d'eux est parti n'est jamais annulé ni relancé en entier ; seul job rouge admis quand le front attend le back |
   | `motif_front_attend_back` | `ATTENTE-BACK` | Expression régulière sur le journal des jobs rouges du front : déploiement refusé parce que le back de la même branche n'est pas encore déployé |
   | `motif_machine_refusee` | aucun | Expression régulière sur le journal des jobs rouges : la machine du run l'a refusé faute de ressources (relance entière) |
   | `ci_aiguillage.job` | aucun | Job d'aiguillage d'une CI qui choisit la machine de chaque run ; absent, les règles d'une CI aiguillée ne s'appliquent pas |
   | `ci_aiguillage.jobs_requis` | `{}` | Par application, jobs requis (et sautables avec le job marqueur) dans un run aiguillé |
   | `ci_aiguillage.motif_tranches` | aucun | Expression régulière des noms de tranches de tests (`^tranche-\d+$`) : toute tranche présente dans un run aiguillé est requise |
   | `slack_archives` | aucun | `https://<espace>.slack.com/archives` : lien du fil dans les messages directs ; absent, le message part sans lien (`CYCLE_LOT_SLACK_ARCHIVES` prime) |
2. Rendre la commande accessible aux agents : `ln -s ~/agentic-dev/cycle-lot ~/.local/bin/cycle-lot`.
3. Installer le relais : copier [`systemd/`](systemd) dans `~/.config/systemd/user/`, adapter le chemin, puis
   `systemctl --user enable --now cycle-lot-relais.timer`.
4. Donner aux agents leurs consignes (dans leur `AGENTS.md`) :
   - un message `[RELAIS DU CYCLE DE LOT …]` leur est adressé même sans mention, et la réponse est obligatoire ;
   - on ne passe la main que par `cycle-lot`, jamais par une mention Slack, car une mention entre agents ne lance
     aucun tour ;
   - aucun script ni unit qui attende l'autre agent ou la CI : c'est le relais qui attend ;
   - jamais d'appel direct au RPC `agent` du gateway depuis un exec ;
   - tout travail de plus de 30 min tourne dans une unit `<agent>-<prefixe>-…` (`dev-100-impl`, `relecteur-100-rev1`),
     sinon le relais croit l'agent inactif et le relance ;
   - la session du fil est remise à zéro à chaque étape : ce qui doit servir à une étape suivante s'écrit dans le
     dossier du lot ou dans un rapport, jamais seulement dans le fil ;
   - à partir du seuil de report de la règle de revue, le relecteur crée une `carte-report` par point non bloquant
     avant le verdict, et le dev ne corrige que les bloquants ;
   - après une CI rouge, le dev diagnostique, corrige par une PR ou relance, puis rend l'attente avec `cycle-lot
     attendre-ci --message "<diagnostic>"` ; à partir du 3e rouge de suite, le diagnostic écrit est d'abord posté dans
     le fil, et `cycle-lot arret` ne sert que pour une décision ou une action de l'humain ;
   - chaque retour en revue apporte ses preuves en réel (`--reel <dossier>` des preuves scriptées, `--reel <fichier>`
     ou `--reel inchange --motif …`), et un
     réglage de déploiement qui ne peut se poser qu'après le déploiement se déclare `--apres-deploiement`.
5. La grille de revue commune est [`GRILLE-REVUE.md`](GRILLE-REVUE.md), et les règles d'arbitrage
   [`regles-arbitrage.example.md`](regles-arbitrage.example.md), à copier en `regles-arbitrage.md`.

## Lots mobiles

`cycle-mobile` et `run-lot-mobile.sh` conduisent les lots `M<x.y.z>` d'une application mobile, dans un seul dépôt GitHub.
Ils reprennent les principes de `cycle-lot` et `run-lot.sh` (un état par lot, un relais qui tient les attentes, une carte
par passe) sans rien partager avec eux que les créneaux de passes et les verrous de la machine : un lot web et un lot
mobile peuvent tourner ensemble. Ce qui change :

- **Trois voies, trois PR** : iOS, commun, Android, chacune avec sa branche et son worktree, en brouillon et CI en pause
  jusqu'au passage de main.
- **Un banc sur l'iPad** : une PR qui change l'application compilée n'est mergée qu'après un banc vert sur sa tête, joué
  par un veilleur quand l'iPad est branché. Le banc tourne pendant la revue ; un iPad absent n'arrête jamais le lot
  (rappel toutes les 48 h), et l'humain peut y déroger par écrit.
- **Livraison sans geste d'agent** : après la CI de la release et son banc, le relais ouvre, contrôle et merge les PR vers
  `master` puis `develop`, fait compiler l'application d'essai et l'installe ; le relecteur juge les parcours de
  validation.
- **Compilations comptées** : une seule par passage de main, avis à 80 % du quota, arrêt au seuil.
- **Pause sur quota** : une limite de Claude met le lot en pause jusqu'à l'heure annoncée, sans relancer personne.

Le juge de CI, la file du veilleur et la compilation de l'application vivent dans le dépôt de l'application : leur
interface est décrite dans [`mobile/CYCLE-MOBILE.md`](mobile/CYCLE-MOBILE.md), avec les étapes, les commandes, la
configuration ([`cycle-mobile.example.json`](cycle-mobile.example.json)) et l'installation. Un exemple de dossier de lot
est dans [`exemple-lot-mobile/`](exemple-lot-mobile).

## Prérequis

Linux avec systemd en mode utilisateur (cgroups v2), Python 3.11 ou plus (bibliothèque standard seule), bash, git,
la [CLI GitHub](https://cli.github.com) authentifiée, Claude Code pour `run-lot.sh`, et un gateway OpenClaw relié à
Slack pour `cycle-lot`. Les deux dépôts suivent un flux `develop` / `release/<version>` / `master`.

## Tests

```
python3 -I tests/scenario.py           # cycle-lot : cycle complet, refus, relances, arrêts, CI rouge, panne du gateway,
                                       # preuves scriptées, observations longues
bash tests/essai-run-lot.sh            # run-lot.sh de bout en bout, sur des dépôts git locaux : trois voies, fin de lot
                                       # en script, reprises, étape CI, preuves en réel, scénario de rejeu, verrous (~7 min)
systemd-run --user --wait --pipe --quiet --working-directory="$PWD" bash tests/essai-fin-mecanique.sh
                                       # fin-mecanique.sh : passage allégé, forme ciblée, sortie2=attente, si-diff=, port=
                                       # (dans une unit : le cas du port tenu distingue l'unité du moteur)
bash tests/essai-cible-tests.sh        # cible-tests.py : sélection des tests, réduite en reprise
bash tests/essai-run-reel.sh           # run-reel.sh : passes parallèles, listes scriptées d'abord
bash tests/essai-debut-job.sh          # ci-runner/debut-job.sh : verrou de la CI locale simulé
python3 -I tests/essai-garde-passe.py  # garde-passe.py : ce que le garde des passes refuse et laisse passer
python3 -I tests/scenario-mobile.py -j 4  # cycle-mobile : chaque étape et chaque transition, pannes, iPad absent (~2 min)
bash tests/essai-run-lot-mobile.sh     # run-lot-mobile.sh : voies, pause sur quota, fin de voie, créneaux partagés
```

Aucun n'appelle un vrai service : de faux `gh`, `openclaw`, `systemctl`, `claude`, `curl`, un faux lanceur de preuves,
une fausse API Trello, un faux juge de CI et un faux veilleur iPad tiennent un monde en JSON.

## Licence

MIT, voir [LICENSE](LICENSE).
