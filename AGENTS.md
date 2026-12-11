# Flutter & Serverpod project

This project is a Flutter app (frontend) backed by a Serverpod server (backend). Always build the app's backend with Serverpod.
Build for multiple users. Authentication uses Serverpod's **native auth module** (`serverpod_auth_idp_*`, email identity provider + JWT sessions), already wired up by the `serverpod create` scaffold in `puissance4_server/lib/server.dart` and the generated `email_idp_endpoint.dart`/`jwt_refresh_endpoint.dart` — do NOT bridge to Firebase Auth. On the Flutter side, sign-in/sign-up/sign-out go through `SignInWidget` and `client.auth.*` (see the `serverpod-auth` skill), never custom endpoints. Game-specific profile data (username, thumbnail, Elo) lives in our own `User` model, linked to the module's `AuthUser` via a nullable `authUser` relation (nullable so a local guest — E0 — can exist before ever signing in).

## The app

Puissance 4 (Connect Four) with four game modes, all rendered by **one** game screen:

- **Normal** — vs a bot running on the phone, playable offline. Stored in `OfflineMatchResult` (`database: sync`, serverpod_offline_sync). No Elo.
- **Classé** — vs a bot played **by the server** (`RankedEndpoint`), which validates every move; Elo (K = 32) updated at the end with an `EloHistory` row.
- **Multijoueur** — 1v1 via a 6-char room code (`MultiplayerEndpoint`), real time over Serverpod streams. No Elo.
- **Face à face** — two players on the same phone (`GameLaunch.faceToFace`, two `HumanSeat`s). Only offered on the Jouer screen while the phone lies flat (`isFlatProvider`); always offered without motion sensors (web, desktop — `motionSensorsProvider`). Offline, not recorded, no Elo.
- **Replay** of any finished game from the history (moves are stored for every mode).

Key pieces:

