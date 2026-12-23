# Online play in the game — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Players open "En ligne" on the start card, pick a name once, add
friends, invite them, and play their turns against the server at
`wss://arbre-mojo.synology.me:20301`.

**Architecture:** Three plain logic scripts, tested headless:
`TurnRecorder` writes down the turn's actions as `GameSession` accepts
them, `OnlineGame` rebuilds a `GameSession` from the server's view of a
game, and `OnlineClient` (a Node) holds the WebSocket, the device key and
the request/reply plumbing. One new view, `OnlineMenu` (a panel of the
start card), shows name, friends and games. `main.gd` wires them to the
existing board, hand, scoreboard, recap and end screen.

**Tech Stack:** Godot 4.7.2, GDScript, `WebSocketPeer`, `Crypto`, headless
test scripts in `tests/` (`godot --headless --script tests/<file>.gd`).

**Spec:** doc/specs/2026-12-21-online-multiplayer-design.md ("The app",
"Protocol", "Details settled after review"). Server side: doc/SERVER.md,
scripts/server/game_server.gd.

## Global Constraints

- CLAUDE.md: every non-trivial GDScript line commented (Python/C++
  analogies; new Godot concepts explained once); minimal code; no add-on;
  logic separate from display. One logical change per commit; commit
  only when the user has asked (they have, for this branch).
- Server address: one constant, `wss://arbre-mojo.synology.me:20301`. No
  setting to change it.
- Protocol number: `1`, equal to `GameServer.PROTOCOL` (the app export
  excludes `scripts/server/*`, so the app keeps its own copy; a test
  checks they match).
- Device key: 32 random bytes as 64 lowercase hex characters
  (`Crypto.new().generate_random_bytes(32).hex_encode()`), kept with the
  chosen name in `user://online.json`. Losing it loses the account.
- Names follow the server's rule (2 to 20 letters, digits, spaces or
  dashes, starting and ending with a letter or digit); the server is the
  judge, the app shows its refusal.
