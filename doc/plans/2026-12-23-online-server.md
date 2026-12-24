# Online server — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** the headless Godot server of online play: operator invites, games stored between turns, each turn replayed and checked with the game's own rules, per-player views that hide the others' hands and the bag. The app side, the Synology package and the network come later.

**Architecture:** pure logic (`TurnActions`, `ServerAccess`, `GameServer`) testable without sockets; a thin `server.gd` node does the WebSocket I/O and the command line. Games are stored as `SaveGame` data plus an `online` section.

**Tech Stack:** Godot 4.7 GDScript, `TCPServer` + `WebSocketPeer`, `HashingContext`, `Crypto`.

**Spec:** doc/specs/2026-12-21-online-multiplayer-design.md

> **Revised 2026-12-23, after Tasks 1–5 were built:** the operator's
> invite tokens (Task 3, `ServerAccess`) and the game codes were replaced
> by accounts with chosen names, friends and invitations
> (`scripts/server/accounts.gd`; see the spec's "Identity" and
> "Friends"). Task 3 below and the codes in Task 4 describe the first
> version.

## Global Constraints

- Every non-trivial GDScript line commented (CLAUDE.md). Never commit unless asked.
- `PROTOCOL := 1`. Token: 24 Crockford base-32 chars (`0123456789ABCDEFGHJKMNPQRSTVWXYZ`) shown as 6 groups of 4 joined by `-`; typed tokens are upper-cased, `-`/spaces dropped, before hashing. Game code: 6 chars from `ABCDEFGHJKMNPQRSTUVWXYZ23456789`.
- 2 to 4 players; player order = join order, creator first; `session.player_names` = usernames.
- Finished games deleted 30 days after `finished_at`. Max 500 actions per turn.
- Server binds `127.0.0.1` only (DSM's reverse proxy in front).
- Run a test: `nix develop -c godot4 --headless --path . --script tests/<file>.gd`; passing = no `FAIL:` and no `SCRIPT ERROR`.

## Review Focus

- Malformed input from the network (wrong types, out-of-range rows/tiles, missing keys, non-JSON) must be refused with an error reply, never crash the server or change a game.
- A refused turn must leave the stored game exactly as it was.
- No reply or push to a player may contain another player's hand tile indices or the bag's order.
- A request from a connection that hasn't said `hello`, or on a game it isn't in, is refused.
- A stored game survives a server restart (reloaded from disk).

---

### Task 1: SaveGame data without a file

**Files:** Modify `scripts/save_game.gd`; Test `tests/test_save_game.gd`.

**Produces:** `SaveGame.to_data(session: GameSession) -> Dictionary`, `SaveGame.from_data(data: Dictionary, dictionary: FrenchDictionary = null) -> GameSession` (null if malformed); `save`/`load` become thin wrappers.

- [ ] Test `_test_data_round_trip`: `from_data(JSON.parse_string(JSON.stringify(to_data(s))))` gives the same board words, scores, hands sizes; `from_data({})` is null.
- [ ] Implement by moving `save`/`load` bodies; run all `tests/test_save_game.gd`.

### Task 2: TurnActions — a turn as data, replayed

**Files:** Create `scripts/turn_actions.gd`; Test `tests/test_turn_actions.gd`.

**Produces:** `TurnActions.apply(session: GameSession, actions: Array) -> bool`, `false` at the first invalid action (malformed, out of range, or refused by `GameSession`). Action dictionaries, tiles by `TilePool` index:
`{"type":"place","row","col","tile"}`, `{"type":"remove","row","col"}`, `{"type":"move","from_row","from_col","to_row","to_col"}`, `{"type":"move_block","cells":[[col,row]…],"offset":[cols,rows]}`, `{"type":"flip","row","col"}`, `{"type":"discard","tile","marked"}`, `{"type":"reset"}`.

- [ ] Tests: a word placed via actions gives the same `turn_points()` as placed live; a tile not in hand → false; row 13 / tile 117 / `"row":"x"` / unknown type → false, no crash; `reset` puts the hand back.
- [ ] Implement; run.

### Task 3: ServerAccess — operator invites

**Files:** Create `scripts/server/server_access.gd`; Test `tests/test_server.gd` (shared with Task 4).

**Produces:** `ServerAccess.new(path: String)` (loads `{token_hash: username}` JSON), `invite(username: String) -> String` (new token, replaces the user's old one, saves), `revoke(username: String) -> bool`, `usernames() -> Array[String]`, `username_for(token: String) -> String` ("" if unknown), `static normalize(token) -> String`.

- [ ] Tests: invite → token works with dashes, lower case and spaces; second invite: old token "" and new one works; revoke; reloaded from disk; usernames valid as `^[a-z0-9_-]{1,20}$` only (`invite("Bad Name")` returns "").
- [ ] Implement; run.

### Task 4: GameServer — the protocol, storage and views

**Files:** Create `scripts/server/game_server.gd`; Test `tests/test_server.gd`.

**Produces:** `GameServer.new(data_dir: String, dictionary: FrenchDictionary)`; `handle(client: Dictionary, request: Dictionary) -> Array[Dictionary]`, where `client` is per-connection state the I/O layer keeps (`handle` sets `client["username"]` on hello) and each output is `{"to": "client", "msg": {...}}` or `{"to_user": username, "msg": {...}}`; `prune(now: float) -> void`; `session(game_id) -> GameSession` and `store(game_id, session)` (also used by tests). Replies repeat the request's `id`; errors are `{"id", "error": "<code>"}`. Messages and codes as in the spec's Protocol table, plus `not_hello`, `bad_request`, `unknown_game`, `not_your_turn`, `turn_refused`, `full`, `started`, `not_creator`, `too_few_players`.

Storage: `data_dir/access.json` (Task 3) and `data_dir/games/<id>.json` = `{"online": {id, code, status, players, creator, created_at, updated_at, finished_at, opened_at}, "game": SaveGame data or null while waiting}`, written atomically (temp + rename), all loaded at start.

View (`get_game`, `submit_turn` reply): the stored `game` data with `hands` reduced to mine, `hand_counts` per player, `undrawn` replaced by `bag_count`; plus `online` without `opened_at`, and `me` (my player index).

Clock: `get_game` by the current player sets `opened_at = now`; `submit_turn` caps `seconds` to `[0, now − opened_at]` and calls `add_play_time` before `end_turn`.

- [ ] Tests (no sockets): the whole flow for alice + bob: hello (bad token, wrong protocol), create, join by code (wrong code, 5th player, after start), start (not creator, alone), views hide bob's hand from alice and have no `undrawn`; bob can't play on alice's turn; a refused turn changes nothing on disk; a valid turn (word built by giving alice tiles through `session`/`store`) scores the same as live and pushes `game_updated` to bob; clock capped; `end_game`; a new `GameServer` on the same dir sees the games; `prune` deletes a game finished 31 days ago; garbage requests (`{}`, `{"type":"submit_turn","game":5}`) give `bad_request`.
- [ ] Implement; run.

### Task 5: The server node, its command line, a real socket

**Files:** Create `scripts/server/server.gd`, `scenes/server.tscn`, `doc/SERVER.md`; Modify `export_presets.cfg` (every preset's `exclude_filter` gets `scripts/server/*, scenes/server.tscn`); Test `tests/test_server_socket.gd`.

**Produces:** `godot4 --headless --path . res://scenes/server.tscn -- serve [--port 47300] [--data DIR]`, `-- invite USERNAME`, `-- revoke USERNAME`, `-- list` (default data dir `user://server/`). Serves: accepts TCP connections, `WebSocketPeer.accept_stream`, polls in `_process`, one `client` dict per peer, JSON text messages in and out (non-JSON → `bad_request`), routes `to_user` to every open peer of that username; `prune` hourly.

- [ ] Test: start the server node on a free port in-process, connect a `WebSocketPeer` client to `ws://127.0.0.1:PORT`, hello with an invited token → `ok`; send `"not json"` → `bad_request`.
- [ ] Implement; run every `tests/*.gd`; run `invite`/`list` by hand; write doc/SERVER.md (commands, data dir, what the server stores).
