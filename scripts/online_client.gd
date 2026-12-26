# The game's connection to the online server (see scripts/server/): one
# WebSocket, kept open, over which requests are sent and answers matched
# back by their `id`. No display here: screens `await` its coroutines.
class_name OnlineClient
extends Node

# Pushed by the server, without being asked: a game of mine changed.
# A signal is Godot's observer pattern: `game_updated.emit(x)` calls every
# function connected with `game_updated.connect(f)` (like a Python callback list).
signal game_updated(game_id: String)
# A connection the server had welcomed (hello accepted) was lost. One that
# never got that far says nothing, so a failed reconnect can't repeat it.
signal disconnected

const URL := "wss://arbre-mojo.synology.me:20301"
# Must equal GameServer.PROTOCOL, or the server answers "update_required".
const PROTOCOL := 1
# Must equal GameServer.MAX_PLAYERS; copied because the server scripts are
# left out of the game exports (export_presets.cfg exclude_filter).
const MAX_PLAYERS := 4
# Must equal GameServer.KEEP_FINISHED_SECONDS (copied for the same reason):
# how long the server keeps a finished game, 30 days.
const KEEP_FINISHED_SECONDS := 30 * 24 * 3600
# `user://` is Godot's per-user writable folder (like ~/.local/share/<app>).
const SETTINGS_PATH := "user://online.json"
# How long each of the server's addresses gets before the next is tried
# (see `_open`).
const ATTEMPT_SECONDS := 3.0

# Variables rather than constants so tests can point them elsewhere.
var url := URL
var settings_path := SETTINGS_PATH
var timeout_seconds := 10.0

var _socket: WebSocketPeer
# True while `_open` runs: a second `connect_as` then waits for it.
var _opening := false
# True once the server accepted a hello on `_socket`.
var _welcomed := false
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
		# for it rather than opening another.
		if _opening:
			while _opening:
				await get_tree().process_frame
		else:
			await _open()
		if not is_online():
			return "unreachable"
	var fields := {"protocol": PROTOCOL, "key": _key}
	if wanted_name != "":
		fields["name"] = wanted_name
	var reply := await request("hello", fields)
	if reply.has("error"):
		return reply["error"]
	_welcomed = true
	_name = reply["name"]
	_save_settings()
	return ""


# Links this device to the account `code` was made for (on another device,
# or by the server's operator), leaving the one it had, and comes in under
# that name. Returns "" once in, else the error code ("bad_code"…).
func use_code(code: String) -> String:
	# "unknown_key" is fine: a new device, connected but with no account.
	var error := await connect_as()
	if not error in ["", "unknown_key"]:
		return error
	var reply := await request("use_code", {"key": _key, "code": code})
	if reply.has("error"):
		return reply["error"]
	return await connect_as()


# Opens `_socket` to `url`, giving up after `timeout_seconds`. A server
# name with several addresses gets them one at a time, IPv6 first, each
# for ATTEMPT_SECONDS: at home, behind the Bbox, the public IPv4 address
# doesn't lead back to the NAS, and Godot alone would wait on it until the
# system gives up. The certificate is still checked against the name.
func _open() -> void:
	_opening = true
	var deadline := Time.get_ticks_msec() + timeout_seconds * 1000.0
	var targets := await _targets(deadline)
	for i in range(targets.size()):
		_socket = WebSocketPeer.new()
		# A ping every 20 s: the reverse proxy doesn't close an idle
		# connection, and a dead one (no pong back) is closed by Godot.
		_socket.heartbeat_interval = 20.0
		_socket.connect_to_url(targets[i][0], targets[i][1])
		# The last address gets whatever time is left.
		var give_up := (
			deadline
			if i == targets.size() - 1
			else minf(deadline, Time.get_ticks_msec() + ATTEMPT_SECONDS * 1000.0)
		)
		# `_process` (below) polls the socket each frame; here we just wait.
		while (
			_socket.get_ready_state() == WebSocketPeer.STATE_CONNECTING
			and Time.get_ticks_msec() < give_up
		):
			await get_tree().process_frame
		if is_online():
			break
		_socket.close()
		_socket = null
	_opening = false


