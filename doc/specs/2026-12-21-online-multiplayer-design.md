# Online multiplayer — design

Status: draft, 2026-12-21; on 2026-12-23 friends find each other by
name instead of the operator's invites and game codes (see Identity,
Friends). Decisions marked **(Maximilien)** were made by
the user; those marked **(call)** were made while writing this up and can
be overturned.

## Intent

Today Trampoline is played by 1 to 4 people passing one device around
(hot-seat). The goal is to let friends play the same game from their own
devices, wherever they are, **the way Scrabble apps work**: the server
keeps the game, each player plays their turn when they have a moment, and
a game can last days. **(Maximilien)**

## Goals

- 2 to 4 friends play one game, each on their own device (Android,
  desktop, web).
- The server stores every game between turns. Nobody needs to be online
  at the same time. **(Maximilien)**
- Each player sees only their own hand. Others see the board, scores and
  the bag's count — and only once a turn has ended: no live view of what
  the current player is trying, since that would reveal their hand.
  **(Maximilien)**
- The game connects to Maximilien's server by itself when online play is
  opened: no token, no address to type. Each player picks a visible name.
  **(Maximilien)**
- **Finding your friends easily** (Maximilien's reason for the above):
  you type a friend's exact name to add them; your friends list shows
  who's online; you invite friends into a game, they accept or decline.
  **(Maximilien)**
- The one-hour game clock stays, counting only while someone is connected
  and actively playing their turn. **(Maximilien)**
- The rules and scoring exist in one place: the existing GDScript. The
  server runs that same code. **(Maximilien, approach 1 below)**

## Non-goals (for this version)

- Matchmaking with strangers, public game or player lists, searching
  names by part, accounts with password or email, chat.
- Live spectating of a turn in progress.
- Push notifications when the app is closed (Firebase is excluded anyway,
  see Constraints). The app learns it's your turn while it's open.
- Invite links / deep links, QR codes (not needed
  without operator invites).
- Changing one's name.
- "Rejouer" with the same players
  online, chat.
- Online free play / crosswords: those stay local (backed up on the
  server since 2026-12-26, like the other games saved on the device).

## Anti-goals (would make it a failure even if it works)

- The game depends on a closed or Google service: F-Droid would flag it
  "NonFreeNet", and Google push doesn't exist on F-Droid builds.
- The server and the app disagree on whether a turn is valid or what it
  scores (two copies of the rules drifting apart).
- Any player's hand, or the bag's order, can be read by another player.
- The local modes (hot-seat, free play, crosswords) break or need a
  network.

## Constraints

- **Web export**: browsers allow only WebSocket/WebRTC, not ENet; the web
  game is served over https (GitHub Pages), so the server must be reached
  over `wss://` (TLS).
- **F-Droid / GPL**: the server lives in this repository, under the same
  GPL-3.0 licence. No closed network service.
- **Privacy**: store the minimum — a name, a hashed device key and a
  friends list per player. No email, no IP addresses kept.
- **Open to anyone with the game** (the server's address is in the public
  source): the server must hold against strangers — limits below, nothing
  reachable without a name and key, nobody's presence or games visible to
  people they haven't befriended or played with.
- **Scale**: groups of friends; a few hundred games at most. One process,
  no database server.
- **Old app versions** stay installed for a while (F-Droid updates lag):
  the server must refuse an incompatible app with a clear "update the
  game" message, not misbehave.
- Repository rules (CLAUDE.md): every non-trivial GDScript line
  commented, minimal code, no add-on unless clearly needed, logic
  separated from display.

## Approaches considered

1. **Headless Godot server reusing the game code — chosen (Maximilien).**
   The same project, run with `--headless` on a server scene. It replays
   each submitted turn through `GameSession` and saves games in the
   `save_game.gd` format. One copy of the rules; the server checks every
   turn for free. Cost: Godot is unusual as a server, has a built-in
   WebSocket server but no HTTP server, so we write a small JSON message
   protocol; single-threaded, which is ample for this scale.
2. **Python server (FastAPI + SQLite).** Familiar and well-trodden, but
   either trusts whatever the app sends or rewrites the rules in Python
   and keeps two copies in step forever. Rejected for that.
3. **Nakama game backend.** Invites, storage and notifications built in,
   but heavy (needs Postgres/CockroachDB), adds a Godot add-on, and
   checking turns still means re-implementing the rules. Far more than
   invite-only games need. Rejected.

## How it works

### Running the server

- A new scene, e.g. `scenes/server.tscn` with `scripts/server/*.gd`, run
  as `godot --headless --path . res://scenes/server.tscn -- --port 9080
  --data /var/lib/trampoline`. `main.tscn` and the local game are
  untouched by this. **(call)**
- It loads `FrenchDictionary` once at start-up and injects it into every
  `GameSession` it builds (as tests already do).
- It listens with Godot's `TCPServer` + `WebSocketPeer` on localhost
  only. TLS is done by DSM's reverse proxy in front, so the Godot side
  speaks plain `ws://`. **(call)**
- Single-threaded: each message is handled to completion before the next,
  so two submissions to the same game can't race.

### Hosting (modelled on bougette's server, see
`~/devel/workspace_budget/bougette/nas/`)