- Online games never touch `SaveGame` (no autosave, not in "Reprendre une
  partie").
- Local modes (hot-seat, free play, crosswords) must keep working with no
  network and unchanged behaviour.
- The handoff screen ("C'est moi !") is skipped online; "Rejouer" is
  hidden for online games.
- A turn in progress lives only in memory; a dropped connection starts
  the turn over from the server's state.
- Copy (French), exact: start card button "En ligne"; name prompt "Ton
  nom de joueur :"; "Ajouter"; "Bloquer"; "Nouvelle partie";
  "Accepter"; "Refuser"; "Commencer"; "Retirer"; "Débloquer";
  "Bloqués :"; "Au tour de %s"; "À toi de jouer";
  "En attente de %s"; "Connexion impossible"; "Mets le jeu à jour pour
  jouer en ligne."; "Ce nom est déjà pris."; "Nom invalide : 2 à 20
  lettres, chiffres, espaces ou tirets."; "Aucun joueur de ce nom.";
  "Tour refusé par le serveur.".
- Android: `permissions/internet=true` in the Android preset (the
  F-Droid listing will show the new permission: say so in the release
  notes).

## Review Focus

- A tile flipped in the hand, then placed: the server must replay it with
  the face the player saw (Task 1, test `place_keeps_face`).
- The connection drops (or the server is down) while the online menu or a
  game is open: the app says "Connexion impossible", nothing freezes, the
  local modes still work (Task 3, test `unreachable_server`).
- A `game_updated` push arrives for a game that isn't the one open, or
  while the turn-end animation plays: it must not replace the board
  mid-turn (Task 5, rule in `_on_game_updated`).
- The server refuses a turn the app had accepted (a stale view, another
  player ended the game): the turn stays on the board with "Tour refusé
  par le serveur." and the app re-fetches (Task 5).
- A view with 3 or 4 players where some hands are empty (end of game):
  rebuilding must not crash and counts must match (Task 2, test
  `rebuild_four_players_end`).

---

### Task 1: Faces survive the replay; record a turn as it is played; list blocked names

**Files:**
- Modify: `scripts/turn_actions.gd` (the `place` action takes `front`)
- Modify: `scripts/server/game_server.gd`, `scripts/server/accounts.gd`
  (`list_friends` also returns the names I blocked), `doc/SERVER.md`,
  the spec's protocol table, `tests/test_server.gd`
- Create: `scripts/turn_recorder.gd` (`class_name TurnRecorder`)
- Modify: `scripts/main.gd` (every turn action goes through the recorder)
- Test: `tests/test_turn_actions.gd`, `tests/test_turn_recorder.gd`

**Interfaces:**
- Produces: `place` action is now
  `{"type": "place", "row", "col", "tile", "front": bool}`; when `front`
  is present it must be a bool and the tile is set to that face before
  `place_tile` (absent = keep the current face, so old lists still work).
- Produces: `class TurnRecorder extends RefCounted` with
  `var session: GameSession`, `var actions: Array` (Dictionaries, the
  TurnActions format), `func _init(a_session: GameSession)`, and methods
  mirroring GameSession that call it and append the action only when it
  succeeded: `place_tile(row, col, tile) -> bool`,
  `remove_tile(row, col) -> Tile`, `move_tile(fr, fc, tr, tc) -> bool`,
  `move_tiles(cells: Array[Vector2i], offset: Vector2i) -> bool`,
  `flip_tile(row, col) -> bool`,
  `set_marked_for_discard(tile, marked) -> bool`, `reset_turn() -> void`
  (records `reset` and keeps the earlier actions: the server replays the
  list in order). Tiles are written as their index in
  `session.pool.tiles`.
- Produces: the `list_friends` reply is `{"friends": [...], "blocked": [names]}`,
  `blocked` being the display names I blocked, sorted case-insensitively
  (`Accounts.blocked_by(me: String) -> Array[String]`).

- [ ] **Step 1: Failing tests.** In `tests/test_turn_actions.gd` add
  `_test_place_keeps_face`: in a fresh `GameSession.new(2, dictionary)`
  take a hand tile with a back letter, `flip()` it, then
  `TurnActions.apply(copy, [{"type": "place", "row": 0, "col": 0, "tile": i, "front": false}])`
  on a `SaveGame.from_data(SaveGame.to_data(session))` copy whose tile
  still shows its front; check `copy.board.tile_at(0, 0).is_showing_front() == false`;
  and `"front": "yes"` → `apply` returns false.
  New `tests/test_turn_recorder.gd` (same skeleton as the other tests):
  `_test_replay_matches_live` — play a valid first word through a
  `TurnRecorder` (place three tiles, flip one in the hand before placing
  it, move one, remove and re-place one, mark one for discard), then
  replay `recorder.actions` with `TurnActions.apply` on a copy made from
  `SaveGame.to_data` *before* the turn: same `board` contents and faces,
  same `turn_points()`, both `can_end_turn()`; `_test_refused_not_recorded`
  — `place_tile` on an occupied cell returns false and `actions` stays
  empty; `_test_reset_recorded` — after a reset the replayed board is
  the turn-start board.
  In `tests/test_server.gd` add `_test_blocked_listed`: after A blocks
  B, A's `list_friends` reply has `"blocked": ["B"]` (B's display name)
  and no B in `friends`; after `unblock`, `"blocked": []`.
- [ ] **Step 2: Run** `godot --headless --script tests/test_turn_actions.gd`
  and `.../test_turn_recorder.gd`: FAIL (no `front`, no `TurnRecorder`;
  run `godot --headless --import` first so the class is known).
- [ ] **Step 3: Implement** `Accounts.blocked_by`, the `blocked` field
  of the `list_friends` reply (update doc/SERVER.md and the spec's
  protocol table), the `front` field in `TurnActions._apply_one`
  and `TurnRecorder` (place records `tile.is_showing_front()` at the time
  of placing).
