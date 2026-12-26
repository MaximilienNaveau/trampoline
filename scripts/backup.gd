# Keeps the games saved on this device (see save_game.gd) and the solved
# crosswords the same as on the online server, for a player who has a name
# there: a lost phone loses no game, and a game started on one device goes
# on on another. No display here: start_card.gd shows `status`.
#
# Three versions of each game are compared: the file here, the server's,
# and the one they last agreed on (noted in `state_path`). Whoever still
# has the last agreed one hasn't touched the game, so takes the other's. If
# both have changed, both are kept.
class_name Backup
extends Node

# The files here may have changed: games came in or went away.
signal synced

# How often the games being played are looked at, to send what changed.
const CHECK_SECONDS := 30.0

# What the server accepts as a game's id (the same as Backups._id_pattern,
# left out of the game's exports): also keeps downloads inside `dir`.
static var _id_pattern := RegEx.create_from_string("^[0-9A-Za-z_-]{1,40}$")

# Set by start_card.gd.
var client: OnlineClient
# Whether the start menu is showing. During a game, changes here are sent,
# but no file is touched: the one being played could be among them.
var at_menu := false
# "" once everything is on the server, else the last error's code.
var error := ""

# Variables rather than constants so tests can point them elsewhere.
var dir := SaveGame.SAVES_DIR
var solved_path := SaveGame.SOLVED_PATH
var state_path := "user://backup.json"

var _syncing := false
# Asked to sync while syncing: once more after.
var _again := false
# Game id -> the hash last agreed on with the server, for `_account`.
var _agreed := {}
var _account := ""


func _ready() -> void:
	# A Timer is a node that emits `timeout`, here again and again.
	var timer := Timer.new()
	timer.wait_time = CHECK_SECONDS
	timer.autostart = true
	timer.timeout.connect(
		func() -> void:
			if _has_changes():
				sync()
	)
	add_child(timer)


# One line for the player: whether the games are safe.
func status() -> String:
	if client.saved_name() == "":
		return "Pour sauvegarder tes parties en ligne, choisis un nom dans « Jouer en ligne »."
	if _syncing:
		return "Sauvegarde en ligne…"
	if error != "":
		return "Pas tout sauvegardé en ligne. " + OnlineMenu.error_text(error)
	return "Parties sauvegardées en ligne."


# Makes this device and the server the same. Does nothing for a player
# without a name on the server. A coroutine.
func sync() -> void:
	if client == null or client.saved_name() == "":
		return
	if _syncing:
		_again = true
		return
	_syncing = true
	_again = true
	while _again:
		_again = false
		error = await _sync_all()
	_syncing = false
	synced.emit()


# One pass over every game. Returns "" or the last error.
func _sync_all() -> String:
	var solved := SaveGame.solved_crosswords(solved_path)
	var listed := await client.request("list_saves", {"solved": solved})
	if listed.has("error"):
		return listed["error"]
	for index in listed["solved"]:
		SaveGame.mark_crossword_solved(int(index), solved_path)
	_load_agreed()
	var there: Dictionary = listed["saves"]
	# Every game known here or there, once each: the keys of a Dictionary.
	var ids := there.duplicate()
	for id in _ids_here() + _agreed.keys():
		ids[id] = true
	var failed := ""
	for id: String in ids:
		if _id_pattern.search(id) == null:
			continue
		var refused := await _sync_one(id, there.get(id, ""), there.has(id))
		if refused != "":
			failed = refused
		if refused == "unreachable":
			break
	_save_agreed()
	return failed


# Makes game `id` the same here and on the server, whose version has the
# hash `there` ("" for none; `listed`: whether the server knows the game
# at all, maybe as deleted). Returns "" or the server's error code.
func _sync_one(id: String, there: String, listed: bool) -> String:
	var text := _text_here(id)
	var here := _hash(text)
	var agreed: String = _agreed.get(id, "")
	if here == there:
		_agree(id, here)
		return ""
	# Never heard of by the server, though agreed on once: it lost its
	# files, or has forgotten an old deletion. Sent again rather than lost.
	if not listed:
		agreed = ""
	# Changed here only; or deleted on one side and played on the other,
	# where the played one wins.
	if there == agreed or there == "" and here != agreed:
		return await _send(id, text, there)
	return await _fetch(id, here, there, agreed) if at_menu else ""


