# The online client against a real server on this machine, runnable via:
#   godot4 --headless --path . --script tests/test_online_client.gd
extends SceneTree

const _DIR := "user://test_online_client"
const _SETTINGS := "user://test_online_client_a.json"
const _SETTINGS_C := "user://test_online_client_c.json"
const _SETTINGS_B := "user://test_online_client_b.json"
const _ServerNode := preload("res://scripts/server/server.gd")

var _failures := 0
var _server_node: Node
var _port := 47391
var _pump: Node


# Calls the server node's `_process` each frame, as the scene tree would if
# it were in the tree (it isn't: its `_ready` reads the command line).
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
	# The root is only inside the tree from the first frame on, which nodes
	# need for `get_tree()`.
	await process_frame
	_start_server()
	_test_protocol_matches_server()
	await _test_first_hello_needs_a_name()
	await _test_second_run_reconnects()
	await _test_connect_twice_while_connecting()
	await _test_request_reply()
	await _test_push()
	await _test_second_device()
	await _test_unreachable_server()
	await _test_timeout_then_reconnect()
	await _test_ipv6_first()

	_pump.free()
	_server_node.free()
	for path in [_SETTINGS, _SETTINGS_B, _SETTINGS_C]:
		DirAccess.remove_absolute(path)
	for file in DirAccess.get_files_at(_DIR):
		DirAccess.remove_absolute(_DIR.path_join(file))
	# Left behind, they would pile up to the unfinished-games limit.
	var games := _DIR.path_join("games")
	for file in DirAccess.get_files_at(games):
		DirAccess.remove_absolute(games.path_join(file))
	DirAccess.remove_absolute(games)
	DirAccess.remove_absolute(_DIR)
	if _failures == 0:
		print("\nAll checks passed.")
	else:
		print("\n", _failures, " check(s) failed.")
	quit(1 if _failures > 0 else 0)


func _start_server() -> void:
	_server_node = _ServerNode.new()
	while not _server_node.listen(_port, GameServer.new(_DIR, FrenchDictionary.new())):
		_port += 1
	_pump = _Pump.new()
	_pump.target = _server_node
	root.add_child(_pump)


# A client on the test server, saving to `settings`, in the tree so its
# `_process` runs.
func _client(settings: String) -> OnlineClient:
	var client := OnlineClient.new()
	client.url = "ws://127.0.0.1:%d" % _port
	client.settings_path = settings
	root.add_child(client)
	return client


func _test_protocol_matches_server() -> void:
	_check(OnlineClient.PROTOCOL == GameServer.PROTOCOL, "client and server speak the same protocol")
	_check(OnlineClient.MAX_PLAYERS == GameServer.MAX_PLAYERS, "client and server agree on the player limit")
	_check(OnlineClient.KEEP_FINISHED_SECONDS == GameServer.KEEP_FINISHED_SECONDS, "client and server agree on how long a finished game is kept")


func _test_first_hello_needs_a_name() -> void:
	var client := _client(_SETTINGS)
	_check(await client.connect_as() == "unknown_key", "first hello without a name: unknown_key")
	_check(await client.connect_as("Zoé") == "", "...with a name: in")
	_check(client.saved_name() == "Zoé", "the name is saved")
	var json := JSON.new()
	json.parse(FileAccess.get_file_as_string(_SETTINGS))
	var key: String = json.data["key"]
	_check(key.length() == 64 and key.is_valid_hex_number(), "the settings file holds a 64-hex key")
	client.queue_free()


func _test_second_run_reconnects() -> void:
	var client := _client(_SETTINGS)
	_check(await client.connect_as() == "", "a new client with the same settings reconnects")
	client.queue_free()


func _test_connect_twice_while_connecting() -> void:
	var client := _client(_SETTINGS)
	var results := []
	# Not awaited: each call runs until its first wait, so both are
	# connecting at once (like two Python tasks started on one event loop).
	var connect := func() -> void: results.append(await client.connect_as())
	connect.call()
	var socket: WebSocketPeer = client._socket
	connect.call()
	_check(client._socket == socket, "a second connect while connecting reuses the socket")
	while results.size() < 2:
		await process_frame
	_check(results == ["", ""], "...and both get in")
	client.queue_free()


