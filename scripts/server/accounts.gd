# The online server's accounts and who's friends with whom (see the
# design's "Identity" and "Friends",
# doc/specs/2026-12-21-online-multiplayer-design.md).
#
# An account is a name its player chose and the SHA-256 hash of a random
# key their device made: the key itself is never stored, so reading the
# file doesn't let anyone in. Names are unique whatever their case: each
# account is kept under its lower-cased name.
#
# An account can have several devices, each with its own key. A new one is
# let in by a one-time code, asked for on a device already in, or by the
# operator for a player who lost their only one (server.gd's `code`).
#
# Friends: adding someone is one-way and silent; two players are mutual
# friends once each has the other in their list (playing a game together
# does both at once, see `befriend`). Only mutual friends see whether the
# other is online (game_server.gd).
#
# Everything is kept in one JSON file, rewritten on every change.
class_name Accounts
extends RefCounted

# Accounts created a day, all together: someone scripting thousands of
# accounts fills neither the disk nor the names.
const MAX_NEW_PER_DAY := 50
# Friends added a day per account: bounds guessing which names exist.
const MAX_ADDS_PER_DAY := 30
# Players invited into games a day per account.
const MAX_INVITES_PER_DAY := 30
# Devices an account may have: linking one more drops the oldest.
const MAX_DEVICES := 5
# How long a code works: 10 minutes when asked for on a device, a day when
# the operator has to send it to the player.
const DEVICE_CODE_SECONDS := 600.0
const OPERATOR_CODE_SECONDS := 24 * 3600.0
# A code's characters: 32 of them, without 0, O, 1 and I, easily mistaken.
# 10 characters make 32^10, about 10^15 codes: too many to guess in a day.
const _CODE_LETTERS := "23456789ABCDEFGHJKLMNPQRSTUVWXYZ"
const _CODE_LENGTH := 10

# What a name may be: 2 to 20 letters (accents and other alphabets
# included: `\p{L}`), digits (`\p{N}`), spaces or dashes, starting and
# ending with a letter or digit.
static var _name_pattern := RegEx.create_from_string("^[\\p{L}\\p{N}][\\p{L}\\p{N} -]{0,18}[\\p{L}\\p{N}]$")
# What a device key is: 32 random bytes in hexadecimal.
static var _key_pattern := RegEx.create_from_string("^[0-9a-f]{64}$")

var _path: String
# The file whose presence says that another program (the operator's
# commands) changed the accounts (see `tell_server`).
var _changed_path: String
# Lower-cased name -> {"name", "key_hash", "other_keys": [the hashes of the
# other devices' keys, oldest first; absent if none], "friends": [lower-cased names],
# "blocked": [lower-cased names], "revoked", "created_at", "day",
# "adds", "invites"} ("day" is the date "adds" and "invites" count for).
var _accounts: Dictionary = {}
# Key hash -> lower-cased name, to find an account from its key.
var _by_key: Dictionary = {}
# Lower-cased name -> {"hash", "until"}: the code that lets one more device
# into that account (its SHA-256), and when it stops working.
var _codes: Dictionary = {}
# Lower-cased names just deleted, whose games the server still has to deal
# with (see GameServer._forget_deleted).
var _deleted: Array = []
# {"day", "count"}: accounts created that day.
var _new_today: Dictionary = {"day": "", "count": 0}


# Reads the accounts from `path` (none if the file doesn't exist yet).
func _init(path: String) -> void:
	_path = path
	_changed_path = path + ".changed"
	_load()


# Reads everything from `_path`, forgetting what was in memory.
func _load() -> void:
	var data = null
	if FileAccess.file_exists(_path):
		data = JSON.parse_string(FileAccess.get_file_as_string(_path))
	if data is Dictionary:
		_accounts = data.get("accounts", {})
		_new_today = data.get("new_today", _new_today)
		_codes = data.get("codes", {})
		_deleted = data.get("deleted", [])
	_by_key.clear()
	for key in _accounts:
		for key_hash in _key_hashes(_accounts[key]):
			_by_key[key_hash] = key


