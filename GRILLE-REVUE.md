# Grille de revue d'un lot

Grille commune : le relecteur s'en sert pour la revue (étapes `revue` et `revue-livraison` de `cycle-lot`), l'agent
développeur pour sa relecture de fin de lot (cadre de la passe FIN de `run-lot.sh`). Les mêmes critères des deux
côtés : moins de surprises en revue, donc moins d'aller-retours. Le cycle s'arrête au 5e verdict À REPRENDRE, et à partir
de la 3e revue les points non bloquants partent en cartes du lot suivant (valeurs par défaut, réglables dans
`cycle-lot.json` : `max_aller_retours`, `revue_report_non_bloquants`).

## Les règles du projet

Les règles d'arbitrage du projet (`regles-arbitrage.md`) tranchent les décisions de l'agent développeur et servent de
référence à chaque point de revue.

## Pour chaque carte

- **Conforme à la carte et aux arbitrages** (`arbitrages.md` du dossier du lot) : tout ce que la carte demande, rien de
  plus.
- **Tests** : un test qui échoue sans la correction et passe avec, plus le test du cas voisin, dont le comportement ne
  change pas. Couverture suffisante du code ajouté.
- **Appelants vérifiés** : chaque fonction modifiée est relue avec ceux qui l'appellent, côté back et côté front.
- **Rien hors du périmètre** : pas de changement sans carte ni arbitrage.
- **Même donnée, même rendu** partout où elle apparaît (écran, export, document) : même texte, même valeur, même unité.
- **Textes pour l'utilisateur** : dans sa langue, sans jargon technique ni nom de champ.
- **Lisibilité** : noms explicites, pas de commentaire inutile, pas de code mort.
- **Sécurité basique** : pas de secret dans le code, pas d'injection, entrées validées, dépendances sans avis critique.
- **Parcours Playwright** sur la version déployée du lot pour chaque carte visible de l'utilisateur : le parcours de la
  carte, puis un parcours voisin non touché (non-régression). Captures jointes au rapport.
