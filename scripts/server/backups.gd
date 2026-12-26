# The players' saved games, sent by their devices (see scripts/backup.gd) so
# that another device of the same account can carry on with them. Each
# account has one JSON file, read and written for each request.
#
# The server never looks inside a saved game: it keeps the text as it is,
# with its hash, which tells the devices whether theirs is the same.
class_name Backups
extends RefCounted

# Games kept per account, and how long one may be (a real one is about
# 2 kB): together, at most 800 kB per account.
const MAX_SAVES := 100
const MAX_LENGTH := 8192
# Deleted games remembered per account, the oldest forgotten first: a
# device that still has a forgotten one would send it again.
const MAX_DELETED := 200
# More than there are crosswords: bounds what a changed app can store.
const MAX_CROSSWORDS := 100

# What a game may be called: its file name on the devices, without ".json"
# (see SaveGame.new_save_path).
static var _id_pattern := RegEx.create_from_string("^[0-9A-Za-z_-]{1,40}$")

var _dir: String


# The backups kept in the folder `dir` (created if needed).
func _init(dir: String) -> void:
	_dir = dir
	DirAccess.make_dir_recursive_absolute(dir)


# `name`'s games: id -> hash, "" for a deleted one.
func list(name: String) -> Dictionary:
	var saves: Dictionary = _read(name)["saves"]
	var hashes := {}
	for id in saves:
		hashes[id] = saves[id]["hash"]
	return hashes


# The text of `name`'s game `id`, or "" if there's none.
func text(name: String, id: String) -> String:
	return _read(name)["saves"].get(id, {}).get("text", "")


# Keeps `new_text` as `name`'s game `id`; "" deletes it. `was` is the hash the
# device believes the server has ("" for none): should another device have
# changed the game since, nothing is done. Returns "" once done, or why
# not: "save_changed" or "too_many_saves". `id` must be a valid one
# (`is_valid_id`).
func put(name: String, id: String, new_text: String, was: String) -> String:
	var data := _read(name)
	var saves: Dictionary = data["saves"]
	var had: String = saves.get(id, {}).get("hash", "")
	if had != was:
		return "save_changed"
	var kept := saves.values().filter(func(save: Dictionary) -> bool: return save["hash"] != "")
	if had == "" and new_text != "" and kept.size() >= MAX_SAVES:
		return "too_many_saves"
	# Erased first, so that it goes back in last: a Dictionary keeps the
	# order its keys were added in (like Python's).
	saves.erase(id)
	saves[id] = {"hash": "" if new_text == "" else new_text.sha256_text(), "text": new_text}
	var deleted := saves.keys().filter(func(key: String) -> bool: return saves[key]["hash"] == "")
	for old in deleted.slice(0, maxi(0, deleted.size() - MAX_DELETED)):
		saves.erase(old)
	_write(name, data)
	return ""


# Adds `solved` (crossword indexes) to those `name` has solved, and
# returns them all.
func add_solved(name: String, solved: Array) -> Array:
	var data := _read(name)
	var before: int = data["solved"].size()
	for index in solved:
		# JSON numbers are floats, here and in the file.
		var valid: bool = index is float and index >= 0 and index < MAX_CROSSWORDS and index == floorf(index)
		if valid and not data["solved"].has(index):
			data["solved"].append(index)
	if data["solved"].size() > before:
		_write(name, data)
	return data["solved"]


# Deletes everything kept for `name`.
func delete_all(name: String) -> void:
	if FileAccess.file_exists(_path(name)):
		DirAccess.remove_absolute(_path(name))


# Whether `id` is one `put` accepts: no "/" or "..", among others.
static func is_valid_id(id: Variant) -> bool:
	return id is String and _id_pattern.search(id) != null


# `name`'s file: `{"saves": {id: {"hash", "text"}}, "solved": [indexes]}`.
# A name only has letters, digits, spaces and dashes (see accounts.gd).
func _path(name: String) -> String:
	return _dir.path_join(name.to_lower() + ".json")


func _read(name: String) -> Dictionary:
	if FileAccess.file_exists(_path(name)):
		var data = JSON.parse_string(FileAccess.get_file_as_string(_path(name)))
		if data is Dictionary:
			return data
	return {"saves": {}, "solved": []}


# To a temporary file first, then renamed over the old one, so a crash
# mid-write never leaves half a file.
func _write(name: String, data: Dictionary) -> void:
	var file := FileAccess.open(_path(name) + ".tmp", FileAccess.WRITE)
	if file == null:
		push_error("can't write " + _path(name))
		return
	# `false`: keys in their own order, not sorted (see `put`).
	file.store_string(JSON.stringify(data, "", false))
	file.close()
	DirAccess.rename_absolute(_path(name) + ".tmp", _path(name))