# Tells a running server that this program just changed the accounts: it
# keeps its own copy in memory, and would write it back over the change.
func tell_server() -> void:
	# Opening a file for writing creates it; it is closed when `file` goes
	# out of scope (like a C++ std::ofstream).
	var file := FileAccess.open(_changed_path, FileAccess.WRITE)
	if file == null:
		push_error("can't write " + _changed_path)


# Reads the accounts again if another program changed them (see
# `tell_server`). The server calls this before each message.
func reload_if_changed() -> void:
	if FileAccess.file_exists(_changed_path):
		# Removed first: a change made while reading is then read next time.
		DirAccess.remove_absolute(_changed_path)
		_load()


# The name of the account whose device key is `key`, or "" if none.
func name_for_key(key: String) -> String:
	var key_hash := key.sha256_text()
	return _accounts[_by_key[key_hash]]["name"] if _by_key.has(key_hash) else ""


# A new code letting one more device into `name`'s account, for `seconds`
# from `now`; it replaces the one before. "" if there's no such account.
func create_code(name: String, now: float, seconds: float) -> String:
	if not _accounts.has(name.to_lower()):
		return ""
	var code := ""
	# One random byte (0 to 255) per character; 256 is a multiple of 32, so
	# `%` favours none.
	for byte in Crypto.new().generate_random_bytes(_CODE_LENGTH):
		code += _CODE_LETTERS[byte % _CODE_LETTERS.length()]
	_codes[name.to_lower()] = {"hash": code.sha256_text(), "until": now + seconds}
	_save()
	return code.insert(5, "-")


# Links the device whose key is `key` to the account `code` is for, taking
# it off the account it had, if any. Returns false if the code is wrong,
# used or too old. `key` must already be checked (`is_valid_key`).
func use_code(code: String, key: String, now: float) -> bool:
	# However it was typed: any case, with or without the dash.
	var code_hash := code.to_upper().replace("-", "").replace(" ", "").sha256_text()
	for name in _codes:
		if _codes[name]["hash"] == code_hash and now <= _codes[name]["until"]:
			_codes.erase(name)
			_link(key.sha256_text(), name)
			_save()
			return true
	return false


# Leaves `me`'s account only the device whose key hash is `key_hash`: the
# others are shut out, and a code not used yet stops working.
func unlink_others(me: String, key_hash: String) -> void:
	_set_keys(me.to_lower(), [key_hash])
	_codes.erase(me.to_lower())
	_save()


# Whether the device whose key hash is `key_hash` is one of `me`'s.
func has_device(me: String, key_hash: String) -> bool:
	return _by_key.get(key_hash) == me.to_lower()


# A new account named `name` for the device key `key`, created at `now`
# (seconds since 1970). Returns "" once created, or why not: "bad_name",
# "name_taken" or "too_many_accounts". `key` must already be checked
# (`is_valid_key`).
func create(key: String, name: String, now: float) -> String:
	if not is_valid_name(name):
		return "bad_name"
	if _accounts.has(name.to_lower()):
		return "name_taken"
	var today := _day(now)
	if _new_today["day"] != today:
		_new_today = {"day": today, "count": 0}
	if _new_today["count"] >= MAX_NEW_PER_DAY:
		return "too_many_accounts"
	_new_today["count"] += 1
	_accounts[name.to_lower()] = {
		"name": name,
		"key_hash": key.sha256_text(),
		"friends": [],
		"blocked": [],
		"revoked": false,
		"created_at": now,
		"day": today,
		"adds": 0,
		"invites": 0,
	}
	_by_key[key.sha256_text()] = name.to_lower()
	_save()
	return ""


