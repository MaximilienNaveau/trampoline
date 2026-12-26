# OnlinePlay (the online game on screen) against a real server on this
# machine, Ann and Bob playing, runnable via:
#   godot4 --headless --path . --script tests/test_online_play.gd
extends SceneTree

const _DIR := "user://test_online_play"
const _ServerNode := preload("res://scripts/server/server.gd")

var _failures := 0
var _server_node: Node
var _port := 47431
var _pump: Node
var _dictionary := FrenchDictionary.new()


# Calls the server node's `_process` each frame (see test_online_client.gd).
class _Pump extends Node:
	var target: Node

	func _process(delta: float) -> void:
		target._process(delta)


func _check(condition: bool, message: String) -> void:
	if condition:
		print("PASS: ", message)
	else:
		print("FAIL: ", message)
		_failures += 1


func _initialize() -> void:
	await process_frame
	_server_node = _ServerNode.new()
	while not _server_node.listen(_port, GameServer.new(_DIR, _dictionary)):
		_port += 1
	_pump = _Pump.new()
	_pump.target = _server_node
	root.add_child(_pump)

	var ann := _client("ann")
	var bob := _client("bob")
	await ann.connect_as("Ann")
	await bob.connect_as("Bob")
	await ann.request("add_friend", {"name": "Bob"})
	var game: String = (await ann.request("create_game", {"players": ["Bob"]}))["game"]
	await bob.request("accept_invitation", {"game": game})
	await ann.request("start_game", {"game": game})

	var play := OnlinePlay.new()
	play.client = ann
	play.dictionary = func() -> FrenchDictionary: return _dictionary
	root.add_child(play)
	# What main.gd does on `game_shown`: a new turn, its recorder.
	var shown := []
	play.game_shown.connect(
		func(session: GameSession) -> void:
			shown.append(session)
			play.turn = TurnRecorder.new(session)
	)
	var failed := []
	play.failed.connect(failed.append)

	play.show_game(game, await ann.request("get_game", {"game": game}))
	_check(play.is_on() and play.is_my_turn() and shown.size() == 1, "Ann's game is shown, her turn")

	# Ann passes. While her points are counted, Bob passes too: the push
	# about it comes before her turn is counted, and must not be lost.
	var stale_view := play.view
	var answer := await play.send_turn(shown[-1].play_time)
	_check(not answer.has("error"), "Ann's pass is accepted")
	await bob.request("get_game", {"game": game})
	await bob.request("submit_turn", {"game": game, "actions": [], "seconds": 1, "turns_played": 1})
	# The connection drops meanwhile too (the same as `disconnected`).
	play.refresh()
	await _frames(30)
	_check(shown.size() == 1, "...nothing rebuilt while her points are counted")
	play.turn_counted(answer)
	await _frames(30)
	_check(play.is_my_turn(), "...then the game is fetched again: Ann's turn after Bob's pass")

	# Ann's pass sent once more (its answer lost, say), now that her turn is
	# back: refused, not played twice, and nothing to tell her.
	play.view = stale_view
	failed.clear()
	answer = await play.send_turn(shown[-1].play_time)
	await _frames(30)
	_check(answer.get("error") == "game_changed", "her pass sent again is refused")
	_check(failed.is_empty(), "...silently")
	_check(int(play.view["online"]["turns_played"]) == 2, "...and the game shown as it is (2 turns)")

	# Ann arranges her hand, then the game is rebuilt (someone played): it
	# stays as she left it, for "Recommencer" too.
	var session: GameSession = shown[-1]
	session.bag.hand(0).reverse()
	session.bag.hand(0)[0].flip()
	var arranged := _hand_as_shown(session)
	play.show_game(game, await ann.request("get_game", {"game": game}))
	_check(shown[-1] != session, "the game is rebuilt")
	_check(_hand_as_shown(shown[-1]) == arranged, "...Ann's hand still arranged as she left it")
	shown[-1].reset_turn()
	_check(_hand_as_shown(shown[-1]) == arranged, "...and starting the turn over keeps it so")

	# A move made: a push (Bob ends the game, say) doesn't wipe it.
	play.turn.actions.append({"type": "reset"})
	var count := shown.size()
	play._on_game_updated(game)
	await _frames(30)
	_check(shown.size() == count, "a push doesn't rebuild over Ann's moves")

	play.leave()
	_check(not play.is_on(), "left: no online game on screen")

	for node in [play, ann, bob, _pump, _server_node]:
		node.free()
	_remove_dir(_DIR)
	for name in ["ann", "bob"]:
		DirAccess.remove_absolute("user://test_online_play_%s.json" % name)
	if _failures == 0:
		print("\nAll checks passed.")
	else:
		print("\n", _failures, " check(s) failed.")
	quit(1 if _failures > 0 else 0)


# Ann's hand as she sees it: each tile's index and face, in order.
func _hand_as_shown(session: GameSession) -> Array:
	return session.bag.hand(0).map(
		func(tile: Tile) -> Array: return [session.pool.tiles.find(tile), tile.is_showing_front()]
	)


# A client on the test server, saving its key to its own file, in the tree
# so its `_process` reads the socket.
func _client(name: String) -> OnlineClient:
	var client := OnlineClient.new()
	client.url = "ws://127.0.0.1:%d" % _port
	client.settings_path = "user://test_online_play_%s.json" % name
	root.add_child(client)
	return client


# Lets `count` frames pass: replies and pushes arrive meanwhile.
func _frames(count: int) -> void:
	for i in range(count):
		await process_frame


# Deletes `path` and everything in it.
func _remove_dir(path: String) -> void:
	for dir in DirAccess.get_directories_at(path):
		_remove_dir(path.path_join(dir))
	for file in DirAccess.get_files_at(path):
		DirAccess.remove_absolute(path.path_join(file))
	DirAccess.remove_absolute(path)