- On Maximilien's Synology DS418 (DSM 7, ARM64), as a Synology package
  (`.spk`) built by `flake.nix`, installed by hand from Package Center.
  **(Maximilien)**
- Run as its own unprivileged package user (`conf/privilege`:
  `"run-as": "package"`), with no access to anyone's files; its games in
  `/var/packages/trampoline/var`, kept across upgrades. **(Maximilien)**
- Reached at **`arbre-mojo.synology.me`** (DSM's DDNS, which publishes
  both the IPv4 and the IPv6 address; shared with bougette, each on its
  own port). Let's Encrypt certificate from DSM. **(Maximilien)**
- DSM's reverse proxy forwards one dedicated TCP port (not 443, not
  DSM's 5000/5001: nothing else of the NAS is exposed through it) with
  `wss://` to the Godot server's localhost port. That port is opened in
  the box (IPv6 firewall, and IPv4 forwarding so friends without IPv6 can
  connect) and in DSM's firewall. **(call)**
- **No operator invite** (changed 2026-12-23, Maximilien): anyone with
  the game can make an account (see Identity). On the NAS, `revoke NAME`
  shuts an account out (an offensive name, an abuser) and `list` lists the
  accounts. **(Maximilien)**
- **Not end-to-end encrypted**, unlike bougette: the server is the
  dealer (it keeps the bag's order and the hands hidden, and checks every
  turn), so it must read the games. Protected by TLS in transit, device
  keys, and files only the package user can read. **(call)**

### Storage

- One JSON file per game in the data directory, holding exactly what
  `SaveGame.to_data` gives (null while waiting), plus an `online` section:
  game id, status (`waiting` / `playing` / `finished`), creator, players
  (names, in the order they accepted, creator first), invited (names not
  yet answered), when the current player last opened the turn (for the
  clock cap), creation/update/finish times.
- One `accounts.json`: per account (keyed by the lower-cased name) its
  name, device-key hash, friends, blocked names, whether it's revoked,
  and today's counters for the limits.
- Writes are atomic: write to a temporary file, then rename. A turn is
  saved only after it has been fully accepted.
- Backups: out of scope for the code; mention in the hosting notes.

### Identity (changed 2026-12-23)

- On first use of online play, the app makes a random 32-byte key (64
  hex characters, `Crypto.generate_random_bytes`), keeps it in `user://`,
  and asks for a name. The key is the account; the server keeps only its
  SHA-256 hash.
- **Several devices (2026-12-26)**: each has its own key. One already in
  shows a code (10 minutes, once) to type on the new one; a player who
  lost their only device gets one from the operator (24 hours, once), made
  on a page in DSM. **(Maximilien)** At most 5 devices; a device
  can shut the others out. The protocol number stays 1: older apps work
  as before. **(call)**
- **Names**: 2 to 20 letters (accents included), digits, spaces or
  dashes, starting and ending with a letter or digit; unique regardless of
  case ("Max" and "max" are the same name). Never changed. **(call)**
- Names aren't secret: trying to create an account with a taken name says
  so. What's protected is presence and games (see Friends).

### Friends (2026-12-23) **(Maximilien, details are calls)**

- **Adding**: type a friend's exact name (case ignored). Adding is
  one-way and silent: they aren't told.
- **Becoming mutual**: when both have added each other, or when they've
  played together (accepting an invitation makes every player of that
  game friends with every other, both ways).
