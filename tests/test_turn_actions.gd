# Standalone checks for turn_actions.gd, runnable via:
#   godot4 --headless --path . --script tests/test_turn_actions.gd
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

	_test_replay_scores_like_live_play()
	_test_refused_actions()
	_test_malformed_actions()
	_test_reset_and_discard()
	_test_place_keeps_face()

	if _failures == 0:
		print("\nAll checks passed.")
	else:
		print("\n", _failures, " check(s) failed.")
	quit(1 if _failures > 0 else 0)


# Puts tiles whose yellow face spells `word` into player 0's hand (taken
# from the bag or any hand: the bag is shuffled, and a letter's every tile
# may already be in player 0's hand, as all 3 M's are about once in 1000
# deals) and returns their indexes in the pool, in order.
func _word_in_hand(session: GameSession, word: String) -> Array[int]:
	var indexes: Array[int] = []
	for letter in word:
		var places: Array = [session.bag.undrawn_tiles(), session.bag.hand(1), session.bag.hand(0)]
		var found := false
		for place in places:
			for tile in place:
				var index: int = session.pool.tiles.find(tile)
				# `not in indexes`: a tile already picked for an earlier letter.
				var fits: bool = tile.front_letter() == letter and tile.is_showing_front()
				if not found and fits and index not in indexes:
					place.erase(tile)
					session.bag.hand(0).append(tile)
					indexes.append(index)
					found = true
	return indexes


# The same word, put down live and replayed from actions, is worth the
# same: the actions go through the very same GameSession methods.
func _test_replay_scores_like_live_play() -> void:
	var live := GameSession.new(2, _dictionary)
	var replayed := SaveGame.from_data(JSON.parse_string(JSON.stringify(SaveGame.to_data(live))), _dictionary)
	var tiles_live := _word_in_hand(live, "MAISON")
	var tiles_replayed := _word_in_hand(replayed, "MAISON")
	var actions := []
	for i in range(tiles_live.size()):
		live.place_tile(4, i, live.pool.tiles[tiles_live[i]])
		actions.append({"type": "place", "row": 4.0, "col": float(i), "tile": float(tiles_replayed[i])})
	_check(TurnActions.apply(replayed, actions), "a word placed by actions is accepted")
	_check(replayed.board.word_at(4, 0) == "MAISON", "...and is on the board")
	_check(replayed.turn_points() == live.turn_points(), "...worth what it's worth live")
	_check(replayed.can_end_turn(), "...and the turn can end")


# Actions GameSession itself refuses: replaying stops, with false.
func _test_refused_actions() -> void:
	var session := GameSession.new(2, _dictionary)
	var other: Tile = session.bag.hand(1)[0]
	var index := session.pool.tiles.find(other)
	_check(
		not TurnActions.apply(session, [{"type": "place", "row": 0, "col": 0, "tile": index}]),
		"a tile from someone else's hand can't be placed"
	)
	_check(
		not TurnActions.apply(session, [{"type": "flip", "row": 0, "col": 0}]),
		"an empty cell can't be flipped"
	)
	_check(
		not TurnActions.apply(session, [{"type": "remove", "row": 3, "col": 3}]),
		"an empty cell can't be picked up"
	)


# Whatever comes from the network: refused, never a crash.
func _test_malformed_actions() -> void:
	var session := GameSession.new(2, _dictionary)
	var mine := session.pool.tiles.find(session.bag.hand(0)[0])
	var bad := [
		{"type": "place", "row": 13, "col": 0, "tile": mine},
		{"type": "place", "row": 0, "col": 9, "tile": mine},
		{"type": "place", "row": -1, "col": 0, "tile": mine},
		{"type": "place", "row": 0.5, "col": 0, "tile": mine},
		{"type": "place", "row": "x", "col": 0, "tile": mine},
		{"type": "place", "row": 0, "col": 0, "tile": 117},
		{"type": "place", "row": 0, "col": 0},
		{"type": "move", "from_row": 0, "from_col": 0, "to_row": 0},
		{"type": "move_block", "cells": [[0, 0], [0, 0]], "offset": [1, 0]},
		{"type": "move_block", "cells": [[0, 0]], "offset": [1]},
		{"type": "move_block", "cells": "all", "offset": [1, 0]},
		{"type": "discard", "tile": mine, "marked": "yes"},
		{"type": "explode"},
		{},
	]
	for action in bad:
		_check(not TurnActions.apply(session, [action]), "refused: %s" % JSON.stringify(action))
	_check(not TurnActions.apply(session, ["place"]), "refused: an action that isn't a dictionary")
	_check(session.bag.hand(0).size() == 13, "...and the hand is untouched")


# "Recommencer le tour" puts everything back; tiles marked to give back
# go back to the bag when the turn ends.
func _test_reset_and_discard() -> void:
	var session := GameSession.new(2, _dictionary)
	var tile: Tile = session.bag.hand(0)[0]
	var index := session.pool.tiles.find(tile)
	_check(
		TurnActions.apply(session, [
			{"type": "place", "row": 0, "col": 0, "tile": index},
			{"type": "reset"},
		]),
		"place then reset is accepted"
	)
	_check(session.board.is_empty(0, 0) and session.bag.hand(0).has(tile), "...and undoes the place")
	_check(
		TurnActions.apply(session, [{"type": "discard", "tile": index, "marked": true}]),
		"marking a tile to give back is accepted"
	)
	_check(session.marked_for_discard() == [tile], "...and marks it")


# A tile flipped in the hand before it's placed lands on the board with
# that face: the `front` of the place action says which.
func _test_place_keeps_face() -> void:
	var session := GameSession.new(2, _dictionary)
	# The copy is made before the flip, so its tile still shows its front.
	var copy := SaveGame.from_data(SaveGame.to_data(session), _dictionary)
	var tile: Tile = session.bag.hand(0)[0]
	tile.flip()
	var index := session.pool.tiles.find(tile)
	var action := {"type": "place", "row": 0, "col": 0, "tile": index, "front": tile.is_showing_front()}
	_check(TurnActions.apply(copy, [action]), "a place with a face is accepted")
	_check(not copy.board.tile_at(0, 0).is_showing_front(), "...and the tile shows that face")
	action["front"] = "yes"
	_check(not TurnActions.apply(copy, [action]), "a face that isn't a bool is refused")
