# Grille de revue : section mobile

Complète [`GRILLE-REVUE.md`](../GRILLE-REVUE.md), sans la remplacer. Le relecteur s'en sert à l'étape `revue` de
`cycle-mobile` ; le développeur, pour la relecture de fin de voie (`run-lot-mobile.sh … fin`) et pour la contre-relecture
d'une correction. À adapter à votre dépôt.

## Preuves rattachées au commit

- **CI** : le relais n'ouvre la revue qu'après un verdict vert du juge de CI de la **base** de la PR, sur une PR
  `MERGEABLE` et un run postérieur au dernier merge dans la release. Ne rejoue pas ce jugement à la main.
- **Banc sur l'iPad** : exigé pour une PR qui change le périmètre compilé.
  - Un verdict de banc ne compte que s'il porte la tête revue, ou un commit de même empreinte de périmètre.
  - Un parcours sans `commit` ne compte que si le relais l'a rattaché à la tête. **« Ambigu » n'est pas vert** : dis-le
    dans ton rapport ; c'est un point bloquant si la carte dépend de ce parcours.
- **Dérogation** : elle n'existe que par une décision écrite de l'humain (`cycle-mobile derogation-banc … --source`).
  Sans elle, une preuve d'iPad manquante sur une carte visible de l'utilisateur est un point **bloquant**.

## Pour chaque carte

- **Simulateur et appareil** : une compilation dans le nuage ne prouve que le simulateur. Pour l'affichage, la fluidité,
  l'énergie ou la mémoire, il faut le banc ou un parcours sur l'appareil.
- **Seuils du banc** : un seuil relâché dans le diff sans décision écrite de l'humain est **bloquant**.
- **Rust** : pas de `unwrap()` ni `expect()` sur une donnée d'entrée ; `cargo clippy -D warnings` vert ; test du cas
  voisin ; types exposés aux autres langages stables, liaisons régénérées.
- **Swift** : lint strict vert ; pas de travail lourd sur le fil principal ; aucune donnée ni mode d'essai dans la variante
  livrée (**bloquant**).
- **Android** : nombre de tests JVM jamais en baisse, lint vert, aucune donnée d'essai dans la variante livrée.
- **Outillage** : aucun test ne touche l'appareil réel ; le verrou de l'iPad n'est pris que par le veilleur.
- **Identifiants** : aucun identifiant d'appareil, d'équipe ni clé App Store Connect dans le code, les tests ou les
  journaux.
- **Économie de compilations** : aucun changement qui relance des builds inutiles ; une dispense est recalculée, jamais
  crue seule ; une PR qui modifie le juge de CI n'a aucune dispense.

## Classement

- **Revue 1** : tout se corrige. Tout point, bloquant ou non, donne À REPRENDRE.
- **À partir de la revue 2** (`revue_report_non_bloquants`) : seul un point bloquant renvoie le lot. Chaque point non
  bloquant devient une carte, créée pendant la revue par `cycle-mobile carte-report`.
- **5 aller-retours au plus** (`max_aller_retours`).
- La dernière ligne du rapport est `VERDICT: À MERGER` ou `VERDICT: À REPRENDRE (…)`. Sans elle, le relais refuse le
  verdict : il tient la revue pour avortée (quota, coupure).
