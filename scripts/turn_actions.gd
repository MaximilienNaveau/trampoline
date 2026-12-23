# A turn written down as data: the list of what the player did (put a tile
# down, moved one, flipped one, marked one to give back…), each action a
# plain Dictionary, tiles named by their fixed index in TilePool (the
# identity save_game.gd uses). Online, the app sends this list when a turn
# ends and the server replays it on its own copy of the game (see
# scripts/server/game_server.gd): the same GameSession methods check it on
# both sides, so they can't disagree on what a turn is worth.
#
# The actions, one Dictionary each:
#   {"type": "place", "row", "col", "tile", "front"}   GameSession.place_tile
#       ("front", a bool, is the face the tile shows when put down; left
#       out, the tile keeps the face it has)
#   {"type": "remove", "row", "col"}              GameSession.remove_tile
#   {"type": "move", "from_row", "from_col", "to_row", "to_col"}
#   {"type": "move_block", "cells": [[col, row], …], "offset": [cols, rows]}
#   {"type": "flip", "row", "col"}                GameSession.flip_tile
#   {"type": "discard", "tile", "marked"}         GameSession.set_marked_for_discard
#   {"type": "reset"}                             GameSession.reset_turn
#
# The list comes from the network: nothing in it is trusted. Anything
# malformed or out of range is refused rather than allowed to crash.
class_name TurnActions
extends RefCounted


# Replays `actions` on `session`, in order, as the current player.
# Returns false at the first action that is malformed or that GameSession
# refuses — the session may then be half-changed: the caller throws it
# away (the server reloads the game from its file).
static func apply(session: GameSession, actions: Array) -> bool:
	for action in actions:
		if not action is Dictionary or not _apply_one(session, action):
			return false
	return true


# One action (see the list at the top). False if it's malformed or refused.
static func _apply_one(session: GameSession, action: Dictionary) -> bool:
	# Godot's `match` is like a C++ `switch` on strings, without fallthrough.
	match action.get("type"):
		"place":
			var row := _int(action.get("row"), Board.ROWS)
			var col := _int(action.get("col"), Board.COLUMNS)
			var tile := _tile(session, action.get("tile"))
			if row < 0 or col < 0 or tile == null:
				return false
			# `front` is optional, but when it's there it must be a bool.
			if action.has("front"):
				if not action["front"] is bool:
					return false
				tile.set_showing_front(action["front"])
			return session.place_tile(row, col, tile)
		"remove":
			var row := _int(action.get("row"), Board.ROWS)
			var col := _int(action.get("col"), Board.COLUMNS)
			return row >= 0 and col >= 0 and session.remove_tile(row, col) != null
		"move":
			var cells: Array[int] = [
				_int(action.get("from_row"), Board.ROWS),
				_int(action.get("from_col"), Board.COLUMNS),
				_int(action.get("to_row"), Board.ROWS),
				_int(action.get("to_col"), Board.COLUMNS),
			]
			if cells.has(-1):
				return false
			return session.move_tile(cells[0], cells[1], cells[2], cells[3])
		"move_block":
			var cells: Array[Vector2i] = []
			var last_cell := Vector2i(Board.COLUMNS - 1, Board.ROWS - 1)
			for cell in _list(action.get("cells")):
				var pair := _pair(cell, Vector2i.ZERO, last_cell)
				# The same cell twice would lift its tile twice (see
				# block_move.gd) and put an empty one down.
				if pair == _BAD or cells.has(pair):
					return false
				cells.append(pair)
			# An offset may be negative: up to a whole board's width/height
			# either way (BlockMove refuses a block that would leave it).
			var board_size := Vector2i(Board.COLUMNS, Board.ROWS)
			var offset := _pair(action.get("offset"), -board_size, board_size)
			if offset == _BAD:
				return false
			return session.move_tiles(cells, offset)
		"flip":
			var row := _int(action.get("row"), Board.ROWS)
			var col := _int(action.get("col"), Board.COLUMNS)
			return row >= 0 and col >= 0 and session.flip_tile(row, col)
		"discard":
			var tile := _tile(session, action.get("tile"))
			var marked = action.get("marked")
			return tile != null and marked is bool and session.set_marked_for_discard(tile, marked)
		"reset":
			session.reset_turn()
			return true
	return false


# What `_pair` returns for something that isn't a valid pair.
const _BAD := Vector2i(-1000, -1000)


# Whether `value` is a whole number. JSON gives every number as a float,
# so 3.0 is one, 3.5 isn't.
static func _whole(value: Variant) -> bool:
	return (value is int or value is float) and value == floor(value)


# `value` as a whole number from 0 to `limit` - 1, or -1 if it's anything
# else.
static func _int(value: Variant, limit: int) -> int:
	return int(value) if _whole(value) and value >= 0 and value < limit else -1


# `value`, a JSON `[x, y]`, as a `Vector2i` from `low` to `high` (both
# included) each way — or `_BAD` if it's anything else.
static func _pair(value: Variant, low: Vector2i, high: Vector2i) -> Vector2i:
	var list := _list(value)
	if list.size() != 2 or not _whole(list[0]) or not _whole(list[1]):
		return _BAD
	var pair := Vector2i(int(list[0]), int(list[1]))
	var inside := pair.x >= low.x and pair.x <= high.x and pair.y >= low.y and pair.y <= high.y
	return pair if inside else _BAD


# `value` if it's an Array, else an empty one.
static func _list(value: Variant) -> Array:
	return value if value is Array else []


# The tile at index `value` in the session's pool, or null if `value`
# isn't a valid index.
static func _tile(session: GameSession, value: Variant) -> Tile:
	var index := _int(value, session.pool.tiles.size())
	return session.pool.tiles[index] if index >= 0 else null
