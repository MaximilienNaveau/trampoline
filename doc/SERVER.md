# The online server

The server of online play. Anyone with the game makes an account by
choosing a name. Players add their friends by exact name and invite them
into games, which the server keeps between turns. It replays and checks
every turn with the game's own rules. The design is in
[specs/2026-12-21-online-multiplayer-design.md](specs/2026-12-21-online-multiplayer-design.md).
It is the same Godot project, run without a window on
`scenes/server.tscn`. The game's exports leave it out
(`export_presets.cfg`).

In the game, "Jouer en ligne" on the start card (`scripts/online_menu.gd`)
connects through `scripts/online_client.gd` to
`wss://arbre-mojo.synology.me:20301`, with a device key kept in
`user://online.json`. The game on screen is handled by
`scripts/online_play.gd`. A turn is sent as the list of moves made
(`scripts/turn_recorder.gd`, `scripts/turn_actions.gd`), with the number
of turns played in the game it was played on: the server refuses it
("game_changed") if the game has moved on since, so a turn sent again
after its reply was lost isn't played twice. Each game is rebuilt from
the server's view of it (`scripts/online_game.gd`). Online games are
never saved on the device.

The other games, saved on the device, are backed up on the server for a
player who has a name there, and shared between their devices
(`scripts/backup.gd`): on the start menu, and within 30 seconds of a change
during a game. Played on two devices out of reach of each other, a game
becomes two. Deleted or finished on one, it goes from the others.

The Synology package: `nix build .#server-spk`, see
[../nas/README.md](../nas/README.md), which also lists the network setup
(DSM reverse proxy, Bbox). The reverse proxy for 20301 must accept any
Host (`*`), with the *WebSocket* headers and 3600 s timeouts: the game
connects to the server's IPv6 address first and then sends that address
as its Host.

## Commands

From the repository root (`godot4` is in `nix develop`). Everything after
`--` is the server's:

```sh
# Serve, on 127.0.0.1 only (DSM's reverse proxy faces the Internet):
godot4 --headless --path . res://scenes/server.tscn -- serve --port 47300 --data DIR

# Shut an account out (an offensive name, an abuser). The name stays taken.
godot4 --headless --path . res://scenes/server.tscn -- revoke NAME --data DIR

# Let it in again.
godot4 --headless --path . res://scenes/server.tscn -- unrevoke NAME --data DIR

# Delete an account and its backups, for good. Its games end for everyone;
# the name can be taken again.
godot4 --headless --path . res://scenes/server.tscn -- delete NAME --data DIR

# A code for a player who lost their only device: 24 hours, once.
godot4 --headless --path . res://scenes/server.tscn -- code NAME --data DIR

# Every account, the revoked ones marked.
godot4 --headless --path . res://scenes/server.tscn -- list --data DIR
```

- All of them work while the server runs: they leave
  `accounts.json.changed` next to the accounts, which makes the server read
  them again before the next message.
- On the NAS, DSM's menu has a page for them (see
  [../nas/README.md](../nas/README.md)).
- `--port` defaults to 47300.
- `--data` defaults to `user://server`, which on Linux is
  `~/.local/share/godot/app_userdata/trampoline/server`.
- A name is 2 to 20 letters (accents included), digits, spaces or
  dashes, starting and ending with a letter or digit. Names are unique
  whatever their case.

## What it stores

- `DIR/accounts.json`: each account's name, the SHA-256 of its devices'
  keys (never the keys themselves), its friends and blocked names, today's
  counters for the limits below, and the SHA-256 of the codes not used yet.
- `DIR/games/<id>.json`: one file per game: who plays, its state, when it
  last changed.
  - Games are written to a temporary file and then renamed, so a crash
    never leaves half a game.
  - A finished game is deleted 30 days after it ends.

- `DIR/backups/<name>.json`: the games each player saved on their
  devices, as text the server doesn't look into, and the crosswords they
  solved.

Nothing else: no IP addresses, no email, no logs of who played when.

## What it checks

- **Access:** every connection first says `hello` with its device key. A
  new key also needs a name, which creates its account. A client with
  another protocol number is told to update, and a revoked account is
  turned away.
- **Several devices:** `create_code` gives a code (10 minutes, once) that
  `use_code` turns into access for one more device, 5 at most (the oldest
  goes). A device that had an account leaves it. `unlink_others` shuts out
  every device but the one asking, at once.
- **Saved games:** 100 per account, 8192 characters each (a real one is
  about 2000). A device says which version it replaces; if another device
  got there first, it's refused ("save_changed").
- **Who sees whom:** adding a friend is one-way and silent. Whether
  someone is online is only shown between mutual friends: they added each
  other, or played together. A blocked player can't invite the player who
  blocked them. `list_friends` also lists the names you blocked, so the
  app can offer to unblock them.
- **Limits:**
  - 50 new accounts a day across the whole server;
  - per account and per day, 30 friends added and 30 invitations sent;
  - 20 unfinished games per player;
  - 200 connections at once.
- **Hidden information:** the hands and the bag. Each player only receives
  their own hand, the other players' tile counts, and how many tiles are
  left in the bag (not their order).
- **Turns:** each turn is a list of actions (`scripts/turn_actions.gd`)
  replayed on the stored game with `GameSession`, as in the game.
  - A turn that's malformed or breaks a rule is refused, and the stored
    game doesn't change.
  - The time a turn adds to the one-hour clock is capped at the time since
    that player opened the game.
- **Malformed messages** are refused (`bad_request`) and change nothing.

## Tests

```sh
godot4 --headless --path . --script tests/test_turn_actions.gd
godot4 --headless --path . --script tests/test_server.gd         # the protocol, no socket
godot4 --headless --path . --script tests/test_server_socket.gd  # over a real WebSocket
```
