# The online server program: the root of scenes/server.tscn, run without a
# window (see doc/SERVER.md):
#
#   godot4 --headless --path . res://scenes/server.tscn -- serve [--port 47300] [--data DIR]
#   godot4 --headless --path . res://scenes/server.tscn -- revoke NAME [--data DIR]
#   godot4 --headless --path . res://scenes/server.tscn -- list [--data DIR]
#   godot4 --headless --path . res://scenes/server.tscn -- code NAME [--data DIR]
#   godot4 --headless --path . res://scenes/server.tscn -- unrevoke NAME [--data DIR]
#   godot4 --headless --path . res://scenes/server.tscn -- delete NAME [--data DIR]
#
# Everything after `--` is for this script (Godot keeps the rest). Only the
# networking is here: each message is handed to GameServer (see
# game_server.gd), which decides what to answer.
#
# It listens on 127.0.0.1 only: on the NAS, DSM's reverse proxy takes the
# connections from the Internet, with the TLS certificate, and passes them
# on (see the design's "Hosting").
extends Node

const DEFAULT_PORT := 47300
const DEFAULT_DATA := "user://server"
# How often finished games are cleaned up (see GameServer.prune).
const PRUNE_EVERY_SECONDS := 3600.0
# Connections open at once, at most: more are turned away at once.
const MAX_CONNECTIONS := 200

var _server: GameServer
# Godot's plain TCP listener; each connection is then upgraded to a
# WebSocket by a WebSocketPeer.
var _tcp := TCPServer.new()
# One entry per open connection: `{"peer": WebSocketPeer, "client": {…}}`,
# "client" being GameServer's per-connection state (who it is, once
# they've said hello).
var _connections: Array[Dictionary] = []
var _since_prune := 0.0


# Godot calls `_ready` once the node is in the scene tree, i.e. at start-up
# here. Runs the command given on the command line.
func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	var data := _option(args, "--data", DEFAULT_DATA)
	var command: String = args[0] if not args.is_empty() else ""
	match command:
		"serve":
			var port := int(_option(args, "--port", str(DEFAULT_PORT)))
			# Without a window, Godot's main loop would run flat out and
			# keep a core busy for nothing: 20 frames a second answer fast
			# enough for a turn-based game.
			Engine.max_fps = 20
			# The word list, loaded once for every game.
			_server = GameServer.new(data, FrenchDictionary.new())
			if not listen(port):
				get_tree().quit(1)
		"revoke", "unrevoke", "delete":
			var name: String = args[1] if args.size() > 1 else ""
			var accounts := Accounts.new(data.path_join("accounts.json"))
			var done := (
				accounts.delete(name)
				if command == "delete"
				else accounts.revoke(name, command == "revoke")
			)
			if done:
				accounts.tell_server()
			else:
				printerr("no such account: " + name)
			get_tree().quit(0 if done else 1)
		"code":
			# For a player who lost their only device: what they type in
			# "J'ai déjà un compte" on the new one. nas/ui/accounts.cgi reads
			# this line.
			var name: String = args[1] if args.size() > 1 else ""
			var accounts := Accounts.new(data.path_join("accounts.json"))
			var now := Time.get_unix_time_from_system()
			var code := accounts.create_code(name, now, Accounts.OPERATOR_CODE_SECONDS)
			if code != "":
				accounts.tell_server()
				print("code: " + code)
			else:
				printerr("no such account: " + name)
			get_tree().quit(0 if code != "" else 1)
		"list":
			for name in Accounts.new(data.path_join("accounts.json")).names():
				print(name)
			get_tree().quit()
		_:
			printerr("usage: -- serve [--port N] [--data DIR] | revoke NAME | unrevoke NAME | delete NAME | code NAME | list")
			get_tree().quit(1)


# Starts serving `server_logic` (a GameServer already made, for tests) or
# the one `_ready` made. Returns false if the port can't be listened on.
func listen(port: int, server_logic: GameServer = null) -> bool:
	if server_logic != null:
		_server = server_logic
	if _tcp.listen(port, "127.0.0.1") != OK:
		printerr("can't listen on port %d" % port)
		return false
	print("listening on 127.0.0.1:%d" % port)
	return true


# Godot calls `_process` every frame (here: in a loop, as fast as the
# headless main loop runs). Takes new connections, reads and answers
# messages, drops closed connections.
func _process(delta: float) -> void:
	if _server == null:
		return
	while _tcp.is_connection_available():
		var stream := _tcp.take_connection()
		if _connections.size() >= MAX_CONNECTIONS:
			stream.disconnect_from_host()
			continue
		var peer := WebSocketPeer.new()
		# Turns the raw TCP connection into a WebSocket (the handshake
		# happens over the next polls).
		peer.accept_stream(stream)
		_connections.append({"peer": peer, "client": {}})
	for connection in _connections.duplicate():
		var peer: WebSocketPeer = connection["peer"]
		peer.poll()
		if peer.get_ready_state() == WebSocketPeer.STATE_CLOSED:
			_server.disconnected(connection["client"])
			_connections.erase(connection)
			continue
		# Closed only once its last answer is out: closing at once would
		# drop the answer saying why.
		if connection.get("closing", false):
			if peer.get_current_outbound_buffered_amount() == 0:
				peer.close()
			continue
		while peer.get_available_packet_count() > 0:
			var text := peer.get_packet().get_string_from_utf8()
			_send_all(connection, _server.handle(connection["client"], _parse(text)))
	_since_prune += delta
	if _since_prune >= PRUNE_EVERY_SECONDS:
		_since_prune = 0.0
		_server.prune()


# Sends what GameServer returned (see GameServer.handle): to this
# connection, or to every other open connection of a player.
func _send_all(connection: Dictionary, outputs: Array[Dictionary]) -> void:
	for output in outputs:
		var text := JSON.stringify(output["msg"])
		if output.has("to_user"):
			for other in _connections:
				# `is_same`: this very connection (`==` would compare the
				# contents of the two Dictionaries).
				if is_same(other, connection):
					continue
				if other["client"].get("name") == output["to_user"]:
					other["peer"].send_text(text)
		else:
			connection["peer"].send_text(text)
			if output.get("close", false):
				connection["closing"] = true


# `text` read as JSON, or null if it isn't (GameServer then refuses it).
# `JSON.parse_string` would also write an error to the log each time: any
# client could fill the log with it.
static func _parse(text: String) -> Variant:
	var json := JSON.new()
	return json.data if json.parse(text) == OK else null


# The value after `name` in `args` ("--port 47300"), or `default`.
static func _option(args: PackedStringArray, name: String, default: String) -> String:
	var at := args.find(name)
	return args[at + 1] if at >= 0 and at + 1 < args.size() else default