# The account's name as its player wrote it, for any case of it ("max"
# finds "Max"), or "" if there's no such account.
func find(name: String) -> String:
	return _accounts[name.to_lower()]["name"] if _accounts.has(name.to_lower()) else ""


# Whether `name`'s account was shut out by the operator (see `revoke`).
func is_revoked(name: String) -> bool:
	return _accounts.has(name.to_lower()) and _accounts[name.to_lower()]["revoked"]


# Shuts `name`'s account out (its key is refused from now on; the name
# stays taken), or lets it in again (`revoked` false). Returns false if
# there's no such account.
func revoke(name: String, revoked := true) -> bool:
	if not _accounts.has(name.to_lower()):
		return false
	_accounts[name.to_lower()]["revoked"] = revoked
	_save()
	return true


# Deletes `name`'s account, for good: anyone may take the name again.
# Returns false if there's no such account.
func delete(name: String) -> bool:
	var key := name.to_lower()
	if not _accounts.has(key):
		return false
	_set_keys(key, [])
	_accounts.erase(key)
	_codes.erase(key)
	for account in _accounts.values():
		account["friends"].erase(key)
		account["blocked"].erase(key)
	_deleted.append(key)
	_save()
	return true


# The lower-cased names deleted since `forget_deleted` was last called.
func deleted() -> Array:
	return _deleted


# The deleted names' games are dealt with.
func forget_deleted() -> void:
	_deleted = []
	_save()


# Every account's name, sorted, with " (revoked)" after the shut-out ones.
func names() -> Array[String]:
	var listed: Array[String] = []
	for account in _accounts.values():
		listed.append(account["name"] + (" (revoked)" if account["revoked"] else ""))
	listed.sort()
	return listed


# `me` adds `name` to their friends, at `now`. Returns "" once added (or
# if already there), or why not: "unknown_name" or "too_many_adds".
func add_friend(me: String, name: String, now: float) -> String:
	var friend := find(name)
	if friend == "" or friend == me:
		return "unknown_name"
	if not _count_today(me, "adds", MAX_ADDS_PER_DAY, now):
		return "too_many_adds"
	_add(me, friend)
	_save()
	return ""


# `me` removes `name` from their friends (they aren't told).
func remove_friend(me: String, name: String) -> void:
	_account(me)["friends"].erase(name.to_lower())
	_save()


# `me` blocks `name`: out of their friends, and unable to invite them
# (see `can_invite`) — or unblocks them (`blocked` false). Returns false
# if there's no such account.
func set_blocked(me: String, name: String, blocked: bool) -> bool:
	var other := find(name)
	if other == "":
		return false
	var account := _account(me)
	account["blocked"].erase(other.to_lower())
	if blocked:
		account["blocked"].append(other.to_lower())
		account["friends"].erase(other.to_lower())
	_save()
	return true


# `me`'s friends, each `{"name", "mutual"}` (mutual: they have `me` in
# their friends too), sorted by name.
func friends_of(me: String) -> Array[Dictionary]:
	var listed: Array[Dictionary] = []
	for key in _account(me)["friends"]:
		var other: Dictionary = _accounts[key]
		listed.append({"name": other["name"], "mutual": other["friends"].has(me.to_lower())})
	listed.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a["name"].naturalnocasecmp_to(b["name"]) < 0)
	return listed


# The display names `me` has blocked, sorted by name.
func blocked_by(me: String) -> Array[String]:
	var names: Array[String] = []
	for key in _account(me)["blocked"]:
		names.append(_accounts[key]["name"])
	names.sort_custom(func(a: String, b: String) -> bool: return a.naturalnocasecmp_to(b) < 0)
	return names


# Whether `me` may invite `name` into a game: `name` is in `me`'s friends,
# isn't shut out, and hasn't blocked `me`.
func can_invite(me: String, name: String) -> bool:
	var other := find(name)
	return (
		other != ""
		and _account(me)["friends"].has(other.to_lower())
		and not is_revoked(other)
		and not _account(other)["blocked"].has(me.to_lower())
	)


