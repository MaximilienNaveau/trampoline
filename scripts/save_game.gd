# Saving and loading a whole GameSession to/from a JSON file.
#
# The one real trick: all 117 tiles are shared references — the same
# Tile might currently sit on the board, in a hand, or in the undrawn
# pile, and its only mutable state is which face is showing. So rather
# than serializing tiles independently (risking the same tile ending up
# duplicated or inconsistent across the file), everything else — board
# cells, hands, the undrawn pile — references tiles by their fixed INDEX
# into GameSession.pool.tiles, the one place that list is built once,
# deterministically (see tile_pool.gd), and never reordered.
#
# JSON itself adds two gotchas handled throughout this file and the
# export_state/restore_state methods it calls: every number round-trips
# as a float (so anything going into a typed Array[int]/Dictionary needs
# an explicit int(...) cast back), and Dictionary keys round-trip as
# strings (so int keys like column or player IDs need explicit str()/
# int() conversions on the way out and back in).
#
# Every game started has a file of its own in `SAVES_DIR` (see
# `new_save_path`), saved on its own — a turn-based game between turns,
# free play on every change (see main.gd) — and picked up again from the
# start card's "Reprendre une partie", which lists them all (see
# `saved_games`).
class_name SaveGame
extends RefCounted

const SAVE_VERSION := 1
# Where the games in progress are kept, one file each, named after when
# they were started. "user://" is Godot's own writable, per-user data
# folder (on Android, the app's private storage).
const SAVES_DIR := "user://saves/"
# Where versions up to 4.1 kept their only turn-based game and their only
# free play: moved into `SAVES_DIR` on launch (see `adopt`).
const OLD_SAVES: Array[String] = ["user://autosave.json", "user://free_play.json"]
# The crosswords solved so far (see `mark_crossword_solved`).
const SOLVED_PATH := "user://crosswords_solved.json"


# A file name for a new game in the folder `dir`, made from the date and
# time — "2026-11-05T14-30-12.json" — that no other game uses yet.
# Creates `dir` if needed.
static func new_save_path(dir := SAVES_DIR) -> String:
	DirAccess.make_dir_recursive_absolute(dir)
	# "2026-11-05T14:30:12" — `:` isn't allowed in a file name everywhere.
	var stamp := Time.get_datetime_string_from_system().replace(":", "-")
	var path := dir + stamp + ".json"
	var extra := 2
	while FileAccess.file_exists(path):  # two games started in the same second
		path = dir + "%s_%d.json" % [stamp, extra]
		extra += 1
	return path


# Moves the save at `path` into the folder `dir`, as a game of its own
# (see `new_save_path`) — for the saves of versions up to 4.1 (see
# `OLD_SAVES`). Returns false if there's no file at `path`, or it couldn't
# be moved.
static func adopt(path: String, dir := SAVES_DIR) -> bool:
	if not FileAccess.file_exists(path):
		return false
	return DirAccess.rename_absolute(path, new_save_path(dir)) == OK


# The games kept in the folder `dir`, turn-based and free play alike,
# played last first, each described by `summary`. Files that can't be read
# are left out.
static func saved_games(dir := SAVES_DIR) -> Array[Dictionary]:
	var games: Array[Dictionary] = []
	if not DirAccess.dir_exists_absolute(dir):  # nothing saved yet
		return games
	for file in DirAccess.get_files_at(dir):
		var game := summary(dir + file)
		if file.ends_with(".json") and not game.is_empty():
			games.append(game)
	games.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a["time"] > b["time"])
	return games