- `puissance4_rules/` — pure-Dart workspace package shared by server and app: Connect Four rules (`Connect4Rules`), the bot levels (`BotLevel`: 5 RL networks, `forElo` for Classé), `NetworkBot` + `Mcts` + `TacticalGuard`, the network in pure Dart (`ConnectFourNet`, weights read straight from the `.tflite`) and the review's exact search (`MoveAnalysis`). Tests: `dart test` in that package.
- **RL bots (E5)**: every bot plays with its RL network — no heuristic bot. The `.tflite` models live in `puissance4_flutter/assets/models/` and `puissance4_server/assets/models/` (deployed by Serverpod Cloud). Normal: on the phone (`NetworkBotBrain`: TFLite in a background isolate on Android/iOS, `ConnectFourNet` on desktop), no server call, so it works offline. Classé: the server plays `BotLevel.forElo(elo)` with `ConnectFourNet` in an isolate (`BotNetworks`). On the web, Normal is the exception: the browser asks the server (`BotEndpoint.chooseColumn`, `ServerBotBrain`), the phone still plays on-device. `bot_seed.dart` seeds the levels into the `Bot` table under their fixed ids. Models come from `rl_training/notebooks/` (levels = `LEVELS` in section 7).
- Flutter `features/game/`: `GameScreen` only reads a `GameSnapshot` from a `GameEngine` passed in a `GameLaunch`. Engines: `LocalGameEngine` (rules on the phone, seats = human or on-device `BotBrain`), `ServerGameEngine` (server decides — Multi & Classé), `ReplayGameEngine` (moves from history). Never build a mode-specific board or game screen.
- Server `lib/src/game/`: `ServerGame` (Multi + Classé state machine, DB is the source of truth, row locks, idempotent scheduled checks), `GameEndpoint` (`watchPartie`, `playMove`, `abandon`, `getActivePartie`), `GameStream`/`followPartie` (per-client stream + presence).
- **No ghost games**: a server `Partie` is only created once both sides are known (Multi rooms live in memory while the host's stream is open), and every `inProgress` game always has a scheduled end (60 s per move, 15 s disconnect grace, `resumePending` at boot). Games cancelled before any human move end as `EnumStatut.abandoned` (excluded from history/stats/Elo).
- **Assistant & dashboard (E16, `doc/06-assistant-mcp.md`)**: `packages/assistant_contracts` (pure Dart: JSON contracts in `contracts/` — edit them, then `dart run tool/generate.dart` in that package — plus the shared domain) and `packages/assistant_ui` (Flutter, no Serverpod, no Riverpod; wired in `features/assistant`). Server `lib/src/assistant/`: data sources, `DashboardStore`, MCP tools (bound to one player, never a `userId` argument), orchestrator and privacy filter. Endpoints exchange contract JSON strings. Development-only MCP server on `127.0.0.1:8095/mcp` (Serverpod token; `tool/mcp_token.dart` for Claude Code `headersHelper`). Real-LLM evals: `dart test -t eval --run-skipped` in the server package.
- **Redis/cluster-ready**: only `GameScheduler` (`server_game_config.dart`), `RoomStore` (`multiplayer_config.dart`) and `PresenceStore` / `ShakeMatcher` (`friends_config.dart`: who is online, shake-to-add pairing) are in-memory; swap them for shared implementations when enabling Redis.

## Architecture

Follow **MVVM, feature-first**, in both packages — see `doc/03-Backlog-Epics-UserStories.md` for the feature list and `doc/latex/cahier-des-charges.tex` for the full rationale:

- `puissance4_flutter/lib/features/<feature>/{model,view,viewmodel}` — required folder names for the course. `model` = plain business models/rules **and** repositories (Serverpod client calls, local storage), `view` = widgets, `viewmodel` = Riverpod Notifiers/Providers (state + presentation logic, testable without mounting a widget). No separate `UseCase` class per action, no full Clean Architecture ceremony.
- `puissance4_server/lib/src/<feature>/` — one endpoint group per feature/epic.
- **l10n (E11)**: every user-facing text is in `puissance4_flutter/lib/core/l10n/app_fr.arb` (template) and `app_en.arb` — widgets use `context.l10n.key`, viewmodels/engines without a `BuildContext` read `l10nProvider`. Models and engines return codes (enums such as `GameNotice`, `UsernameProblem`), never display text. Server data in French (bot names/descriptions) is translated client-side (`bot_labels.dart`).
- New feature-specific code must be added inside the matching feature folder, not in global `screens/`, `models/`, `services/` folders. The one exception is `puissance4_flutter/lib/core/` (`theme/`, `widgets/`) for cross-cutting design-system pieces — the color palette (`AppPalette`, light and dark, read with `context.colors` — never `Colors.white70` or a local `Color(0xFF...)`) and small reusable widgets shared across features (e.g. `ComingSoonTab`) — since duplicating those per feature is exactly what a design system exists to avoid.

The user starts the server and Flutter app with `serverpod start`. There is no need to check if the server is running: make the changes and call the `serverpod` MCP tools as needed. If the server is not running, an informative error message will be received from the MCP server. Then STOP and ask the user to start it. NEVER start the server yourself. The Flutter app is started along with it, or can be launched from the MCP tool `spawn_flutter_app`.

While running, `serverpod start` watches for file changes to run incremental code generation and hot reload both the server and the Flutter app.

Calling `serverpod generate` directly is not needed, but might be useful to troubleshoot when an incremental generation fails.

ALWAYS use the MCP server instead of the command line. Use the MCP server to:

- `create_migration` and `apply_migrations` for database (after you change data models).
- `create_repair_migration` if the database has drifted out of sync with the migrations.
- `tail_server_logs` to read logs from the server.
- `tail_flutter_logs` to read the raw stdout/stderr of the Flutter app.
- `hot_reload` / `hot_restart` to reload or restart the server and the Flutter app. ALWAYS call `hot_restart` after doing changes in the Flutter app that may not work with normal hot reload (which is automatically applied).
- `spawn_flutter_app` to start a Flutter app declared under `serverpod: flutter_apps:` in the server `pubspec.yaml`.
- `get_flutter_app_dtd` (Dart tooling daemon) for connecting to the app through the `dart` MCP.

NEVER edit generated code. The server's `lib/src/generated/` directory and the whole `puissance4_client` package are rewritten by the code generator. Change the `.spy.yaml` models, the endpoints, or `lib/server.dart` instead.

Migrations are a narrow exception: the `migration.sql` of a generated migration MAY be edited by hand when the generated SQL would lose data — to add a data transformation, or to reach a destructive change through non-destructive steps. Never touch the other files in the migration directory, and keep the schema the SQL ends up with identical to `definition.sql` — new databases are created from that file and never run `migration.sql`.

Only when the server cannot be started at all, fall back to the CLI in the server package:

- `serverpod generate` to regenerate the client and the generated server code.
- `serverpod create-migration` after changing a model with a `table` (add `--force` for destructive changes). It only writes the migration; `serverpod start` applies pending migrations when it boots the server.

Tests need no Docker. `config/test.yaml` sets `database.dataPath`, so Serverpod starts and manages the test database (an embedded PostgreSQL) itself, and the project's `docker-compose.yaml` is not used for it. Just run `dart test` in the server package.

UI/UX end-to-end tests are Maestro flows in `puissance4_flutter/.maestro/` (see its README): text selectors are `FR|EN` regexes, and widgets without stable text carry a `Semantics(identifier: …)` (`board-column-N`, `bot-level-N`) read as Maestro `id`s.

Checklist after doing changes, in this order:

- `dart analyze` (CLI)
- `dart format` (CLI)
- `create_migration` and `apply_migrations` (MCP - only if necessary)
- Do `serverpod` MCP `hot_restart` if required (hot reload is done automatically). Will also hot restart Flutter app
- Run tests, if applicable (`dart test` in the server package)
- Check `serverpod` MCP `tail_server_logs` and `tail_flutter_logs` for any issues.

If the user asks you to test the app:

1. Use `get_flutter_app_dtd` (`serverpod` MCP) to get the Flutter app's DTD
2. Pass the DTD to `connect_dart_tooling_daemon` (`dart` MCP) to connect to the app
3. Use `flutter_driver` (`dart` MCP) to navigate through the app

The app is launched from `puissance4_flutter/lib/driver.dart`, which starts the Flutter driver extension with text entry emulation turned off so the app stays usable by hand. To let the driver type, set `enableTextEntryEmulation: true` there and `hot_restart` the app.