# Counts `count` more invitations sent by `me` today (at `now`). Returns
# false, counting nothing, if that would go over MAX_INVITES_PER_DAY.
func count_invites(me: String, count: int, now: float) -> bool:
	return _count_today(me, "invites", MAX_INVITES_PER_DAY, now, count)


# Makes `a` and `b` friends both ways (they've just played together),
# unless one has blocked the other.
func befriend(a: String, b: String) -> void:
	if _account(a)["blocked"].has(b.to_lower()) or _account(b)["blocked"].has(a.to_lower()):
		return
	_add(a, b)
	_add(b, a)
	_save()


# Whether `name` is one `create` accepts.
static func is_valid_name(name: String) -> bool:
	return _name_pattern.search(name) != null


# Whether `key` looks like a device key (64 lowercase hex characters).
static func is_valid_key(key: Variant) -> bool:
	return key is String and _key_pattern.search(key) != null


# The hashes of all of `account`'s device keys, oldest first. "key_hash" is
# "" when its only device went to another account (see `_link`).
static func _key_hashes(account: Dictionary) -> Array:
	var hashes: Array = [account["key_hash"]] + account.get("other_keys", [])
	return hashes.filter(func(key_hash: String) -> bool: return key_hash != "")


# Makes `hashes` the device keys of the account kept under `name`
# (lower-cased). The first stays in "key_hash", the only one that servers
# before 5.2.0-0003 read.
func _set_keys(name: String, hashes: Array) -> void:
	for old in _key_hashes(_accounts[name]):
		_by_key.erase(old)
	_accounts[name]["key_hash"] = "" if hashes.is_empty() else hashes[0]
	_accounts[name]["other_keys"] = hashes.slice(1)
	for key_hash in hashes:
		_by_key[key_hash] = name


# Makes the device whose key hash is `key_hash` the newest of the account
# kept under `name` (lower-cased), and of no other account.
func _link(key_hash: String, name: String) -> void:
	if _by_key.has(key_hash):
		var had: String = _by_key[key_hash]
		var kept := _key_hashes(_accounts[had])
		kept.erase(key_hash)
		_set_keys(had, kept)
	# `slice(-n)`: the last n, like Python's [-n:].
	_set_keys(name, (_key_hashes(_accounts[name]) + [key_hash]).slice(-MAX_DEVICES))


# Puts `b` in `a`'s friends, once.
func _add(a: String, b: String) -> void:
	var friends: Array = _account(a)["friends"]
	if not friends.has(b.to_lower()):
		friends.append(b.to_lower())


# Adds `count` to `me`'s counter `counter` for today, unless that would go
# over `limit`. The counters restart each day (UTC).
func _count_today(me: String, counter: String, limit: int, now: float, count := 1) -> bool:
	var account := _account(me)
	if account["day"] != _day(now):
		account["day"] = _day(now)
		account["adds"] = 0
		account["invites"] = 0
	if account[counter] + count > limit:
		return false
	account[counter] += count
	return true


# `name`'s account record.
func _account(name: String) -> Dictionary:
	return _accounts[name.to_lower()]


# `now` as a date, "2026-12-23" (UTC).
static func _day(now: float) -> String:
	return Time.get_date_string_from_unix_time(int(now))


# Writes everything to `_path`: to a temporary file first, then renamed
# over the old one, so a crash mid-write never leaves half a file.
func _save() -> void:
	DirAccess.make_dir_recursive_absolute(_path.get_base_dir())
	var file := FileAccess.open(_path + ".tmp", FileAccess.WRITE)
	if file == null:
		push_error("can't write " + _path)
		return
	file.store_string(JSON.stringify({"accounts": _accounts, "new_today": _new_today, "codes": _codes, "deleted": _deleted}))
	file.close()
	DirAccess.rename_absolute(_path + ".tmp", _path)