# What the save at `path` holds, to show it without loading it: `{path,
# time}` (when it was last played, in seconds since 1970, UTC) plus, for a
# turn-based game (`kind` "game"), each player's entered name (maybe
# empty) and score; for free play (`kind` "free_play"), its
# `puzzle_index` (-1: no crossword). Empty if it can't be read.
static func summary(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var data = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not data is Dictionary:
		return {}
	# Saves from before "saved_at": when the file was written. (Not good
	# enough since: a game fetched from the server is written later.)
	var time := int(data.get("saved_at", FileAccess.get_modified_time(path)))
	var game := {"path": path, "time": time}
	if data.has("turns"):
		var names: Array[String] = []
		var scores: Array[int] = []
		var entered: Array = data.get("player_names", [])
		for i in range(int(data["number_of_players"])):
			names.append(entered[i] if i < entered.size() else "")
			scores.append(int(data["turns"]["scores"][i]))
		game.merge({"kind": "game", "names": names, "scores": scores})
	elif data.has("board"):
		game.merge({"kind": "free_play", "puzzle_index": int(data.get("puzzle_index", -1))})
	else:
		return {}
	return game


# The crosswords solved so far, as their indexes in CrosswordPuzzles.PUZZLES,
# read from `path`.
static func solved_crosswords(path := SOLVED_PATH) -> Array[int]:
	var solved: Array[int] = []
	var data = (
		JSON.parse_string(FileAccess.get_file_as_string(path))
		if FileAccess.file_exists(path)
		else null
	)
	if data is Array:
		for index in data:
			solved.append(int(index))
	return solved


# Notes down, in `path`, that crossword `puzzle_index` was solved (see
# main.gd's `_refresh_views`), once.
static func mark_crossword_solved(puzzle_index: int, path := SOLVED_PATH) -> void:
	var solved := solved_crosswords(path)
	if solved.has(puzzle_index):
		return
	solved.append(puzzle_index)
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file != null:
		file.store_string(JSON.stringify(solved))


# Writes `session`'s entire state to `path` — e.g. "user://save1.json".
# "user://" is Godot's own writable, per-user data directory (the
# equivalent of a config/save directory a C++ or Python app would look up
# via the OS rather than hardcoding); a plain absolute path works too.
# Returns false if the file couldn't be opened for writing.
static func save(session: GameSession, path: String) -> bool:
	return _write(to_data(session), path)


# Writes a game's `data` to `path`, with the time in "saved_at" — unless
# the file already holds that very game: just opening one changes neither
# when it was last played nor its backup (see backup.gd).
static func _write(data: Dictionary, path: String) -> bool:
	# To text and back, so that both sides have JSON's floats; `==` then
	# compares the contents, nested ones too.
	var fresh = JSON.parse_string(JSON.stringify(data))
	if FileAccess.file_exists(path):
		var old = JSON.parse_string(FileAccess.get_file_as_string(path))
		if old is Dictionary:
			old.erase("saved_at")
			if old == fresh:
				return true
	fresh["saved_at"] = int(Time.get_unix_time_from_system())
	return write_text(JSON.stringify(fresh), path)


# Writes `text` to `path`: to a temporary file first, then renamed over the
# old one, so an app killed mid-write never leaves half a game. Returns
# false if it couldn't be written.
static func write_text(text: String, path: String) -> bool:
	var file := FileAccess.open(path + ".tmp", FileAccess.WRITE)
	if file == null:
		return false
	var stored := file.store_string(text)
	file.close()
	return stored and DirAccess.rename_absolute(path + ".tmp", path) == OK


# `session`'s entire state as plain data (what `save` writes, and what the
# online server stores and sends, see scripts/server/game_server.gd).
static func to_data(session: GameSession) -> Dictionary:
	var tile_index := _build_tile_index(session.pool)

	var tile_states := []
	for tile in session.pool.tiles:
		tile_states.append(tile.is_showing_front())

	var board_data := []
	for row in range(Board.ROWS):
		var row_data := []
		for col in range(Board.COLUMNS):
			var tile := session.board.tile_at(row, col)
			row_data.append(tile_index[tile] if tile != null else -1)
		board_data.append(row_data)

	var undrawn_data := []
	for tile in session.bag.undrawn_tiles():
		undrawn_data.append(tile_index[tile])

	var hands_data := {}
	for player_id in range(session.turns.number_of_players):
		var hand_indices := []
		for tile in session.bag.hand(player_id):
			hand_indices.append(tile_index[tile])
		hands_data[str(player_id)] = hand_indices

	var data := {
		"version": SAVE_VERSION,
		"number_of_players": session.turns.number_of_players,
		"tile_states": tile_states,
		"board": board_data,
		"undrawn": undrawn_data,
		"hands": hands_data,
		"turns": session.turns.export_state(),
		"scoring": session.scoring.export_state(),
		"play_time": session.play_time,
		"ended_by_time": session.ended_by_time,
		"player_names": session.player_names,
	}
	return data


# Reconstructs a GameSession from a file written by `save`. `dictionary`
# can be injected the same way GameSession's own constructor allows —
# loading the ~421,000-word dictionary fresh every time would be wasteful
# when a caller already has one loaded. Returns null if the file is
# missing or not valid JSON.
static func load(path: String, dictionary: FrenchDictionary = null) -> GameSession:
	if not FileAccess.file_exists(path):
		return null
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return null
	return from_data(JSON.parse_string(file.get_as_text()), dictionary)


# Rebuilds a GameSession from `data`, as `to_data` made it (or as read
# back from JSON). Returns null if `data` isn't such a dictionary.
static func from_data(data: Variant, dictionary: FrenchDictionary = null) -> GameSession:
	# `Variant` is GDScript's "any type", like Python's untyped values.
	if not data is Dictionary:
		return null
	for key in [
		"number_of_players", "tile_states", "board", "undrawn", "hands", "turns", "scoring"
	]:
		if not data.has(key):
			return null

	# GameSession's normal constructor deals a fresh hand to everyone and
	# shuffles a new bag — every bit of that gets overwritten below.
	# Slightly wasteful, but far simpler than giving GameSession a second,
	# uninitialized-on-purpose constructor path just for loading.
	var session := GameSession.new(int(data["number_of_players"]), dictionary)

	for i in range(session.pool.tiles.size()):
		session.pool.tiles[i].set_showing_front(data["tile_states"][i])

	for row in range(Board.ROWS):
		for col in range(Board.COLUMNS):
			var index: int = int(data["board"][row][col])
			if index != -1:
				session.board.place(row, col, session.pool.tiles[index])

	var undrawn: Array[Tile] = []
	for index in data["undrawn"]:
		undrawn.append(session.pool.tiles[int(index)])

	var hands := {}
	for key in data["hands"]:
		var hand: Array[Tile] = []
		for index in data["hands"][key]:
			hand.append(session.pool.tiles[int(index)])
		hands[int(key)] = hand
	session.bag.restore_state(undrawn, hands)

	session.turns.restore_state(data["turns"])
	session.scoring.restore_state(data["scoring"])
	# Saves from before the one-hour limit have neither: no time played.
	session.play_time = data.get("play_time", 0.0)
	session.ended_by_time = data.get("ended_by_time", false)
	for player_name in data.get("player_names", []):
		session.player_names.append(player_name)
	# The saved turn starts now, from the board and hand as loaded (see
	# GameSession.turn_start); the scoring's own note of it was restored
	# above.
	var hand := session.bag.hand(session.turns.current_player_id())
	session.turn_start = TurnStart.new(session.board, hand, session.dictionary)

	return session


# Writes free play's board (see free_play_session.gd) to `path`, with
# which crossword it's solving (`puzzle_index`, -1 for none). Free play
# has no bag/hands/turns to save at all
# (every tile not on the board is simply "available" — see
# FreePlaySession.available_tiles), so this is a smaller version of
# `save` above: just tile flip-state and the board (the score is read off
# the board). Returns false if the file couldn't be opened for writing.
static func save_free_play(session: FreePlaySession, puzzle_index: int, path: String) -> bool:
	var tile_index := _build_tile_index(session.pool)
	var tile_states := []
	for tile in session.pool.tiles:
		tile_states.append(tile.is_showing_front())
	var board_data := []
	for row in range(Board.ROWS):
		var row_data := []
		for col in range(Board.COLUMNS):
			var tile := session.board.tile_at(row, col)
			row_data.append(tile_index[tile] if tile != null else -1)
		board_data.append(row_data)
	var data := {
		"version": SAVE_VERSION,
		"tile_states": tile_states,
		"board": board_data,
		"puzzle_index": puzzle_index,
	}
	return _write(data, path)


# The free play written to `path` by `save_free_play` (which crossword it
# was solving: see `summary`), or null if the file is missing or isn't
# valid JSON.
static func load_free_play(path: String, dictionary: FrenchDictionary = null) -> FreePlaySession:
	if not FileAccess.file_exists(path):
		return null
	var data = JSON.parse_string(FileAccess.get_file_as_string(path))
	if data == null or not data.has("board"):
		return null
	var session := FreePlaySession.new(dictionary)
	for i in range(session.pool.tiles.size()):
		session.pool.tiles[i].set_showing_front(data["tile_states"][i])
	for row in range(Board.ROWS):
		for col in range(Board.COLUMNS):
			var index: int = int(data["board"][row][col])
			if index != -1:
				session.board.place(row, col, session.pool.tiles[index])
	return session


# Maps each Tile object in `pool` to its fixed position in `pool.tiles` —
# the shared "which physical tile is this" identity used throughout
# `save` above.
static func _build_tile_index(pool: TilePool) -> Dictionary:
	var index := {}
	for i in range(pool.tiles.size()):
		index[pool.tiles[i]] = i
	return index
