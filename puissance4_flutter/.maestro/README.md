# Tests d'UI/UX (Maestro)

Parcours de bout en bout joués sur un vrai téléphone ou un émulateur
Android, comme le ferait un joueur : taps, saisie, retour arrière.
Ils complètent les tests de widgets (`test/`) : ici, c'est l'app entière
avec le vrai serveur.

| Flow | Ce qu'il vérifie |
|---|---|
| `01_guest_home.yaml` | Premier lancement en invité, les cinq onglets, le message d'Amis pour un invité |
| `02_normal_game.yaml` | Partie Normal contre le bot le plus faible, abandon, la défaite dans l'Historique |
| `03_settings_language_theme.yaml` | Passage en anglais puis retour au français, thème sombre, options de compte de l'invité |
| `04_guest_sign_in.yaml` | Invité qui se connecte à son compte existant : ses parties le rejoignent (T0.2.3) |

## Lancer

1. Installer Maestro (une fois) :
   `curl -fsSL "https://get.maestro.mobile.dev" | bash`.
   Il faut Java 17 ou plus.
2. Démarrer le serveur (`serverpod start`), puis installer l'app `dev` sur
   l'appareil branché (`adb devices` doit le lister). Sur un vrai téléphone,
   `localhost` désigne le téléphone lui-même : il faut donner l'IP du PC sur
   le Wi-Fi, par exemple
   `flutter run --flavor dev --dart-define=SERVER_URL=http://192.168.1.147:8080/`.
   Si l'app affiche « Hors ligne », elle ne joint pas le serveur, et les flows
   s'arrêtent dès l'entrée en invité.
3. Depuis `puissance4_flutter/` :

   ```sh
   maestro test .maestro                 # 01 à 03
   maestro test --include-tags account \
     -e EMAIL=moi@example.com -e PASSWORD='…' .maestro/04_guest_sign_in.yaml
   maestro studio                        # pour écrire un flow en cliquant
   ```

Le flow 04 a besoin d'un compte email qui existe déjà sur le serveur de dev.
Il ne tourne donc pas par défaut (tag `account`, exclu dans `config.yaml`).

## Dans la CI

Le job `e2e` de `.github/workflows/ci-cd.yml` joue les flows 01 à 03 sur
chaque pull request et avant chaque mise en production. Il démarre
PostgreSQL (conteneur de service) et le serveur en mode développement,
construit l'APK `dev` avec `SERVER_URL=http://10.0.2.2:8080/` (l'hôte vu
depuis l'émulateur), puis lance un émulateur Android (API 34) et
`maestro test .maestro`. Le rapport JUnit, les captures des échecs et le log
du serveur sont publiés dans l'artefact `maestro-results`.

## Écrire un flow

- Les textes sont des regex `FR|EN`, comme `"Démarrer|Start"`. Un flow
  passe ainsi quelle que soit la langue de l'appareil.
- Flutter fusionne souvent un titre et son sous-titre en un seul nœud
  d'accessibilité (`Langue\nFrançais`, une carte de mode). On les vise avec
  `"(?s)Titre.*"`. Pour voir l'arbre réel : `maestro hierarchy`.
- Le plateau et les cartes de bot n'ont pas de texte stable. Ils portent un
  `Semantics(identifier: …)`, que Maestro lit comme `id` :
  `board-column-0` à `board-column-6` et `bot-level-0` (le plus faible) à
  `bot-level-4`. Pour un nouvel élément sans texte, ajouter un identifiant de
  la même façon plutôt que de taper sur des coordonnées.
- `common/start_as_guest.yaml` repart d'une app neuve (`clearState`) et
  entre en invité. Les flows le réutilisent avec `runFlow`.
- `appId` est celui de l'app `dev` (`com.example.puissance4_flutter.dev`).
  Pour l'app `prod`, retirer `.dev`.
