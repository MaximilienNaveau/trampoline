# Standalone checks for turn_recorder.gd, runnable via:
#   godot4 --headless --path . --script tests/test_turn_recorder.gd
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

	_test_replay_matches_live()
	_test_refused_not_recorded()
	_test_reset_recorded()
	_test_block_move_replays()
	_test_discard_replays()

	if _failures == 0:
		print("\nAll checks passed.")
	else:
		print("\n", _failures, " check(s) failed.")
	quit(1 if _failures > 0 else 0)


# A session and a copy of it as it is before the turn (what the server
# holds), the way a network round trip makes it.
func _session_and_copy() -> Array:
	var session := GameSession.new(2, _dictionary)
	var copy := SaveGame.from_data(JSON.parse_string(JSON.stringify(SaveGame.to_data(session))), _dictionary)
	return [session, copy]


# Whether two boards hold the same letters showing the same faces.
func _same_board(a: Board, b: Board) -> bool:
	for row in range(Board.ROWS):
		for col in range(Board.COLUMNS):
			var x := a.tile_at(row, col)
			var y := b.tile_at(row, col)
			if (x == null) != (y == null):
				return false
			if x != null and (x.front_letter() != y.front_letter() or x.is_showing_front() != y.is_showing_front()):
				return false
	return true


# Plays a few tiles into row 4 of `session` through `recorder`: place,
# flip in hand, move, remove and re-place, mark, flip on the board.
func _play(session: GameSession, recorder: TurnRecorder) -> void:
	var hand := session.bag.hand(0)
	var first: Tile = hand[0]
	first.flip()
	recorder.place_tile(4, 0, first)
	recorder.place_tile(4, 1, hand[0])
	recorder.place_tile(4, 2, hand[0])
	recorder.move_tile(4, 2, 4, 3)
	recorder.remove_tile(4, 1)
	recorder.place_tile(4, 1, hand[hand.size() - 1])
	recorder.set_marked_for_discard(hand[0], true)
	recorder.flip_tile(4, 3)


func _test_replay_matches_live() -> void:
	var pair := _session_and_copy()
	var live: GameSession = pair[0]
	var replayed: GameSession = pair[1]
	var recorder := TurnRecorder.new(live)
	_play(live, recorder)
	_check(recorder.actions.size() == 8, "every successful action is recorded")
	_check(TurnActions.apply(replayed, JSON.parse_string(JSON.stringify(recorder.actions))), "the recorded list replays")
	_check(_same_board(live.board, replayed.board), "...to the same board, faces included")
	_check(replayed.turn_points() == live.turn_points(), "...worth the same")
	_check(replayed.can_end_turn() == live.can_end_turn(), "...and as endable")
	_check(replayed.marked_for_discard().size() == live.marked_for_discard().size(), "...with the same tiles marked")


func _test_refused_not_recorded() -> void:
	var session := GameSession.new(2, _dictionary)
	var recorder := TurnRecorder.new(session)
	var hand := session.bag.hand(0)
	recorder.place_tile(0, 0, hand[0])
	var before := recorder.actions.size()
	_check(not recorder.place_tile(0, 0, session.bag.hand(1)[0]), "a tile from another hand is refused")
	_check(not recorder.flip_tile(5, 5) and recorder.remove_tile(7, 7) == null, "nothing to flip or pick up: refused")
	_check(recorder.actions.size() == before, "...and not recorded")


func _test_reset_recorded() -> void:
	var pair := _session_and_copy()
	var live: GameSession = pair[0]
	var replayed: GameSession = pair[1]
	var recorder := TurnRecorder.new(live)
	recorder.place_tile(4, 0, live.bag.hand(0)[0])
	recorder.reset_turn()
	_check(TurnActions.apply(replayed, recorder.actions), "place then reset replays")
	_check(_same_board(live.board, replayed.board) and replayed.board.is_empty(4, 0), "...to the turn-start board")


# Two tiles slid as a block, by an offset that differs in columns and rows:
# swapping them in the [col, row] pairs would land elsewhere.
func _test_block_move_replays() -> void:
	var pair := _session_and_copy()
	var live: GameSession = pair[0]
	var replayed: GameSession = pair[1]
	var recorder := TurnRecorder.new(live)
	recorder.place_tile(4, 1, live.bag.hand(0)[0])
	recorder.place_tile(4, 2, live.bag.hand(0)[0])
	# Cells are Vector2i(col, row).
	var cells: Array[Vector2i] = [Vector2i(1, 4), Vector2i(2, 4)]
	_check(recorder.move_tiles(cells, Vector2i(3, 1)), "a block moves")
	_check(TurnActions.apply(replayed, JSON.parse_string(JSON.stringify(recorder.actions))), "...and replays")
	_check(_same_board(live.board, replayed.board) and not replayed.board.is_empty(5, 4), "...to the same cells")


func _test_discard_replays() -> void:
	var pair := _session_and_copy()
	var live: GameSession = pair[0]
	var replayed: GameSession = pair[1]
	var recorder := TurnRecorder.new(live)
	var hand := live.bag.hand(0)
	recorder.set_marked_for_discard(hand[0], true)
	recorder.set_marked_for_discard(hand[1], true)
	recorder.set_marked_for_discard(hand[0], false)
	_check(TurnActions.apply(replayed, JSON.parse_string(JSON.stringify(recorder.actions))), "marking and unmarking replays")
	# Tiles are compared by their index in the pool: each session has its own.
	var marked := func(session: GameSession) -> Array:
		return session.marked_for_discard().map(func(tile: Tile) -> int: return session.pool.tiles.find(tile))
	_check(marked.call(replayed) == marked.call(live) and marked.call(live).size() == 1, "...leaving the same tile marked")
