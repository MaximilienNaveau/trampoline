# The saved games' backup (scripts/backup.gd) between two devices of one
# account and a real server on this machine, runnable via:
#   godot4 --headless --path . --script tests/test_backup.gd
extends SceneTree

const _DIR := "user://test_backup/"
const _ServerNode := preload("res://scripts/server/server.gd")

var _failures := 0
var _dictionary := FrenchDictionary.new()
var _server_node: Node
var _logic: GameServer
var _port := 47491


func _check(condition: bool, message: String) -> void:
	if condition:
		print("PASS: ", message)
	else:
		print("FAIL: ", message)
		_failures += 1


func _initialize() -> void:
	await process_frame
	_remove_dir(_DIR)
	_logic = GameServer.new(_DIR + "server", _dictionary)
	_server_node = _ServerNode.new()
	while not _server_node.listen(_port, _logic):
		_port += 1
	process_frame.connect(func() -> void: _server_node._process(0.01))

	_test_rewriting_the_same_game()
	_test_server_limits()
	await _test_two_devices()

	_server_node.free()
	_remove_dir(_DIR)
	if _failures == 0:
		print("\nAll checks passed.")
	else:
		print("\n", _failures, " check(s) failed.")
	quit(1 if _failures > 0 else 0)


func _remove_dir(path: String) -> void:
	if not DirAccess.dir_exists_absolute(path):
		return
	for dir in DirAccess.get_directories_at(path):
		_remove_dir(path.path_join(dir))
	for file in DirAccess.get_files_at(path):
		DirAccess.remove_absolute(path.path_join(file))
	DirAccess.remove_absolute(path)


# A device with its own files, at the start menu.
func _device(name: String) -> Backup:
	var client := OnlineClient.new()
	client.url = "ws://127.0.0.1:%d" % _port
	client.settings_path = _DIR + name + "_online.json"
	root.add_child(client)
	var backup := Backup.new()
	backup.client = client
	backup.at_menu = true
	backup.dir = _DIR + name + "/"
	backup.solved_path = _DIR + name + "_solved.json"
	backup.state_path = _DIR + name + "_backup.json"
	DirAccess.make_dir_recursive_absolute(backup.dir)
	root.add_child(backup)
	return backup


# Saves a game whose only player is called `player` as `id` on `device`.
func _play(device: Backup, id: String, player: String) -> void:
	var session := GameSession.new(1, _dictionary)
	session.player_names = [player]
	SaveGame.save(session, device.dir + id + ".json")


# The players of the games on `device`, sorted: which games it has.
func _games(device: Backup) -> Array:
	var names := SaveGame.saved_games(device.dir).map(
		func(game: Dictionary) -> String: return game["names"][0]
	)
	names.sort()
	return names


func _test_rewriting_the_same_game() -> void:
	var path := _DIR + "same.json"
	SaveGame.save(GameSession.new(3, _dictionary), path)
	# Backdated, to see whether it's written again.
	var data = JSON.parse_string(FileAccess.get_file_as_string(path))
	data["saved_at"] = 1000
	SaveGame.write_text(JSON.stringify(data), path)
	_check(SaveGame.summary(path)["time"] == 1000, "a save says when it was played")
	var session := SaveGame.load(path, _dictionary)
	SaveGame.save(session, path)
	_check(SaveGame.summary(path)["time"] == 1000, "opened and saved unchanged: not written again")
	session.play_time = 5.0
	SaveGame.save(session, path)
	_check(SaveGame.summary(path)["time"] > 1000, "...changed: written, with the time")


func _test_server_limits() -> void:
	var client := {}
	var hello := {"type": "hello", "id": 1, "protocol": 1, "key": "cd".repeat(32), "name": "Limits"}
	_logic.handle(client, hello)
	var put := {"type": "put_save", "id": 2, "save": "a", "text": "x", "was": ""}
	for bad in ["../x", "a/b", "", 5, null, "x".repeat(41)]:
		put["save"] = bad
		_check(_logic.handle(client, put)[0]["msg"].get("error") == "bad_request", "refused id: %s" % str(bad))
	put["save"] = "a"
	put["text"] = "x".repeat(Backups.MAX_LENGTH + 1)
	_check(_logic.handle(client, put)[0]["msg"].get("error") == "bad_request", "too long a game: refused")
	var solved := {"type": "list_saves", "id": 3, "solved": [2.0, 2.0, -1.0, 1.5, 1e9, "x", null]}
	_check(_logic.handle(client, solved)[0]["msg"]["solved"] == [2.0], "only real crossword numbers are kept")
	for i in range(Backups.MAX_SAVES):
		_logic.backups.put("Limits", "g%d" % i, "x", "")
	_check(_logic.backups.put("Limits", "more", "x", "") == "too_many_saves", "100 games, no more")
	_check(_logic.backups.put("Limits", "g0", "y", "x".sha256_text()) == "", "...those there can still change")
	_check(_logic.backups.put("Limits", "g0", "z", "x".sha256_text()) == "save_changed", "an outdated device changes nothing")
	# A long game: 4 players, a full board, long names.
	var session := GameSession.new(4, _dictionary)
	session.player_names = ["é".repeat(40), "é".repeat(40), "é".repeat(40), "é".repeat(40)]
	var length := JSON.stringify(SaveGame.to_data(session)).length()
	_check(length < Backups.MAX_LENGTH / 2.0, "a big game is far from too long (%d)" % length)