# [url, TLS options] pairs to try, in order: one per address of `url`'s
# host name, IPv6 first, with the certificate checked against that name
# (`TLSOptions.client(null, name)`: the system's trusted authorities, and
# this name instead of the address). Just `url` itself when its host is
# already an address (the tests' "ws://127.0.0.1:…") or doesn't resolve.
func _targets(deadline: float) -> Array:
	# `parse_url`-like split: "wss://", host, ":20301…" (the rest).
	var scheme := url.get_slice("://", 0) + "://"
	var rest := url.get_slice("://", 1)
	var host := rest.get_slice(":", 0).get_slice("/", 0)
	var tail := rest.substr(host.length())
	if host.is_valid_ip_address():
		return [[url, null]]
	# Asked in the background (`IP`, Godot's DNS resolver), so the game
	# keeps drawing meanwhile: IPv6 and IPv4 apart, because asked for "any",
	# Android may leave the IPv6 addresses out.
	var ipv6 := await _resolve(host, IP.TYPE_IPV6, deadline)
	var ipv4 := await _resolve(host, IP.TYPE_IPV4, deadline)
	var targets: Array = []
	for address: String in ipv6 + ipv4:
		var shown := "[%s]" % address if address.contains(":") else address
		targets.append([scheme + shown + tail, TLSOptions.client(null, host)])
	return targets if not targets.is_empty() else [[url, null]]


# `host`'s addresses of one family (`type`: IP.TYPE_IPV6 or IP.TYPE_IPV4),
# in DNS order; none if the lookup fails or `deadline` passes.
func _resolve(host: String, type: IP.Type, deadline: float) -> Array:
	var query := IP.resolve_hostname_queue_item(host, type)
	while (
		IP.get_resolve_item_status(query) == IP.RESOLVER_STATUS_WAITING
		and Time.get_ticks_msec() < deadline
	):
		await get_tree().process_frame
	var addresses: Array = []
	if IP.get_resolve_item_status(query) == IP.RESOLVER_STATUS_DONE:
		addresses = IP.get_resolve_item_addresses(query)
	IP.erase_resolve_item(query)
	return addresses


# Sends `{type, id, ...fields}` and returns the server's answer with the
# same id, or `{"error": "unreachable"}` if the socket closes or too long passes.
# Connects (again) first if needed, returning why if that fails.
func request(type: String, fields := {}) -> Dictionary:
	# "hello" is what `connect_as` itself sends. `_opening`: don't get ahead
	# of the hello of a connection still being made.
	if type != "hello" and (not is_online() or _opening):
		var error := await connect_as()
		if error != "":
			return {"error": error}
	if not is_online():
		return {"error": "unreachable"}
	# The socket this request goes on: a later one won't bring its answer.
	var socket := _socket
	var id := _next_id
	_next_id += 1
	var message := fields.duplicate()
	message["type"] = type
	message["id"] = id
	_socket.send_text(JSON.stringify(message))
	var deadline := Time.get_ticks_msec() + timeout_seconds * 1000.0
	while not _replies.has(id):
		if socket != _socket or not is_online():
			return {"error": "unreachable"}
		if Time.get_ticks_msec() > deadline:
			# A silent connection is taken for dead (a phone that slept can
			# look connected for minutes): the next request makes a new one.
			_drop()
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
		if (
			json.parse(_socket.get_packet().get_string_from_utf8()) != OK
			or not json.data is Dictionary
		):
			continue
		var message: Dictionary = json.data
		if message.has("id"):
			# JSON numbers come back as floats: 1.0 -> 1 to match the key.
			_replies[int(message["id"])] = message
		elif message.get("type") == "game_updated":
			game_updated.emit(str(message.get("game")))
	# `_socket` may be null by now: a `game_updated` listener can drop it.
	if _welcomed and not is_online():
		_drop()


# Closes and forgets the socket.
func _drop() -> void:
	_socket.close()
	_socket = null
	if _welcomed:
		_welcomed = false
		# `call_deferred` runs it at the end of this frame: after the caller
		# of the timed-out `request` has dealt with its answer.
		disconnected.emit.call_deferred()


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