func _test_request_reply() -> void:
	var client := _client(_SETTINGS)
	await client.connect_as()
	var reply := await client.request("list_friends")
	_check(reply.get("friends") == [] and reply.has("id"), "list_friends: an empty friends list with its id")
	client.queue_free()


func _test_push() -> void:
	var a := _client(_SETTINGS)
	var b := _client(_SETTINGS_B)
	await a.connect_as()
	await b.connect_as("Bob")
	var pushed := []
	b.game_updated.connect(pushed.append)
	await a.request("add_friend", {"name": "Bob"})
	await a.request("create_game", {"players": ["Bob"]})
	for i in range(30):
		await process_frame
	_check(pushed.size() > 0, "the invited player's client gets game_updated")
	a.queue_free()
	b.queue_free()


# A second device comes in with a code from the first, and hears about
# what the first one does.
func _test_second_device() -> void:
	var phone := _client(_SETTINGS)
	var laptop := _client(_SETTINGS_C)
	await phone.connect_as()
	_check(await laptop.use_code("AAAAA-AAAAA") == "bad_code", "a wrong code: bad_code")
	_check(await laptop.connect_as() == "unknown_key", "...and still no account")
	var code: String = (await phone.request("create_code"))["code"]
	_check(await laptop.use_code(code) == "", "the first device's code: in")
	_check(laptop.saved_name() == "Zoé", "...under the same name")
	var told_phone := []
	var told_laptop := []
	phone.game_updated.connect(told_phone.append)
	laptop.game_updated.connect(told_laptop.append)
	await phone.request("create_game", {"players": ["Bob"]})
	for i in range(30):
		await process_frame
	_check(told_laptop.size() == 1, "the phone makes a game: the laptop is told")
	_check(told_phone.is_empty(), "...the phone itself isn't")
	phone.queue_free()
	laptop.queue_free()


func _test_unreachable_server() -> void:
	var client := _client(_SETTINGS)
	client.url = "ws://127.0.0.1:1"
	client.timeout_seconds = 1.0
	var started := Time.get_ticks_msec()
	_check(await client.connect_as() == "unreachable", "a closed port: unreachable")
	_check(Time.get_ticks_msec() - started < 3000, "...within about the timeout")
	client.queue_free()


# A server that stops answering (its pump paused): the request gives up and
# drops the socket, and the next one connects again.
func _test_timeout_then_reconnect() -> void:
	var client := _client(_SETTINGS)
	await client.connect_as()
	client.timeout_seconds = 0.5
	var drops := []
	client.disconnected.connect(func() -> void: drops.append(true))
	_pump.set_process(false)
	var reply := await client.request("list_friends")
	_check(reply.get("error") == "unreachable" and not client.is_online(), "no answer: unreachable, and the socket dropped")
	reply = await client.request("list_friends")
	_check(reply.has("error"), "...still no server: the reconnect fails")
	for i in range(5):
		await process_frame
	_check(drops.size() == 1, "...and only the lost connection is announced, not the failed one")
	_pump.set_process(true)
	client.timeout_seconds = 5.0
	reply = await client.request("list_friends")
	_check(reply.has("friends"), "the server back: the next request reconnects and succeeds")
	client.queue_free()


# The server listens on 127.0.0.1 only: "localhost" (::1, then 127.0.0.1)
# must try IPv6 first and still get in over IPv4.
func _test_ipv6_first() -> void:
	var has_ipv6 := Array(IP.resolve_hostname_addresses("localhost")).any(
		func(address: String) -> bool: return address.contains(":")
	)
	if not has_ipv6:
		print("SKIP: no IPv6 address for localhost")
		return
	var client := _client(_SETTINGS)
	client.url = "ws://localhost:%d" % _port
	var targets: Array = await client._targets(Time.get_ticks_msec() + 5000.0)
	# Godot writes ::1 out in full.
	_check(targets[0][0] == "ws://[0:0:0:0:0:0:0:1]:%d" % _port, "a host name's IPv6 address comes first")
	_check(targets[-1][0] == "ws://127.0.0.1:%d" % _port, "...then its IPv4 one")
	_check(targets.all(func(target: Array) -> bool: return target[1] is TLSOptions), "...each checking the certificate against the name")
	_check(await client.connect_as() == "", "IPv6 refused: in over IPv4")
	client.queue_free()