func _test_two_devices() -> void:
	var phone := _device("phone")
	var laptop := _device("laptop")
	_play(phone, "one", "One")
	await phone.sync()
	_check(phone.status().begins_with("Pour sauvegarder"), "no name on the server: nothing sent, and it says so")
	await phone.client.connect_as("Zoé")
	await laptop.client.use_code((await phone.client.request("create_code"))["code"])

	SaveGame.mark_crossword_solved(3, phone.solved_path)
	SaveGame.mark_crossword_solved(5, laptop.solved_path)
	await phone.sync()
	_check(phone.error == "" and not phone._has_changes(), "the phone's game is sent")
	await laptop.sync()
	_check(_games(laptop) == ["One"], "...and arrives on the laptop")
	_check(SaveGame.load(laptop.dir + "one.json", _dictionary) != null, "...where it opens")
	await phone.sync()
	for device in [phone, laptop]:
		var solved := SaveGame.solved_crosswords(device.solved_path)
		solved.sort()
		_check(solved == [3, 5], "both have the crosswords solved on either")

	_play(laptop, "one", "One more turn")
	await laptop.sync()
	phone.at_menu = false
	await phone.sync()
	_check(_games(phone) == ["One"], "during a game on the phone, its files aren't touched")
	phone.at_menu = true
	await phone.sync()
	_check(_games(phone) == ["One more turn"], "...back at the menu, it has the laptop's turn")

	# Played on both without either seeing the other.
	_play(phone, "one", "Phone's")
	_play(laptop, "one", "Laptop's")
	await phone.sync()
	await laptop.sync()
	await phone.sync()
	_check(_games(laptop) == ["Laptop's", "Phone's"], "played on both: the laptop keeps both")
	_check(_games(phone) == ["Laptop's", "Phone's"], "...and so does the phone")

	# Finished or deleted.
	DirAccess.remove_absolute(phone.dir + "one.json")
	_check(phone._has_changes(), "a deleted game is a change to send")
	await phone.sync()
	await laptop.sync()
	_check(_games(laptop) == ["Laptop's"], "deleted on the phone: gone from the laptop")
	var other := (laptop._ids_here())[0]
	DirAccess.remove_absolute(phone.dir + other + ".json")
	await phone.sync()
	_play(laptop, other, "Still playing")
	await laptop.sync()
	await phone.sync()
	_check(_games(phone) == ["Still playing"], "deleted on one, played on the other: kept")

	# A file cut short isn't sent over the good one.
	SaveGame.write_text("{\"turns\": ", laptop.dir + other + ".json")
	await laptop.sync()
	await phone.sync()
	_check(_games(phone) == ["Still playing"], "an unreadable file isn't sent")
	DirAccess.remove_absolute(laptop.dir + other + ".json")
	await laptop.sync()
	await phone.sync()
	_check(_games(phone).is_empty(), "...once deleted, that is")

	# The server lost everything: the devices keep theirs and send it again.
	_play(phone, "two", "Two")
	await phone.sync()
	await laptop.sync()
	_remove_dir(_DIR + "server/backups")
	_logic.backups = Backups.new(_DIR + "server/backups")
	await laptop.sync()
	await phone.sync()
	_check(_games(phone) == ["Two"] and _games(laptop) == ["Two"], "the server lost its files: no device loses a game")
	_check(_logic.backups.list("Zoé").size() == 1, "...and the server has it again")

	# A lost phone: a new device gets everything back.
	var new_phone := _device("new_phone")
	await new_phone.client.use_code(_logic.accounts.create_code("Zoé", Time.get_unix_time_from_system(), 60))
	await new_phone.sync()
	_check(_games(new_phone) == ["Two"], "a new phone gets the games back")

	# No server: says so, loses nothing.
	new_phone.client._drop()
	new_phone.client.url = "ws://127.0.0.1:1"
	new_phone.client.timeout_seconds = 0.5
	await new_phone.sync()
	_check(new_phone.error == "unreachable" and _games(new_phone) == ["Two"], "no server: said, nothing lost")
