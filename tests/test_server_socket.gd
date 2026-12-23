# The online server over a real WebSocket, on this machine, runnable via:
#   godot4 --headless --path . --script tests/test_server_socket.gd
# The protocol itself is checked in test_server.gd; this only checks that
# server.gd gets messages to GameServer and the answers back.
extends SceneTree

const _DIR := "user://test_server_socket"
const _ServerNode := preload("res://scripts/server/server.gd")

var _failures := 0


func _check(condition: bool, message: String) -> void:
	if condition:
		print("PASS: ", message)
	else:
		print("FAIL: ", message)
		_failures += 1


func _initialize() -> void:
	var logic := GameServer.new(_DIR, FrenchDictionary.new())
	var key := "ab".repeat(32)  # a device key: 64 hex characters
	# Not added to the scene tree (its `_ready` would read this test's own
	# command line): its `_process` is called by hand below instead.
	var node: Node = _ServerNode.new()
	var port := 47391
	while not node.listen(port, logic):
		port += 1
	var client := WebSocketPeer.new()
	client.connect_to_url("ws://127.0.0.1:%d" % port)

	var answer: Dictionary = await _exchange(node, client, {"type": "hello", "id": 1, "protocol": 1, "key": key, "name": "Alice"})
	_check(answer.get("name") == "Alice", "hello over the socket: Alice's account is made")
	answer = await _exchange(node, client, "not json")
	_check(answer.get("error") == "bad_request", "text that isn't JSON: bad_request")
	answer = await _exchange(node, client, {"type": "hello", "id": 2, "protocol": 9, "key": key})
	_check(answer.get("error") == "update_required", "another protocol: update_required")
	for i in range(50):
		await _step(node, client)
	_check(client.get_ready_state() == WebSocketPeer.STATE_CLOSED, "...and the server closes the connection")

	node.free()
	for file in DirAccess.get_files_at(_DIR):
		DirAccess.remove_absolute(_DIR.path_join(file))
	DirAccess.remove_absolute(_DIR.path_join("games"))
	DirAccess.remove_absolute(_DIR)
	if _failures == 0:
		print("\nAll checks passed.")
	else:
		print("\n", _failures, " check(s) failed.")
	quit(1 if _failures > 0 else 0)


# One turn of both ends: the server reads and answers, the client polls.
func _step(node: Node, client: WebSocketPeer) -> void:
	node._process(0.01)
	client.poll()
	await process_frame


# Sends `message` (JSON-encoded unless it's already text) once the
# connection is open, and returns the server's answer ({} if none came).
func _exchange(node: Node, client: WebSocketPeer, message: Variant) -> Dictionary:
	for i in range(200):
		if client.get_ready_state() == WebSocketPeer.STATE_OPEN:
			break
		await _step(node, client)
	client.send_text(message if message is String else JSON.stringify(message))
	for i in range(200):
		await _step(node, client)
		if client.get_available_packet_count() > 0:
			var answer = JSON.parse_string(client.get_packet().get_string_from_utf8())
			return answer if answer is Dictionary else {}
	return {}
