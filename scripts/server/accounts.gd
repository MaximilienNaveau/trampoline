# The online server's accounts and who's friends with whom (see the
# design's "Identity" and "Friends",
# doc/specs/2026-12-21-online-multiplayer-design.md).
#
# An account is a name its player chose and the SHA-256 hash of a random
# key their device made: the key itself is never stored, so reading the
# file doesn't let anyone in. Names are unique whatever their case: each
# account is kept under its lower-cased name.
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

# What a name may be: 2 to 20 letters (accents and other alphabets
# included: `\p{L}`), digits (`\p{N}`), spaces or dashes, starting and
# ending with a letter or digit.
static var _name_pattern := RegEx.create_from_string("^[\\p{L}\\p{N}][\\p{L}\\p{N} -]{0,18}[\\p{L}\\p{N}]$")
# What a device key is: 32 random bytes in hexadecimal.
static var _key_pattern := RegEx.create_from_string("^[0-9a-f]{64}$")

var _path: String
# Lower-cased name -> {"name", "key_hash", "friends": [lower-cased names],
# "blocked": [lower-cased names], "revoked", "created_at", "day",
# "adds", "invites"} ("day" is the date "adds" and "invites" count for).
var _accounts: Dictionary = {}
# Key hash -> lower-cased name, to find an account from its key.
var _by_key: Dictionary = {}
# {"day", "count"}: accounts created that day.
var _new_today: Dictionary = {"day": "", "count": 0}


# Reads the accounts from `path` (none if the file doesn't exist yet).
func _init(path: String) -> void:
	_path = path
	var data = JSON.parse_string(FileAccess.get_file_as_string(path)) if FileAccess.file_exists(path) else null
	if data is Dictionary:
		_accounts = data.get("accounts", {})
		_new_today = data.get("new_today", _new_today)
	for key in _accounts:
		_by_key[_accounts[key]["key_hash"]] = key


# The name of the account whose device key is `key`, or "" if none.
func name_for_key(key: String) -> String:
	var key_hash := key.sha256_text()
	return _accounts[_by_key[key_hash]]["name"] if _by_key.has(key_hash) else ""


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
# stays taken). Returns false if there's no such account.
func revoke(name: String) -> bool:
	if not _accounts.has(name.to_lower()):
		return false
	_accounts[name.to_lower()]["revoked"] = true
	_save()
	return true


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
	file.store_string(JSON.stringify({"accounts": _accounts, "new_today": _new_today}))
	file.close()
	DirAccess.rename_absolute(_path + ".tmp", _path)
