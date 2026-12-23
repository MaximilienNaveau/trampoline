# The game's connection to the online server (see scripts/server/): one
# WebSocket, kept open, over which requests are sent and answers matched
# back by their `id`. No display here: screens `await` its coroutines.
class_name OnlineClient
extends Node

const URL := "wss://arbre-mojo.synology.me:20301"
# Must equal GameServer.PROTOCOL, or the server answers "update_required".
const PROTOCOL := 1
# Must equal GameServer.MAX_PLAYERS; copied because the server scripts are
# left out of the game exports (export_presets.cfg exclude_filter).
const MAX_PLAYERS := 4
# `user://` is Godot's per-user writable folder (like ~/.local/share/<app>).
const SETTINGS_PATH := "user://online.json"

# Pushed by the server, without being asked: a game of mine changed.
# A signal is Godot's observer pattern: `game_updated.emit(x)` calls every
# function connected with `game_updated.connect(f)` (like a Python callback list).
signal game_updated(game_id: String)
# The connection was lost after having been open.
signal disconnected

# Variables rather than constants so tests can point them elsewhere.
var url := URL
var settings_path := SETTINGS_PATH
var timeout_seconds := 10.0

var _socket: WebSocketPeer
var _was_open := false
var _next_id := 1
# Answers received and not yet collected by their `request`: id -> reply.
var _replies := {}
var _key := ""
var _name := ""


func is_online() -> bool:
	return _socket != null and _socket.get_ready_state() == WebSocketPeer.STATE_OPEN


# My name on the server, "" before the first successful hello.
func saved_name() -> String:
	_load_settings()
	return _name


# Opens the socket if needed and says hello. Returns "" once in, else the
# server's error code ("unknown_key" means: ask the player for a name, then
# call again with it), or "unreachable". A coroutine: callers `await` it
# (like Python's `await`; the game keeps running meanwhile).
func connect_as(wanted_name: String = "") -> String:
	_load_settings()
	if _key == "":
		# 32 random bytes as 64 hex characters: the device's secret key.
		_key = Crypto.new().generate_random_bytes(32).hex_encode()
	if not is_online():
		# A second call while the first is still opening the socket waits
		# for that same socket rather than opening another.
		if _socket == null or _socket.get_ready_state() != WebSocketPeer.STATE_CONNECTING:
			_socket = WebSocketPeer.new()
			_socket.connect_to_url(url)
		var deadline := Time.get_ticks_msec() + timeout_seconds * 1000.0
		# `_process` (below) polls the socket each frame; here we just wait.
		while not is_online():
			# null: another call waiting on the same socket gave up first.
			if (
				_socket == null
				or _socket.get_ready_state() == WebSocketPeer.STATE_CLOSED
				or Time.get_ticks_msec() > deadline
			):
				_socket = null
				return "unreachable"
			await get_tree().process_frame
	var fields := {"protocol": PROTOCOL, "key": _key}
	if wanted_name != "":
		fields["name"] = wanted_name
	var reply := await request("hello", fields)
	if reply.has("error"):
		return reply["error"]
	_name = reply["name"]
	_save_settings()
	return ""


# Sends `{type, id, ...fields}` and returns the server's answer with the
# same id, or `{"error": "unreachable"}` if the socket closes or too long passes.
func request(type: String, fields := {}) -> Dictionary:
	if not is_online():
		return {"error": "unreachable"}
	var id := _next_id
	_next_id += 1
	var message := fields.duplicate()
	message["type"] = type
	message["id"] = id
	_socket.send_text(JSON.stringify(message))
	var deadline := Time.get_ticks_msec() + timeout_seconds * 1000.0
	while not _replies.has(id):
		if not is_online() or Time.get_ticks_msec() > deadline:
			return {"error": "unreachable"}
		await get_tree().process_frame
	var reply: Dictionary = _replies[id]
	_replies.erase(id)
	return reply


# Godot calls `_process` every frame: reads what the server sent.
func _process(_delta: float) -> void:
	if _socket == null:
		return
	_socket.poll()
	while _socket.get_available_packet_count() > 0:
		var json := JSON.new()
		# Not `JSON.parse_string`: that logs an error on bad input.
		if json.parse(_socket.get_packet().get_string_from_utf8()) != OK or not json.data is Dictionary:
			continue
		var message: Dictionary = json.data
		if message.has("id"):
			# JSON numbers come back as floats: 1.0 -> 1 to match the key.
			_replies[int(message["id"])] = message
		elif message.get("type") == "game_updated":
			game_updated.emit(str(message.get("game")))
	var open := _socket.get_ready_state() == WebSocketPeer.STATE_OPEN
	if _was_open and not open:
		disconnected.emit()
	_was_open = open


# Reads the key and name saved by an earlier run; a missing or corrupt file
# means "no key yet". Only read once.
func _load_settings() -> void:
	if _key != "" or not FileAccess.file_exists(settings_path):
		return
	var json := JSON.new()
	if json.parse(FileAccess.get_file_as_string(settings_path)) == OK and json.data is Dictionary:
		_key = str(json.data.get("key", ""))
		_name = str(json.data.get("name", ""))


func _save_settings() -> void:
	var file := FileAccess.open(settings_path, FileAccess.WRITE)
	# null when the file can't be written (full disk…): then the key is
	# only kept until the game quits.
	if file == null:
		return
	file.store_string(JSON.stringify({"key": _key, "name": _name}))
