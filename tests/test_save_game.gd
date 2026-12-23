# Standalone checks for save_game.gd, runnable via:
#   godot4 --headless --path . --script tests/test_save_game.gd
extends SceneTree

# "user://" is Godot's writable per-user data directory — safe to write
# to from any machine this test runs on, unlike a path hardcoded into one
# particular session's scratch directory.
const _SAVE_PATH := "user://test_save_game_output.json"

var _failures := 0
var _dictionary: FrenchDictionary


func _check(condition: bool, message: String) -> void:
	if condition:
		print("PASS: ", message)
	else:
		print("FAIL: ", message)
		_failures += 1


func _initialize() -> void:
	_dictionary = FrenchDictionary.new()

	_test_round_trip_preserves_state()
	_test_load_missing_file_returns_null()
	_test_free_play_round_trip()
	_test_solved_crosswords()
	_test_data_round_trip()
	_test_saved_games()

	if _failures == 0:
		print("\nAll checks passed.")
	else:
		print("\n", _failures, " check(s) failed.")
	quit(1 if _failures > 0 else 0)


# Moves a real tile matching `wanted` (a function taking a Tile, returning
# whether it fits) into player_id's hand, from the undrawn pile or another
# hand — used instead of TileBag.draw() so these tests can build exact
# words deterministically. Has to be a tile that's actually part of
# GameSession.pool (not a freshly-constructed one), since save/load
# identifies tiles by their fixed position in that pool, not by value.
# It searches the hands too: after the shuffle, every tile with a given
# letter may already have been dealt.
func _take_tile(session: GameSession, player_id: int, wanted: Callable) -> Tile:
	var places: Array = [session.bag.undrawn_tiles()]
	for other in range(session.turns.number_of_players):
		if other != player_id:
			places.append(session.bag.hand(other))
	for place in places:
		for tile in place:
			if wanted.call(tile):
				place.erase(tile)
				session.bag.hand(player_id).append(tile)
				return tile
	return null


func _test_round_trip_preserves_state() -> void:
	var session := GameSession.new(2, _dictionary)
	session.player_names = ["Alice", ""]

	var word := "MAISON"
	for i in range(word.length()):
		var letter := word[i]
		var tile := _take_tile(session, 0, func(t: Tile) -> bool: return t.front_letter() == letter)
		session.place_tile(4, i, tile)
	session.end_turn()  # player 0 scores 21; now player 1's turn

	# A tile in player 1's hand turned to its green face, so flip state
	# specifically is checked to round-trip, not just letters.
	var green_tile := _take_tile(session, 1, func(t: Tile) -> bool: return t.back_is_green())
	green_tile.flip()

	_check(SaveGame.save(session, _SAVE_PATH), "saving succeeds")

	var loaded := SaveGame.load(_SAVE_PATH, _dictionary)
	_check(loaded != null, "loading succeeds")

	_check(loaded.turns.number_of_players == 2, "player count round-trips")
	_check(loaded.board.word_at(4, 0) == "MAISON", "a placed word round-trips onto the board")
	_check(loaded.turns.player_score(0) == 21, "player 0's score round-trips")
	_check(loaded.turns.current_player_id() == 1, "whose turn it is round-trips")
	_check(loaded.bag.hand(1).size() == session.bag.hand(1).size(), "the hands round-trip")

	var index := session.pool.tiles.find(green_tile)
	_check(loaded.pool.tiles[index].current_is_green(), "a flipped tile's shown face round-trips")
	_check(loaded.bag.hand(1).has(loaded.pool.tiles[index]), "...and it's still in that hand")

	_check(loaded.player_names == ["Alice", ""], "the entered names round-trip")

	_check(loaded.turn_points() == 0, "the loaded turn starts from the board as saved")
	_check(
		loaded.turn_start.cells_to_keep_filled.size() == 6, "...with MAISON's cells to keep filled"
	)

	DirAccess.remove_absolute(_SAVE_PATH)


func _test_load_missing_file_returns_null() -> void:
	var loaded := SaveGame.load("user://this_file_does_not_exist.json", _dictionary)
	_check(loaded == null, "loading a missing file returns null instead of crashing")


