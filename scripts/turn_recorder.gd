# Writes a turn down as it is played: each method does what the same-named
# GameSession method does, and when that worked, appends the matching
# action (see turn_actions.gd) to `actions`. Online, the app sends that
# list when the turn ends. It's a thin wrapper, like a Python class holding
# a reference to another object and forwarding calls to it.
class_name TurnRecorder
extends RefCounted

# The game being played (a reference, not a copy).
var session: GameSession
# What was done so far, in order, in TurnActions' format.
var actions: Array = []


func _init(a_session: GameSession) -> void:
	session = a_session


# A tile's name in an action: its index in the pool.
func _index(tile: Tile) -> int:
	return session.pool.tiles.find(tile)


func place_tile(row: int, col: int, tile: Tile) -> bool:
	# The face is noted before placing, as it can't change in between.
	var front := tile.is_showing_front()
	var done := session.place_tile(row, col, tile)
	if done:
		actions.append(
			{"type": "place", "row": row, "col": col, "tile": _index(tile), "front": front}
		)
	return done


func remove_tile(row: int, col: int) -> Tile:
	var tile := session.remove_tile(row, col)
	if tile != null:
		actions.append({"type": "remove", "row": row, "col": col})
	return tile


func move_tile(from_row: int, from_col: int, to_row: int, to_col: int) -> bool:
	var done := session.move_tile(from_row, from_col, to_row, to_col)
	if done:
		actions.append(
			{
				"type": "move",
				"from_row": from_row,
				"from_col": from_col,
				"to_row": to_row,
				"to_col": to_col
			}
		)
	return done


func move_tiles(cells: Array[Vector2i], offset: Vector2i) -> bool:
	var done := session.move_tiles(cells, offset)
	if done:
		# Vector2i(col, row) written as the [col, row] pairs of TurnActions.
		var pairs := cells.map(func(cell: Vector2i) -> Array: return [cell.x, cell.y])
		actions.append({"type": "move_block", "cells": pairs, "offset": [offset.x, offset.y]})
	return done


func flip_tile(row: int, col: int) -> bool:
	var done := session.flip_tile(row, col)
	if done:
		actions.append({"type": "flip", "row": row, "col": col})
	return done


func set_marked_for_discard(tile: Tile, marked: bool) -> bool:
	var done := session.set_marked_for_discard(tile, marked)
	if done:
		actions.append({"type": "discard", "tile": _index(tile), "marked": marked})
	return done


# The earlier actions stay in the list: the server replays them all, in
# order, and this one undoes them.
func reset_turn() -> void:
	session.reset_turn()
	actions.append({"type": "reset"})