- **Preuve en réel** pour chaque critère qui dépend d'un service externe (modèle d'IA, base de données hébergée, e-mail,
  captcha, source de données, stockage) : de préférence une preuve scriptée dans le dossier des preuves du dépôt
  (`tests/reel/` par défaut), écrite avec la carte et jouée par le lanceur sur la préproduction ; ta consigne donne les
  rapports (`rapport.md`), les commits servis, les preuves non jouées et celles de classe M. **Une preuve scriptée verte
  ne se rejoue pas à la main : tu lis son code dans le diff** (famille « Preuve qui ne prouve pas son critère », plus
  bas). Tu joues ou juges toi-même les non jouées (avec leur motif) et les classes M. Pour une carte sans preuve scriptée,
  la commande ou le parcours joué et son résultat sont dans le fichier que l'agent développeur donne à `cycle-lot passe
  --reel`. Un test sur des données fabriquées ne prouve pas que le service répond : un traitement qui n'a jamais tourné
  sur le vrai service avant la revue coûte des aller-retours, et peut encore échouer en production. À chaque retour en
  revue, l'agent développeur rejoue ces preuves sur la tête de la reprise (`--reel <dossier>`) ou écrit pourquoi la
  reprise ne touche aucun critère joué en réel (`--reel inchange --motif "…"`) : vérifie ce motif contre le diff, un
  motif faux est bloquant.
- **Réglages de déploiement** : chaque variable d'environnement, workflow à lancer, donnée à republier ou migration que la
  carte suppose est déclaré (`cycle-lot reglage <v> --ajouter`). Écrit seulement dans la PR, il est oublié à la
  livraison. Un réglage qui ne peut se poser qu'après le merge ou le déploiement se déclare `--apres-deploiement` ; une
  observation longue (relevé de 12 ou 24 h), `--observation` : elle ne retient pas le lot.

## Preuve qui ne prouve pas son critère

Une preuve scriptée verte n'est pas rejouée : c'est son code qui se relit, dans le diff de la carte (dossier des preuves
du back et du front). Le risque n'est plus l'oubli de la preuve, mais la preuve qui passe vert sans juger le critère.
Pour chaque preuve du diff :

- **Elle juge le critère de la carte, tout le critère** : la valeur, le texte ou le pixel que la carte exige, pas un
  substitut plus faible (un statut 200 au lieu du contenu, « au moins un élément » au lieu du compte exact, une seule
  largeur d'écran quand la carte en nomme trois).
- **Elle peut rougir** : sans la correction de la carte, elle échouerait. Une référence régénérée dans la même passe que
  le code qu'elle juge (plancher, capture, réponse figée) ne prouve rien tant que son diff n'est pas relu et justifié.
- **Elle joue contre la préproduction**, sur le commit servi que son rapport nomme, et ne remplace pas le service par un
  double (réponse interceptée seulement là où la carte le prévoit, et dit au rapport).
- **Sa situation, son budget et sa classe sont honnêtes** : une preuve T qui se déclare toujours « situation absente »,
  un coût déclaré à 0 pour un appel payant à un service externe, une preuve M rangée en S, une quarantaine datée posée
  pour faire passer un rouge.
- **Ses seuils viennent de la carte ou d'une mesure** (preuves stochastiques : N tirages et seuil des bancs existants),
  jamais relâchés pour passer.
- **Ses pièces gardent ce qu'elle a jugé** (corps de la réponse, capture), sans secret.

Une preuve qui ne prouve pas son critère est un point de revue de la carte : le critère est alors sans preuve en réel,
donc BLOQUANT s'il dépend d'un service externe. Nomme la famille (« preuve qui ne prouve pas son critère ») et les
autres preuves du lot qui ont la même faiblesse.

## Scénario de rejeu (cartes marquées `rejeu`)

Une carte qui touche une partie du code jugée sur la durée (ingestion de données, traitement en flux, ordonnancement :
les chemins surveillés par la commande `rejeu` de la liste de fin de lot) arrive avec son scénario de rejeu,
`<lot>/etudes/rejeu-<carte>.md`, devenu un cas du banc de rejeu du dépôt. Une carte qui touche ces chemins sans être
marquée `rejeu` dans `etapes.txt` est déjà un point de revue (`git diff --name-only`). Pour chaque carte marquée, trois
vérifications :

- **Le scénario existait avant le premier commit de la carte** : le prompt de la passe de la carte
  (`<LOGS>/<PREFIX>-<étape>.prompt.md`, écrit avant la passe) contient la section « Scénario de rejeu de la carte N »,
  et elle est identique au fichier `etudes/rejeu-<carte>.md` d'aujourd'hui (ou ses changements sont motivés dans la
  passation : un événement ajouté, jamais un critère relâché). `impl` refuse de démarrer sans ce fichier ; un scénario
  réécrit ensuite, d'après le code, ne prouve rien : il décrit ce que le code fait, pas ce que la carte exige.
- **Le rejeu est rouge sur la base et vert sur la tête**, quand la carte corrige un défaut : les deux rapports sont
  joints au lot, celui de la base nomme la tête et le cas du scénario, et le rejeu complet de la fin de lot (commande
  `rejeu` du rapport de la partie mécanique) est vert sur la tête revue, pas « sans objet » ni « non joué ». Un rejeu
  vert des deux côtés ne prouve pas la correction. Les deux se jouent à graine égale, sur la graine de référence du
  banc quand il en a une.
- **Aucune tolérance ajoutée sans carte nommée** : dans le diff des tolérances du banc de rejeu, chaque tolérance
  nouvelle nomme sa carte et sa date ; une tolérance élargie (fenêtre, durée, périmètre) se juge comme une nouvelle.
  Une tolérance se retire avec la carte qui corrige son défaut, elle ne s'ajoute jamais pour faire passer.

Un manquement à l'une des trois laisse le critère de la carte sans preuve : BLOQUANT (une seule fenêtre observée en
réel ne suffit que parce que le rejeu juge la durée entière). Nomme la famille et les autres cartes marquées du lot qui
ont le même manque.

## Classement des points

- **BLOQUANT** : enfreint une règle du projet, régression, carte non faite, critère d'acceptation non tenu ou sans
  preuve en réel quand il dépend d'un service externe (une preuve scriptée qui ne prouve pas son critère compte comme
  absente), test absent sur une correction, carte marquée `rejeu` qui manque l'une des trois vérifications du scénario
  de rejeu.
- **NON BLOQUANT** : défaut réel, sans risque pour l'utilisateur ni perte d'information (libellé, cohérence, test du
  cas voisin manquant, lisibilité).
- **HORS PÉRIMÈTRE** : idée ou défaut ancien que le lot n'a pas touché. Il devient une carte de la version suivante et
  n'entraîne pas À REPRENDRE.

Verdict, selon le numéro de la revue (valeurs par défaut) :

- **Revues 1 et 2 : tout se corrige.** **À REPRENDRE** dès qu'il reste un point BLOQUANT **ou** NON BLOQUANT.
- **À partir de la 3e revue : seul un point BLOQUANT renvoie le lot.** Chaque point NON BLOQUANT devient une carte du lot
  suivant, créée pendant la revue par `cycle-lot carte-report` ; l'agent développeur ne le corrige pas dans ce lot. Sans
  bloquant, le verdict est **À MERGER**.
- **5 aller-retours au plus** : le 5e À REPRENDRE arrête le cycle, l'humain décide.
- **Un point découvert après la 1re revue dans du code inchangé depuis** est NON BLOQUANT, sauf s'il touche la sécurité :
  la 1re revue était le moment de le voir. Les points « vus tardivement » rallongent la boucle sans rien apprendre de la
  correction.
- **Voie courte** : après le merge du lot, un correctif qui ne touche que la CI, les tests ou la documentation se relit
  sur son diff, sans preview ni parcours Playwright, hors compteur d'aller-retours.

## Rapporter tout, dès la première revue

- La première revue est exhaustive : tous les points, avec `fichier:ligne`, le constat, la correction attendue et la
  carte concernée. Pour chaque carte, un tableau « critère d'acceptation | vérifié comment | résultat » : un critère
  sans ligne n'a pas été regardé. « Non vérifiable » se justifie, et devient un point bloquant si le critère dépend
  d'un service externe que l'agent développeur devait jouer en réel.
- Pour chaque point, nomme la **famille** du défaut et ses variantes voisines connues (autres tournures, autres
  écrans, autres chemins du même code) : l'agent développeur corrige la famille, pas le cas rapporté.
- Une revue de correction vérifie chaque point du rapport précédent, puis ce que les corrections touchent (diff de la
  reprise depuis la tête revue, plage donnée par le relais ; appelants, tests). Pas de nouvelle revue complète. Un défaut non bloquant découvert tard dans du code que le lot n'a pas modifié devient une
  carte de la version suivante. Un défaut bloquant reste toujours un point bloquant.

## Corriger la famille, pas le cas (agent développeur)

Une correction au cas par cas laisse passer la variante suivante du même défaut, et chaque variante coûte un
aller-retour de plus sur le même point. Pour chaque point du rapport :

1. Énumère les variantes voisines du défaut (table de cas dans la PR), au-delà de l'exemple du relecteur.
2. Écris un test paramétré qui les couvre et qui rougit, plus le test du cas voisin qui ne doit pas changer.
3. Corrige à la racine, puis vérifie les appelants.
4. Avant `cycle-lot passe`, une passe distincte relit le diff de la reprise avec cette grille, avec pour seule consigne
   de chercher ce que la correction casse, oublie ou laisse passer (contre-relecture). Son rapport est exigé par
   `cycle-lot passe --contre-relecture`.

## Format du rapport

1. Tableau carte -> verdict (validée / à reprendre) et justification.
2. Points BLOQUANTS, puis NON BLOQUANTS, numérotés (N1, N2…) : `fichier:ligne`, constat, famille du défaut,
   correction attendue, carte. À partir de la 3e revue, chaque point non bloquant porte le lien de sa carte reportée.
3. Points HORS PÉRIMÈTRE proposés pour la version suivante.
4. Tests joués (ciblés, Playwright) et leurs résultats.
5. Dernière ligne : `VERDICT: À MERGER` ou `VERDICT: À REPRENDRE`.