# Free play's board round-trips, flip state included (see
# SaveGame.save_free_play), with the crossword it's solving.
func _test_free_play_round_trip() -> void:
	var session := FreePlaySession.new(_dictionary)
	var word := "MAISON"
	for i in range(word.length()):
		for tile in session.available_tiles():
			if tile.front_letter() == word[i]:
				session.place_tile(4, i, tile)
				break
	session.flip_tile(4, 0)
	_check(SaveGame.save_free_play(session, 3, _SAVE_PATH), "free play: saving succeeds")
	var loaded := SaveGame.load_free_play(_SAVE_PATH, _dictionary)
	_check(loaded != null, "free play: loading succeeds")
	_check(
		loaded.board.word_at(4, 0) == session.board.word_at(4, 0),
		"free play: the board round-trips, the flipped tile included"
	)
	_check(loaded.current_score() == session.current_score(), "...into the same score")
	var summary := SaveGame.summary(_SAVE_PATH)
	_check(
		summary["kind"] == "free_play" and summary["puzzle_index"] == 3,
		"...and it says which crossword it was"
	)
	DirAccess.remove_absolute(_SAVE_PATH)


# The solved crosswords are noted once each (SaveGame.mark_crossword_solved).
func _test_solved_crosswords() -> void:
	var solved_path := "user://test_solved.json"
	SaveGame.mark_crossword_solved(2, solved_path)
	SaveGame.mark_crossword_solved(2, solved_path)
	SaveGame.mark_crossword_solved(5, solved_path)
	_check(SaveGame.solved_crosswords(solved_path) == [2, 5], "solved crosswords, each once")
	DirAccess.remove_absolute(solved_path)


# Every game has its own file (SaveGame.new_save_path), and "Reprendre une
# partie" lists them all, whatever the mode (SaveGame.saved_games); a save
# from before, kept elsewhere, is moved in with them (SaveGame.adopt). In a
# test folder of their own, not the game's.
func _test_saved_games() -> void:
	var dir := "user://test_saves/"
	var first := SaveGame.new_save_path(dir)
	var session := GameSession.new(2, _dictionary)
	session.player_names = ["Alice", ""]
	session.turns.set_player_score(0, 45)
	SaveGame.save(session, first)
	# Started in the same second as the first game: still a file of its own.
	var second := SaveGame.new_save_path(dir)
	_check(first != second and second.begins_with(dir), "each new game gets its own file")
	SaveGame.save_free_play(FreePlaySession.new(_dictionary), 3, second)
	var games := SaveGame.saved_games(dir)
	_check(games.size() == 2, "both games are listed")
	var game: Dictionary = games.filter(func(g: Dictionary) -> bool: return g["kind"] == "game")[0]
	_check(game["names"] == ["Alice", ""], "...the turn-based one with the players' names")
	_check(game["scores"] == [45, 0], "...and their scores")
	var crossword: Dictionary = games.filter(
		func(g: Dictionary) -> bool: return g["kind"] == "free_play"
	)[0]
	_check(crossword["puzzle_index"] == 3, "...the crossword with its number")
	_check(SaveGame.load(game["path"], _dictionary) != null, "a listed game loads")

	var old := "user://test_old.json"
	SaveGame.save(GameSession.new(1, _dictionary), old)
	_check(SaveGame.adopt(old, dir), "an old save is moved in")
	_check(not FileAccess.file_exists(old), "...away from where it was")
	_check(SaveGame.saved_games(dir).size() == 3, "...and listed with the others")
	_check(not SaveGame.adopt("user://no_such_save.json", dir), "no old save: nothing moved")

	for listed in SaveGame.saved_games(dir):
		DirAccess.remove_absolute(listed["path"])
	DirAccess.remove_absolute(dir)


# A game as plain data (SaveGame.to_data/from_data, what the online server
# stores and sends) survives a trip through JSON text; anything else isn't
# taken for a game.
func _test_data_round_trip() -> void:
	var session := GameSession.new(3, _dictionary)
	session.player_names = ["alice", "bob", "chloe"]
	session.turns.set_player_score(1, 12)
	var text := JSON.stringify(SaveGame.to_data(session))
	var loaded := SaveGame.from_data(JSON.parse_string(text), _dictionary)
	_check(loaded != null, "data: a game comes back from JSON")
	_check(loaded.turns.all_player_scores() == [0, 12, 0], "...with its scores")
	_check(loaded.player_names == session.player_names, "...its players")
	_check(
		loaded.bag.hand(2).size() == session.bag.hand(2).size()
		and loaded.bag.remaining_count() == session.bag.remaining_count(),
		"...its hands and bag"
	)
	_check(SaveGame.from_data({}) == null, "data: an empty dictionary isn't a game")
	_check(SaveGame.from_data("text") == null, "...nor is text")