# Sends game `id` as it is here (`text`, "" if deleted) in place of the
# server's version, whose hash is `there`. Returns "" or the error code.
func _send(id: String, text: String, there: String) -> String:
	# Not a readable game: the server's version is better.
	if text != "" and SaveGame.summary(_path(id)).is_empty():
		return ""
	var sent := await client.request("put_save", {"save": id, "text": text, "was": there})
	if not sent.has("error"):
		_agree(id, _hash(text))
	# "save_changed": by another device meanwhile, seen at the next sync.
	return "" if sent.get("error") == "save_changed" else sent.get("error", "")


# Puts the server's version of game `id`, whose hash is `there` ("": it was
# deleted), in place of the file here, whose hash was `here`. Should that
# one have changed since the version last `agreed` on, it is kept, as a
# game of its own. Returns "" or the error code.
func _fetch(id: String, here: String, there: String, agreed: String) -> String:
	var incoming := ""
	if there != "":
		var got := await client.request("get_save", {"save": id})
		if got.has("error"):
			return "" if got["error"] == "save_changed" else got["error"]
		incoming = got["text"]
	# Changed there or here, or a game opened, while waiting for the
	# answer: left for the next sync.
	if _hash(incoming) != there or not at_menu or _hash(_text_here(id)) != here:
		return ""
	var done := true
	if here != "" and here != agreed:
		# `_again`: one more pass sends the copy.
		done = DirAccess.rename_absolute(_path(id), SaveGame.new_save_path(dir)) == OK
		_again = true
	if done and incoming != "":
		done = SaveGame.write_text(incoming, _path(id))
	elif done:
		DirAccess.remove_absolute(_path(id))
	if done:
		_agree(id, there)
	return ""


# Whether a game here isn't as last agreed on with the server.
func _has_changes() -> bool:
	if client == null or client.saved_name() == "":
		return false
	_load_agreed()
	var ids := _ids_here()
	return (
		ids.size() != _agreed.size()
		or ids.any(func(id: String) -> bool: return _hash(_text_here(id)) != _agreed.get(id))
	)


# The games in `dir`, by id: their file names without ".json".
func _ids_here() -> Array[String]:
	var ids: Array[String] = []
	if DirAccess.dir_exists_absolute(dir):
		for file in DirAccess.get_files_at(dir):
			if file.ends_with(".json"):
				ids.append(file.get_basename())
	return ids


func _path(id: String) -> String:
	return dir + id + ".json"


# What game `id`'s file holds, "" if there's none.
func _text_here(id: String) -> String:
	return FileAccess.get_file_as_string(_path(id)) if FileAccess.file_exists(_path(id)) else ""


# A text's fingerprint, the server's too; "" for no text.
static func _hash(text: String) -> String:
	return "" if text == "" else text.sha256_text()


# Notes that here and there, game `id` is the one with this `save_hash`.
func _agree(id: String, save_hash: String) -> void:
	if save_hash == "":
		_agreed.erase(id)
	else:
		_agreed[id] = save_hash


# Reads what was last agreed on; nothing, if that was with another account.
func _load_agreed() -> void:
	if _account == client.saved_name():
		return
	_account = client.saved_name()
	_agreed = {}
	if FileAccess.file_exists(state_path):
		var data = JSON.parse_string(FileAccess.get_file_as_string(state_path))
		if data is Dictionary and data.get("account") == _account:
			_agreed = data.get("agreed", {})


func _save_agreed() -> void:
	SaveGame.write_text(JSON.stringify({"account": _account, "agreed": _agreed}), state_path)
