# Several games in progress — design

Status: approved by Maximilien, 2026-12-23.

## Intent

Today there is one automatic save for the turn-based game and one shared
by free play and the crosswords: starting a new game erases the one in
progress (a free game erases the crossword being solved, a new 3-player
game erases the solo game). Keeping a game means "Sauvegarder la partie"
then "Charger une partie". Instead, every game started keeps its own save,
and "Reprendre une partie" lists them all. This is also the list online
games will join later (see 2026-12-21-online-multiplayer-design.md).

## Goals

- Each game started gets its own save file and never erases another.
- The start card's layout stays as it is: the mode buttons (number of
  players, "Jeu libre", "Mots croisés") start a new game. **(Maximilien)**
- "Reprendre la partie" becomes **"Reprendre une partie"** and opens the
  list of games in progress: mode, player names and scores, newest first,
  each with ▶ (carry on) and 🗑 (delete). **(Maximilien)**
- No manual save/load: "Charger une partie" (start card) and
  "Sauvegarder la partie" (☰ menu) go. **(Maximilien)**

## Non-goals

- Free play and crosswords played by several people together
  (cooperative mode): later. The list already shows a row's players, so
  it will fit.
- Online games in the list: comes with online play.

## Approaches

One sensible way: reuse the existing "Charger une partie" list
(start_card.gd's `_show_saved_games`, its rows with load/delete buttons,
and SaveGame's `saved_games`/`summary`, which already describe both kinds
of save). A new screen or a new list widget would duplicate it.

## Design

1. Each game has its own file in `user://saves/`, named when the game is
   created. The turn-based game is saved at the start of each turn and
   free play/crosswords on every change, as now, but into that game's
   file. **(call)**
2. "Reprendre une partie" shows only while at least one game is in
   progress and opens the list, which now includes free play and
   crosswords. **(call: always the list, even with one game)**
3. A turn-based game that ends leaves the list, as the autosave does
   today. Free play and crosswords stay until deleted. **(call)**
4. On first launch after the update, `user://autosave.json` and
   `user://free_play.json` are moved into `user://saves/`, so nobody loses
   a game. Games kept by hand are already there. **(call)**
5. "Rejouer" on the end screen starts a new game (a new file) with the
   same players, as now.
6. The tests in `tests/test_save_game.gd` follow the change.

## Left to the builder

File naming, how main.gd remembers the current game's file, the exact
summary text of each row.
