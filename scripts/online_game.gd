# Turns what the online server sends a player (see GameServer._view) back
# into a GameSession the normal screens can show.
#
# The server hides what `me` must not know: the other players' hands and
# the bag's order. Every tile is fixed by its index in the pool (see
# save_game.gd), so the tiles neither on the board nor in my hand are
# exactly the hidden ones: here they are dealt out as placeholders, in
# index order, to the other hands and the bag. Their letters are never
# shown (hands are hidden, the bag is only counted).
class_name OnlineGame
extends RefCounted


# My place in the players' order.
static func my_id(view: Dictionary) -> int:
	return int(view["me"])


# Whether it's my turn in this started game.
static func is_my_turn(view: Dictionary) -> bool:
	var game = view["game"]
	return (
		view["online"]["status"] == "playing"
		and game != null
		and int(game["turns"]["current_player_id"]) == my_id(view)
	)


# The game in `view` as a session, or null if it hasn't started (`game`
# is null) or the view is malformed. The view is network data: nothing in
# it is trusted.
static func session_from_view(view: Dictionary, dictionary: FrenchDictionary) -> GameSession:
	var game = view.get("game")
	if not game is Dictionary:
		return null
	var counts = game.get("hand_counts")
	var bag_count = game.get("bag_count")
	var hands = game.get("hands")
	var board = game.get("board")
	var states = game.get("tile_states")
	var me = view.get("me")
	if not (
		counts is Array
		and _is_number(bag_count)
		and hands is Dictionary
		and board is Array
		and states is Array
		and _is_number(me)
	):
		return null
	var pool_size := TilePool.new().tiles.size()
	var my_hand = hands.get(str(int(me)))
	if not _fields_ok(game, int(me)):
		return null
	if (
		counts.size() != int(game["number_of_players"])
		or not my_hand is Array
		or states.size() != pool_size
		or board.size() != Board.ROWS
	):
		return null

	# The tiles I can see: on the board or in my hand.
	var known := {}
	var seen: Array = my_hand.duplicate()
	for row in board:
		if not row is Array or row.size() != Board.COLUMNS:
			return null
		seen.append_array(row)
	for index in seen:
		if not _is_number(index):
			return null
		if int(index) != -1:
			known[int(index)] = true
	# `known` is a set: fewer entries than tiles seen means one is twice.
	var shown := seen.filter(func(i): return int(i) != -1).size()
	if known.size() != shown:
		return null
	if known.keys().any(func(i): return i < 0 or i >= pool_size):
		return null
	# `range(pool_size)` minus the known ones: the hidden tiles.
	var unknown := []
	for index in range(pool_size):
		if not known.has(index):
			unknown.append(index)
	# Deal the hidden tiles: each other hand takes its count, the bag the rest.
	var data: Dictionary = game.duplicate()
	var all_hands := {str(int(me)): my_hand}
	var next := 0
	for player_id in range(counts.size()):
		if player_id == int(me):
			continue
		if not _is_number(counts[player_id]) or int(counts[player_id]) < 0:
			return null
		var count := int(counts[player_id])
		if next + count > unknown.size():
			return null
		all_hands[str(player_id)] = unknown.slice(next, next + count)
		next += count
	if unknown.size() - next != int(bag_count):
		return null
	data["hands"] = all_hands
	data["undrawn"] = unknown.slice(next)
	# A game stopped with `end_game` is finished on the server, its data
	# left as it was: it's over all the same, scores as they stand. `str()`
	# first, since comparing a number with a String is a script error.
	var online = view.get("online")
	if online is Dictionary and str(online.get("status")) == "finished":
		# A copy, so the view's own `turns` is left untouched.
		data["turns"] = data["turns"].duplicate()
		data["turns"]["game_complete"] = true
	return SaveGame.from_data(data, dictionary)


# JSON numbers arrive as floats, but a hand-made message might send an int.
static func _is_number(value: Variant) -> bool:
	return value is float or value is int


# Whether the parts of `game` that SaveGame.from_data would trip over have
# the right types and ranges (2 to 4 players, `me` and the current player
# among them). Checking first keeps bad network data from raising engine
# errors, which `is` tests alone can't catch inside from_data.
static func _fields_ok(game: Dictionary, me: int) -> bool:
	var players = game.get("number_of_players")
	if not _is_number(players) or int(players) < 2 or int(players) > 4:
		return false
	if me < 0 or me >= int(players):
		return false
	var turns = game.get("turns")
	var scoring = game.get("scoring")
	if not turns is Dictionary or not scoring is Dictionary:
		return false
	# Every key restore_state reads, with the container type it iterates.
	for key in ["scores", "finished"]:
		if not turns.get(key) is Array or turns[key].size() != int(players):
			return false
	for key in ["line_bonus_claimed", "filled_count_at_turn_start"]:
		if not scoring.get(key) is Array:
			return false
	if not turns.get("game_complete") is bool or not scoring.get("board_bonus_claimed") is bool:
		return false
	var current = turns.get("current_player_id")
	if not _is_number(current) or int(current) < 0 or int(current) >= int(players):
		return false
	if game["tile_states"].any(func(state): return not state is bool):
		return false
	# Names are optional (older saves have none).
	var names = game.get("player_names", [])
	return names is Array and names.all(func(n): return n is String)