- [ ] **Step 4: Route main.gd's turn actions through a recorder.** Add
  `var _turn: TurnRecorder`, set to `TurnRecorder.new(_session)` in
  `_begin_turn` (and after the session changes); the board/hand/discard/
  reset handlers call `_turn.…` instead of `_session.…` for turn-based
  games (free play unchanged). Local play behaves exactly as before.
- [ ] **Step 5: Run all tests** (loop over `tests/*.gd`, grep for
  `SCRIPT ERROR` and `FAIL`): all pass; `godot --headless --quit-after 120`
  on the game prints no new error (the two exit messages about leaked
  instances and resources already appear on `main`).
- [ ] **Step 6: Commit** in two commits: "Tell players whom they
  blocked" (server files, test_server.gd, docs) and "Record each turn's
  actions, faces included" (the rest).
- [ ] **Step 7: Server package**: raise `build` in `flake.nix` to
  `"0003"`, `nix build .#server-spk`, copy it to `~/Téléchargements/`
  for the user to install (the server must know `front` and send
  `blocked` before any app relies on them). Commit "Bump the server package build to 0003".

### Task 2: Rebuild a game from the server's view

**Files:**
- Create: `scripts/online_game.gd` (`class_name OnlineGame`, static
  functions only)
- Test: `tests/test_online_game.gd`

**Interfaces:**
- Consumes: the view `{"online": {...}, "me": int, "game": data|null}`
  where `data` is `SaveGame.to_data` minus other hands and `undrawn`,
  plus `hand_counts: [int]` and `bag_count: int`
  (`GameServer._view`).
- Produces: `static func session_from_view(view: Dictionary, dictionary: FrenchDictionary) -> GameSession`
  (null if `game` is null or malformed): every other player's hand is
  filled with placeholder tiles taken from the unknown tiles (not on the
  board, not in my hand), `hand_counts[p]` of them; the remaining unknown
  tiles become the bag, so `bag.remaining_count() == bag_count`; then
  `SaveGame.from_data`. `static func my_id(view) -> int` (= `view["me"]`),
  `static func is_my_turn(view) -> bool`
  (`online.status == "playing"` and `turns.current_player_id == me`).

- [ ] **Step 1: Failing tests** in `tests/test_online_game.gd`. Build
  views with a local helper `_view_of(session, me)` that does what
  `GameServer._view` does (copy it; tests may also call a real
  `GameServer` on a temp dir instead — pick one, keep it short).
  `_test_rebuild_two_players`: my hand's tile indexes and faces match
  the original; the other hand has the original's size;
  `bag.remaining_count()` equals the original's; scores, current player,
  `play_time`, `player_names` match; no tile appears twice across board,
  hands and bag. `_test_rebuild_four_players_end`: 4 players, the bag
  emptied and one hand empty — no crash, counts match.
  `_test_waiting_game_is_null`: `game: null` → null. `_test_malformed`:
  `hand_counts` missing or larger than the unknown tiles → null.
- [ ] **Step 2: Run, FAIL.**
- [ ] **Step 3: Implement** `OnlineGame`.
- [ ] **Step 4: Run, PASS** (and all tests).
- [ ] **Step 5: Commit** "Rebuild an online game from the server's view".

### Task 3: The connection

**Files:**
- Create: `scripts/online_client.gd` (`class_name OnlineClient extends Node`)
- Test: `tests/test_online_client.gd` (a real `Server` node on a free
  local port, as `tests/test_server_socket.gd` does, driving both nodes'
  `_process` by hand)