- **Online**: the friends list shows, for each friend, whether it's
  mutual and — only if mutual — whether they're connected right now. So a
  stranger who guesses a name learns that it exists, never when that
  person plays. The filter by name is done by the app.
- **Blocking** a name removes it from my friends, and that player can no
  longer invite me. Unblocking undoes it.
- **Inviting**: a game is created with 1 to 3 names from my friends list
  (who haven't blocked me). They see it in their games as an invitation
  and accept or decline. The game starts by itself once every invitee
  has answered, if at least 2 players are in; the creator may also start
  it earlier with those who accepted (≥ 2), dropping the others'
  invitations. If everyone declines, the game is deleted.

### Protocol

JSON messages over the WebSocket, each request carrying an `id` that the
reply repeats. The first message is `hello`; anything else first is
refused. **(call — exact field names left to the builder)**

| Request | Reply |
|---|---|
| `hello {protocol, key, name?}` | `ok {name}`; `update_required`; `unknown_key` (no account: send again with a name); `bad_name`, `name_taken`, `too_many_accounts` (creating one); `revoked` |
| `use_code {key, code}` (before or after `hello`) | ok: this device's key is now the code's account's, say `hello` (again); `bad_code` |
| `create_code` | `code`, for one more device; replaces the one before |
| `unlink_others` | ok: only this device is left |
| `list_saves {solved}` | my saved games' hashes by id ("" once deleted), and the crosswords solved on any of my devices, `solved` included |
| `get_save {save}` | its `text`; `save_changed` (gone meanwhile) |
| `put_save {save, text, was}` | ok (empty `text`: deleted); `save_changed` (no longer the version whose hash is `was`), `too_many_saves` |
| `list_friends` | my friends: name, mutual, online (if mutual); and `blocked`: the names I blocked |
| `add_friend {name}` / `remove_friend {name}` | ok, `unknown_name`, `too_many_adds` |
| `block {name}` / `unblock {name}` | ok, `unknown_name` |
| `list_games` | my games and invitations: id, status (or `invited`), players, invited, creator, scores, whose turn |
| `create_game {players: [names]}` | the new game's id; `not_friend`, `too_many_games`, `too_many_invites` |
| `accept_invitation {game}` / `decline_invitation {game}` | ok |
| `start_game {game}` (creator only, ≥2 players) | ok |
| `get_game {game}` | my view of the game (below) |
| `submit_turn {game, actions, seconds, turns_played}` | ok + my new view, or the reason it was refused; `turns_played` (the count in the view the turn was played on, optional for 5.0.0 apps) out of date: "game_changed", so a turn sent again after its reply was lost isn't played twice |
| `end_game {game}` (any player) | ok: a waiting game is deleted, a started one finished with the scores as they stand |

The server also **pushes** a `game_updated {game}` message to every
connected player and invitee of a game when it changes (invited,
accepted, declined, started, a turn played, ended). The
WebSocket is open anyway, so "it's your turn" reaches anyone with the app
open without polling. **(call)**

- **Players**: 2 to 4; order = the order they accepted, creator first.
- **My view of a game**: the save-format data with every *other* player's
  hand removed and the bag's order replaced by its count. The tiles not on
  the board and not in my hand are, as a set, public anyway (the 117
  tiles are fixed), so the app can rebuild a `GameSession` from the view
  by putting those tiles in the bag in any order — it never draws; the
  server does. The bag's real count is sent separately for display.
- **A turn** is the list of actions the player did, with tiles named by
  their index in `TilePool` (the identity the save format already uses):
  `place(row, col, tile)`, `remove(row, col)`, `move(from, to)`,
  `move_block(cells, offset)`, `flip(row, col)`,
  `discard(tile, marked)`, `reset`. The server loads the game, replays
  them through the same `GameSession` methods, then `end_turn()`. If any
  action returns false, or `can_end_turn()` refuses, the whole turn is
  refused and nothing is saved. Hand reordering stays on the device.
- **Clock**: the app counts the seconds as `main.gd` does now
  (`_is_play_clock_running`) and sends them with the turn. The server
  caps them at the wall time since this player last fetched the game on
  their turn, then calls `add_play_time` before `end_turn`. The existing
  "hour is up → finish the round → game over" logic then runs unchanged.
- **Refills and discards** happen only on the server (`end_turn` /
  `_start_turn` as today), so the bag's order never leaves it.
- **Versioning**: `hello` carries a protocol number; on mismatch the
  server answers `update_required` and the app says so.

### The app

- The start card gets an **"En ligne"** button. It leads to an online
  screen: name (first time), my friends (online ones first, a filter
  field, "Ajouter" by exact name, block), my games and invitations (accept
  / decline), **"Nouvelle partie"** (pick 1 to 3 friends).
- Opening a game shows the usual board, hand, scoreboard and recap,
  reusing the existing views.
  - My turn: play as today. The handoff screen ("C'est moi !") is
    skipped — the device isn't changing hands. "Fin du tour" checks
    locally first (same messages as today), then sends the turn. On
    success the turn-end animation plays and the board shows the new
    state; on refusal the reason is shown and the turn stays as it was.
  - Not my turn: the board is read-only, my hand can be arranged, with "Au tour de
    <nickname>". When a `game_updated` arrives, the board refreshes and
    the recap of the turn just played is shown.
  - Game over: the existing end screen.
- A turn in progress lives only in memory. If the app closes or the
  connection drops before "Fin du tour" is sent, the turn starts over from
  the server's state next time (like "Recommencer le tour"). **(call)**
- The server address is a constant in the code. No setting to change it.
  **(call)**
- The optional 3-minute per-turn timer keeps working locally, as now.
- Logic vs display: the connection and protocol go in their own script
  (e.g. `online_client.gd`), the view-to-`GameSession` and
  actions-to-`GameSession` conversions in plain logic scripts testable
  without a screen; `main.gd` only wires them to the views.

### Tests

- Headless tests in `tests/`, like the existing ones: building a
  per-player view hides other hands and the bag order; replaying an
  action list gives the same board and score as doing it live; a turn
  with an illegal action, or one that `can_end_turn()` refuses, changes
  nothing; the clock cap; accounts, friends and presence rules;
  invitations; a whole 2-player game played through the server's message
  handler without a real socket.

### Details settled after review **(call)**

- **Other players' tile counts** go in each player's view: the rebuilt
  `GameSession` uses them for the tie-break and the end screen's "N en
  main". The app fills those players' hands with placeholder tiles from
  the unknown set so the counts come out right. The placeholder tiles are
  never shown.
- **Several turns missed**: when you open a game, the recap shows the
  scores' change since the last time you saw it. That's one recap, not
  one per turn.
- **Online games never touch the local autosave** ("Reprendre la
  partie") or the saved-games list.
- **The server scene and scripts are excluded** from the app exports
  (`exclude_filter` in `export_presets.cfg`).
- **Android needs the INTERNET permission**, which is currently off
  (`permissions/internet=false`). Turning it on shows up as a new
  permission in the F-Droid listing and in the release notes.
- **Server address**: one constant in the app,
  `wss://arbre-mojo.synology.me:20301` (DSM's reverse proxy, in front of
  the server's 127.0.0.1:47300).
- **Limits against abuse** (2026-12-23): 50 new accounts a day
  server-wide; per account and per day, 30 friends added and 30
  invitations sent; 20 games not finished per player; 500 actions in a
  turn; 200 connections at once; WebSocket messages up to Godot's default
  64 KiB.

## Left to the builder

- Exact message field names, file layout under `scripts/server/`, the
  data-directory format details beyond the above.
- How `main.gd` is split so the online game reuses the views without
  growing that file much further.
- The Nix package and service definition; the reverse-proxy config.
- Look of the online screens, following doc/ART_DIRECTION.md.

## Questions settled since

- **Godot on the DS418** (settled 2026-12-23): Godot 4.7.2's Linux ARM64
  build needs glibc ≥ 2.28, so the package carries its own glibc, built
  by Nix, whatever DSM has (nas/README.md). It runs on the NAS.

Settled as calls on 2026-12-23, when Maximilien asked to build the server
without answering them (to revisit if they don't suit):

- **A friend who stops playing**: any player can end a game for everyone
  (`end_game`), scores as they stand; a game still waiting is deleted.
  Finished games are deleted 30 days after they finish. (The 14-day rule
  first proposed is redundant with "any player, any time".)
- **Versions**: the protocol number changes with any change to messages,
  rules, scoring or word list; the server is updated on release day; old
  apps are told to update; games in progress carry on.
- **No end-to-end encryption** (see Hosting).
