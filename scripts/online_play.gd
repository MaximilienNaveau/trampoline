# The online game on screen (see doc/SERVER.md), as far as the server is
# concerned: which game it is, what the server last said about it, sending
# my turn, and fetching the game again when it changed on the server.
# main.gd draws whatever it is handed (`game_shown`) and says what went
# wrong (`failed`): this script shows nothing itself.
#
# A Node (not a plain object) for its `_notification`: Godot sends it when
# the app comes back from the background. main.gd adds it as a child.
class_name OnlinePlay
extends Node

# Show `session`, the game on screen as the server has it now, rebuilt
# from scratch (a turn under way starts over).
signal game_shown(session: GameSession)
# A request about the game failed: `error` is the server's code (see
# OnlineMenu.error_text for what the player reads).
signal failed(error: String)

# Set by main.gd before adding this node: the connection to the server,
# and where the dictionary comes from (main.gd loads it once, on a thread).
var client: OnlineClient
var dictionary: Callable
# The turn under way on screen (main.gd's, renewed each turn): its moves
# are what a rebuild would wipe.
var turn: TurnRecorder
# The game on screen, by its server id; "" for none (a game on this device).
var game_id := ""
# What the server last sent about it (see OnlineGame): whose turn, my place…
var view: Dictionary

# The game's play time when `view` arrived: my turn's seconds are what it
# has gained since (see `send_turn`).
var _play_time := 0.0
# From sending my turn until main.gd has counted its points (see
# `turn_counted`): the game is not rebuilt meanwhile.
var _sending := false
# The game changed on the server while `_sending`: the server's answer to
# my turn may be out of date already (the next player was quick), so the
# game is fetched again once the points are counted.
var _update_missed := false
# Game id -> the session as this device last showed it, to recap what the
# others scored meanwhile (see `scored_since`). Kept while the app runs.
var _last_seen := {}
# Game id -> the session last on screen: how I arranged my hand in it is
# kept when the game is rebuilt (see `show_game`), as the server doesn't
# know. Kept while the app runs.
var _arranged := {}


func _ready() -> void:
	client.game_updated.connect(_on_game_updated)
	# The connection dropped: pushes may have been missed.
	client.disconnected.connect(refresh)


# Godot calls `_notification` for engine-wide events: this one when the app
# returns to the foreground (on Android), maybe after missing pushes.
func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_RESUMED:
		refresh()


# Whether an online game is on screen.
func is_on() -> bool:
	return game_id != ""


# My place in the players' order.
func my_id() -> int:
	return OnlineGame.my_id(view)


# Whether it's my turn in the game on screen.
func is_my_turn() -> bool:
	return OnlineGame.is_my_turn(view)


# Shows game `id` as `game_view` (the server's answer to "get_game") has
# it. A view that isn't a game (not started, malformed) is ignored.
func show_game(id: String, game_view: Dictionary) -> void:
	var session := OnlineGame.session_from_view(game_view, dictionary.call())
	if session == null:
		return
	game_id = id
	view = game_view
	# My hand as I arranged it, maybe while waiting for my turn.
	var before: GameSession = _arranged.get(id)
	if before != null:
		var old_hand := before.bag.hand(my_id())
		HandTiles.keep_arrangement(session.bag.hand(my_id()), session.pool, old_hand, before.pool)
		# Noted again, so that "Recommencer" keeps the arrangement too.
		var hand := session.bag.hand(session.turns.current_player_id())
		session.turn_start = TurnStart.new(session.board, hand, session.dictionary)
	_arranged[id] = session
	_play_time = session.play_time
	game_shown.emit(session)


# The game is left (back to the menus).
func leave() -> void:
	game_id = ""
	turn = null


# Sends my turn's moves (`turn`), the game's play time now being
# `play_time`. Returns the server's answer: the game's new state, to pass
# to `turn_counted` once its points are counted, or an error — then the
# turn is over here: `failed` says why (unless it's only that an earlier send of
# this turn counted), and the game fetched as the server has it, except
# when the server can't be reached (the moves stay, to send again).
func send_turn(play_time: float) -> Dictionary:
	_sending = true
	_update_missed = false
	var fields := {
		"game": game_id,
		"actions": turn.actions,
		"seconds": play_time - _play_time,
		# The turns played in the game this turn was played on (see
		# GameServer._submit_turn): a send for a game moved on is refused.
		"turns_played": view["online"].get("turns_played", 0),
	}
	var answer := await client.request("submit_turn", fields)
	if not answer.has("error"):
		return answer
	_sending = false
	var error: String = answer["error"]
	# An earlier send of this turn probably counted (its answer was lost):
	# "not_your_turn", or "game_changed" once my turn is back. No refusal to
	# show then, just the game.
	if not error in ["not_your_turn", "game_changed"]:
		failed.emit(error)
	if error != "unreachable":
		_fetch(false)
	return answer


# My turn's points are counted: shows `answer`, what `send_turn` returned.
# Fetched again if it changed meanwhile, or if it's my turn again already
# (the others are done): only "get_game" makes the server start timing it.
# Not once it's over: nothing more can change (and the end screen would
# show twice).
func turn_counted(answer: Dictionary) -> void:
	_sending = false
	# No recap of my own turn (see `scored_since`): forgetting the last
	# state seen makes the new one the next recap's starting point.
	_last_seen.erase(game_id)
	show_game(game_id, answer)
	if view["online"]["status"] == "playing" and (_update_missed or is_my_turn()):
		_fetch(true)


# The session as I last saw this game if the others scored since (null if
# not, or on its first showing in this run); `session` is remembered as
# seen. For main.gd's recap between turns.
func scored_since(session: GameSession) -> GameSession:
	var seen: GameSession = _last_seen.get(game_id)
	_last_seen[game_id] = session
	if seen == null or seen.turns.all_player_scores() == session.turns.all_player_scores():
		return null
	return seen


# The app is back from the background, or the connection dropped: pushes
# may have been missed, so the game on screen is fetched again (which
# reconnects). A finished game can't have changed, and during my own turn
# a rebuild would restart its clock (the turn's time would go uncounted);
# a game ended meanwhile shows when the turn is sent. Once my turn is
# being sent, it is no longer mine to lose (see `_update_missed`).
func refresh() -> void:
	if not is_on() or view["online"]["status"] != "playing":
		return
	if _sending or not is_my_turn():
		_on_game_updated(game_id)


# The server says one of my games changed (pushed: see OnlineClient). The
# one on screen is fetched again — later if my turn is being sent, never
# if my turn has moves a rebuild would wipe (sending them will tell). The
# online menu deals with the others.
func _on_game_updated(id: String) -> void:
	if id != game_id:
		return
	if _sending:
		_update_missed = true
		return
	if not _has_moves():
		_fetch(true)


# Whether my turn is under way with moves made.
func _has_moves() -> bool:
	return is_my_turn() and turn != null and not turn.actions.is_empty()


# Asks the server for the game on screen and shows it. On failure, what's
# on screen stays. The turn may have moved on while waiting: a turn being
# sent meanwhile (pressed again after a refusal, say) is not rebuilt under,
# and with `keep_moves` (a fetch nobody asked for) nor are its moves.
func _fetch(keep_moves: bool) -> void:
	var shown := game_id
	var answer := await client.request("get_game", {"game": shown})
	# Left the game (or opened another) while waiting: too late.
	if game_id != shown:
		return
	if _sending:
		_update_missed = true
		return
	if keep_moves and _has_moves():
		return
	if answer.has("error"):
		failed.emit(answer["error"])
	else:
		show_game(shown, answer)
