# Standalone checks for online_game.gd, runnable via:
#   godot4 --headless --path . --script tests/test_online_game.gd
extends SceneTree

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

	_test_rebuild_two_players()
	_test_rebuild_four_players_end()
	_test_finished_game_is_over()
	_test_waiting_game_is_null()
	_test_malformed()
	_test_bad_fields()

	if _failures == 0:
		print("\nAll checks passed.")
	else:
		print("\n", _failures, " check(s) failed.")
	quit(1 if _failures > 0 else 0)


# What GameServer._view sends player `me` about `session`, after the JSON
# round trip of the network.
func _view_of(session: GameSession, me: int) -> Dictionary:
	var data := SaveGame.to_data(session)
	var counts := []
	for player_id in range(session.turns.number_of_players):
		counts.append(data["hands"][str(player_id)].size())
	data["hands"] = {str(me): data["hands"][str(me)]}
	data["hand_counts"] = counts
	data["bag_count"] = data["undrawn"].size()
	data.erase("undrawn")
	var online := {"status": "playing"}
	return JSON.parse_string(JSON.stringify({"online": online, "me": me, "game": data}))


func _ids(tiles: Array[Tile], session: GameSession) -> Array:
	return tiles.map(func(t: Tile) -> int: return session.pool.tiles.find(t))


func _test_rebuild_two_players() -> void:
	var original := GameSession.new(2, _dictionary)
	original.player_names.append_array(["Ann", "Bob"])
	original.add_play_time(12.5)
	var rebuilt := OnlineGame.session_from_view(_view_of(original, 1), _dictionary)
	_check(rebuilt != null, "rebuilds a started game")
	_check(_ids(rebuilt.bag.hand(1), rebuilt) == _ids(original.bag.hand(1), original), "my hand has the same tile indexes")
	var same_faces := true
	for tile in rebuilt.bag.hand(1):
		var twin: Tile = original.pool.tiles[rebuilt.pool.tiles.find(tile)]
		same_faces = same_faces and tile.front_letter() == twin.front_letter() and tile.is_showing_front() == twin.is_showing_front()
	_check(same_faces, "my tiles show the same faces")
	_check(rebuilt.bag.hand(0).size() == original.bag.hand(0).size(), "the other hand has the original size")
	_check(rebuilt.bag.remaining_count() == original.bag.remaining_count(), "the bag has the original count")
	_check(rebuilt.turns.all_player_scores() == original.turns.all_player_scores(), "scores match")
	_check(rebuilt.turns.current_player_id() == original.turns.current_player_id(), "current player matches")
	_check(rebuilt.play_time == original.play_time and rebuilt.player_names == original.player_names, "play time and names match")
	var all := []
	for row in range(Board.ROWS):
		for col in range(Board.COLUMNS):
			if rebuilt.board.tile_at(row, col) != null:
				all.append(rebuilt.pool.tiles.find(rebuilt.board.tile_at(row, col)))
	for player_id in range(2):
		all.append_array(_ids(rebuilt.bag.hand(player_id), rebuilt))
	all.append_array(_ids(rebuilt.bag.undrawn_tiles(), rebuilt))
	var distinct := {}
	for index in all:
		distinct[index] = true
	_check(all.size() == rebuilt.pool.tiles.size() and distinct.size() == all.size(), "no tile appears twice")
	_check(OnlineGame.my_id(_view_of(original, 1)) == 1, "my_id")
	_check(not OnlineGame.is_my_turn(_view_of(original, 1 - original.turns.current_player_id())), "not my turn")
	var current := original.turns.current_player_id()
	_check(OnlineGame.is_my_turn(_view_of(original, current)), "my turn")


func _test_rebuild_four_players_end() -> void:
	var original := GameSession.new(4, _dictionary)
	# Everything left in the bag goes to player 0, and player 3 gives up their tiles.
	original.bag.draw(0, original.bag.remaining_count())
	for tile in original.bag.hand(3).duplicate():
		original.bag.return_tile(3, tile)
		original.bag.draw(0, 1)
	var rebuilt := OnlineGame.session_from_view(_view_of(original, 2), _dictionary)
	_check(rebuilt != null, "rebuilds an endgame without crashing")
	if rebuilt != null:
		_check(rebuilt.bag.remaining_count() == 0 and rebuilt.bag.hand(3).is_empty(), "empty bag and hand")
		_check(rebuilt.bag.hand(0).size() == original.bag.hand(0).size(), "counts match")


func _test_finished_game_is_over() -> void:
	var view := _view_of(GameSession.new(2, _dictionary), 0)
	view["online"]["status"] = "finished"
	var rebuilt := OnlineGame.session_from_view(view, _dictionary)
	_check(rebuilt != null and rebuilt.is_game_over(), "a game ended early is over")
	_check(rebuilt != null and not rebuilt.winner_ids().is_empty(), "and has winners")
	_check(view["game"]["turns"]["game_complete"] == false, "the view itself is left untouched")


func _test_waiting_game_is_null() -> void:
	_check(OnlineGame.session_from_view({"online": {"status": "waiting"}, "me": 0, "game": null}, _dictionary) == null, "waiting game is null")


func _test_malformed() -> void:
	var view := _view_of(GameSession.new(2, _dictionary), 0)
	view["game"].erase("hand_counts")
	_check(OnlineGame.session_from_view(view, _dictionary) == null, "missing hand_counts is null")
	view = _view_of(GameSession.new(2, _dictionary), 0)
	view["game"]["hand_counts"][1] = 500
	_check(OnlineGame.session_from_view(view, _dictionary) == null, "oversized hand_counts is null")
	view = _view_of(GameSession.new(2, _dictionary), 0)
	view["game"]["bag_count"] = 1
	_check(OnlineGame.session_from_view(view, _dictionary) == null, "wrong bag_count is null")
	view = _view_of(GameSession.new(2, _dictionary), 0)
	view["game"]["board"] = "x"
	_check(OnlineGame.session_from_view(view, _dictionary) == null, "bad board is null")


# Each of these used to raise an engine error inside SaveGame.from_data.
func _test_bad_fields() -> void:
	var cases := {
		"turns not a dictionary": func(g: Dictionary) -> void: g["turns"] = 3,
		"scoring an array": func(g: Dictionary) -> void: g["scoring"] = [],
		"string in tile_states": func(g: Dictionary) -> void: g["tile_states"][5] = "x",
		"current player out of range": func(g: Dictionary) -> void: g["turns"]["current_player_id"] = 9,
		"player_names not an array": func(g: Dictionary) -> void: g["player_names"] = 3,
		"non-string name": func(g: Dictionary) -> void: g["player_names"] = [1, 2],
		"too many players": func(g: Dictionary) -> void: g["number_of_players"] = 9,
	}
	for label in cases:
		var view := _view_of(GameSession.new(2, _dictionary), 0)
		cases[label].call(view["game"])
		_check(OnlineGame.session_from_view(view, _dictionary) == null, label + " is null")