**Interfaces:**
- Produces: constants `URL := "wss://arbre-mojo.synology.me:20301"`,
  `PROTOCOL := 1`, `SETTINGS_PATH := "user://online.json"`.
  `var url := URL` and `var settings_path := SETTINGS_PATH` (tests point
  them elsewhere). Signals `game_updated(game_id: String)` and
  `disconnected`. `func saved_name() -> String` ("" before the first
  hello). `func connect_as(name: String = "") -> String` — a coroutine
  (`await` it): opens the socket if needed, sends `hello` with the key
  (made and saved on first use) and the name when given; returns "" when
  in, else the error code (`unknown_key` means "ask for a name";
  `update_required`, `bad_name`, `name_taken`, `too_many_accounts`,
  `revoked`, or `unreachable` after 10 s without an open socket). On
  success saves the name. `func request(type: String, fields := {}) -> Dictionary`
  — a coroutine: sends `{type, id, …fields}`, returns the reply with the
  same id (`{"error": "unreachable"}` if the socket closes or 10 s pass).
  `func is_online() -> bool`.
- Polls the socket in `_process`; replies are matched by `id`; a
  `game_updated` push emits the signal.

- [ ] **Step 1: Failing tests.** `_test_protocol_matches_server`
  (`OnlineClient.PROTOCOL == GameServer.PROTOCOL`);
  `_test_first_hello_needs_a_name` (`connect_as()` → `"unknown_key"`,
  then `connect_as("Zoé")` → `""`, `saved_name() == "Zoé"`, the settings
  file holds a 64-hex key); `_test_second_run_reconnects` (a new client
  with the same settings file: `connect_as()` → `""`);
  `_test_request_reply` (`request("list_friends")` → a reply whose
  `"friends"` is `[]` and whose `"id"` is the one sent); `_test_push` (two clients, A invites B: B's `game_updated`
  fires); `_test_unreachable_server` (url on a closed port →
  `connect_as()` returns `"unreachable"` within the timeout, shortened
  for the test via `var timeout_seconds := 10.0`).
- [ ] **Step 2: Run, FAIL.**
- [ ] **Step 3: Implement** `OnlineClient`.
- [ ] **Step 4: Run, PASS** (and all tests).
- [ ] **Step 5: Commit** "Connect to the online server".

### Task 4: The online menu

**Files:**
- Create: `scripts/online_menu.gd` (`class_name OnlineMenu extends VBoxContainer`)
- Modify: `scenes/main.tscn` (an "Online" panel in the start card's
  `Items`, next to `SavedGames`, hidden; an "En ligne" button in
  `StartMenu` under ResumeButton, orange like it), `scripts/start_card.gd`
  (the button shows the panel; `show_menu` hides it), `scripts/main.gd`
  (an `OnlineClient` child node, created in `_ready`; the menu gets it)
- Test: `tests/test_online_menu.gd` (the static helpers below)

**Interfaces:**
- Consumes: `OnlineClient` (Task 3).
- Produces: `signal game_opened(game_id: String)`, `signal back`,
  `var client: OnlineClient`, `func open() -> void` (connects; shows the
  name prompt on `unknown_key`, the error copy otherwise, else the lists).
  Static, tested: `static func sorted_friends(friends: Array, filter: String) -> Array`
  (online first, then mutual, then by name, case-insensitive; `filter`
  keeps names containing it, case-insensitive) and
  `static func describe_game(game: Dictionary, me: String) -> String`
  (from a `list_games` entry: "Invitation de Max", "En attente de Léa,
  Zoé", "À toi de jouer · Max 12, Zoé 8", "Au tour de Zoé · …",
  "Terminée · …").
- Layout (one column, scrolling like SavedGames): name line; friends
  (filter LineEdit, list rows "Name · en ligne/mutuel" with "Retirer"
  (`remove_friend`) and "Bloquer" (`block`); add LineEdit + "Ajouter";
  below, "Bloqués :" and one row per blocked name with "Débloquer"
  (`unblock`), shown only when the list isn't empty); games (rows from `describe_game`, a row
  opens the game, invitations get "Accepter"/"Refuser", the creator of a
  waiting game gets "Commencer"); "Nouvelle partie" (check 1 to 3
  friends, then "Inviter"); "Retour". Refresh lists on open and on
  `client.game_updated`. Follow doc/ART_DIRECTION.md and the existing
  card's theme; no new art.

- [ ] **Step 1: Failing tests** for `sorted_friends` and
  `describe_game` with the examples above.
- [ ] **Step 2: Run, FAIL.**
- [ ] **Step 3: Implement** the menu and its scene nodes.
- [ ] **Step 4: Run all tests, PASS.** Headless screenshot at 480×854
  against a local server (`serve --port 47391 --data <tmp>` and
  `client.url` pointed at it) with two accounts, a friend and an
  invitation: the panel fits the card and scrolls.
- [ ] **Step 5: Commit** "Add the online menu: name, friends, games".

### Task 5: Playing an online game

**Files:**
- Modify: `scripts/main.gd`, `scripts/end_screen.gd` (hide "Rejouer"
  when asked), `scenes/main.tscn` only if a label is needed
- Test: manual against a local server (two clients), plus all tests

**Interfaces:**
- Consumes: `OnlineGame.session_from_view`, `OnlineGame.is_my_turn`,
  `OnlineClient.request`, `OnlineMenu.game_opened`, `TurnRecorder.actions`.
- Produces in main.gd: `var _online_game := ""` (empty = local game),
  `var _online_view: Dictionary`, `func _open_online_game(game_id: String)`
  (`get_game`, rebuild, `_start_session` without handoff),
  `func _viewer_id() -> int` (local: current player; online: `me`) used
  by `_hand()` and the hand view, so the hand shown is always mine.

- [ ] **Step 1: Open a game.** `game_opened` → `_open_online_game`:
  fetch, rebuild, show board/hand/scoreboard; no `SaveGame` call when
  `_online_game != ""`; handoff skipped; the play clock counts only on my
  turn (`_is_play_clock_running` also requires `OnlineGame.is_my_turn`).
  Not my turn: board, hand, discard tray, hand tools, reset and "Fin du
  tour" ignore input (disable the buttons; make drops refuse via the
  existing `_can_drop_data` paths or by hiding the controls — choose the
  smallest change) and the status line reads "Au tour de %s".
- [ ] **Step 2: Send a turn.** "Fin du tour": local `can_end_turn()`
  first (same messages); then `request("submit_turn", {game, actions: _turn.actions, seconds})`
  where `seconds` is `play_time` gained since the game was opened; on
  success play the existing turn-end animation, then rebuild from the
  returned view; on error show "Tour refusé par le serveur." and
  re-fetch.
- [ ] **Step 3: Pushes.** `client.game_updated(id)`: if `id` is the open
  game and no turn-end animation is running and it isn't my turn in
  progress with actions, re-fetch, rebuild and show the recap (scores
  since last seen, `_score_recap.remember_scores` before rebuilding).
- [ ] **Step 4: Game over** → the existing end screen with "Rejouer"
  hidden; "Menu" returns to the online menu. The ☰ "Nouvelle partie"
  leaves the online game (no confirmation needed: nothing is lost
  server-side); add "Abandonner la partie" (`end_game`) only if the user
  asks — not in this plan.
- [ ] **Step 5: Manual check** with two clients (two `XDG_DATA_HOME`
  dirs, one local server): create, accept, play two turns each; end the
  game from client B while client A has a turn in progress, then A sends
  it: "Tour refusé par le serveur." and the finished game; play another
  game to its end screen. All tests still pass.
- [ ] **Step 6: Commit** "Play online games".

### Task 6: Ship it

**Files:**
- Modify: `export_presets.cfg` (Android `permissions/internet=true`),
  `doc/TODO.md` (section 5: online play in the game done; remove the
  "online games in Reprendre une partie" wording, which the spec rules
  out), `doc/SERVER.md` (the app side in one paragraph)
- Test: all tests; `nix build .#android` (or the repo's usual Android
  build) still succeeds.

- [ ] **Step 1:** make the changes; run all tests and the Android build.
- [ ] **Step 2:** on the phone (wireless adb): install the debug build,
  play a turn against the real server with a second client on the PC.
- [ ] **Step 3: Commit** "Let Android reach the online server".
