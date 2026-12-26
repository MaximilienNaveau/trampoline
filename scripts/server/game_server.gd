# What the online server does with each message, without any networking:
# server.gd reads the messages off the WebSockets and hands them here, then
# sends what this returns. So the whole protocol can be tested without a
# socket (see tests/test_server.gd). The protocol and its reasons are in
# doc/specs/2026-12-21-online-multiplayer-design.md.
#
# Every request is a Dictionary with a "type" and an "id" the reply
# repeats. Replies are `{"id", …}` or, when refused, `{"id", "error": code}`.
# A game's players and invitees are also told when it changes
# (`game_updated`), so the one whose turn it is hears about it at once if
# their app is open.
#
# The games are kept in memory and each in its own file,
# `<data_dir>/games/<id>.json`: `{"online": {…}, "game": …}`, "game" being
# SaveGame.to_data's (null while the game is still waiting for players).
# Every message is handled to the end before the next one (Godot runs
# scripts on one thread), so two turns can't overlap.
class_name GameServer
extends RefCounted

# Changes with any change to the messages, the rules, the scoring or the
# word list: an app with another number is told to update (see the
# design's "Versions").
const PROTOCOL := 1
const MAX_PLAYERS := 4
# Games not finished a player may be in at once.
const MAX_OPEN_GAMES := 20
# More actions than any real turn needs: a turn sent with more is refused.
const MAX_ACTIONS := 500
# How long a finished game is kept: 30 days, in seconds.
const KEEP_FINISHED_SECONDS := 30 * 24 * 3600
# The requests about one of my games, as a player (see `handle`).
const _GAME_REQUESTS := ["start_game", "get_game", "submit_turn", "end_game"]

# The accounts and friends (see accounts.gd), in `<data_dir>/accounts.json`.
var accounts: Accounts
# The players' saved games (see backups.gd), in `<data_dir>/backups/`.
var backups: Backups
# The current time, in seconds since 1970. A `Callable` (a function kept in
# a variable, like a C++ std::function) so tests can stand in another clock.
var clock: Callable = Callable(Time, "get_unix_time_from_system")

var _games_dir: String
var _dictionary: FrenchDictionary
# Game id -> its stored record, `{"online": {…}, "game": …}`.
var _games: Dictionary = {}
# Name -> how many connections that player has open (none: not online).
var _online: Dictionary = {}


# The server keeping its files in `data_dir` (created if needed), checking
# words with `dictionary`. Reads back every game already there.
func _init(data_dir: String, dictionary: FrenchDictionary) -> void:
	accounts = Accounts.new(data_dir.path_join("accounts.json"))
	backups = Backups.new(data_dir.path_join("backups"))
	_dictionary = dictionary
	_games_dir = data_dir.path_join("games")
	DirAccess.make_dir_recursive_absolute(_games_dir)
	for file in DirAccess.get_files_at(_games_dir):
		if not file.ends_with(".json"):
			continue
		var record = JSON.parse_string(FileAccess.get_file_as_string(_games_dir.path_join(file)))
		if record is Dictionary and record.get("online") is Dictionary:
			_games[record["online"]["id"]] = record
	_forget_deleted()


# Handles `request`, from the connection whose state is `client` (an
# empty Dictionary at first; "hello" puts the player's name in it).
# Returns what to send: `{"to": "client", "msg"}` for this connection —
# with `"close": true` when it should be closed after — and `{"to_user":
# name, "msg"}` for every other open connection of that player.
func handle(client: Dictionary, request: Variant) -> Array[Dictionary]:
	if not request is Dictionary:
		return [_error(null, "bad_request")]
	# The operator may have shut someone out or made a code meanwhile.
	accounts.reload_if_changed()
	_forget_deleted()
	var id = request.get("id")
	var type = request.get("type")
	# Checked before any comparison: in Godot 4, comparing a String with,
	# say, a number is a script error, not just false.
	if not type is String:
		return [_error(id, "bad_request")]
	if type == "hello":
		return _hello(client, request)
	if type == "use_code":
		return [_use_code(id, request)]
	if not client.has("name"):
		return [_error(id, "not_hello")]
	var me: String = client["name"]
	# Checked on every message, not only at hello: a device or an account
	# may be shut out while connected.
	if not accounts.has_device(me, client["key_hash"]):
		return [_closing(_error(id, "unknown_key"))]
	if accounts.is_revoked(me):
		return [_closing(_error(id, "revoked"))]
	var name = request.get("name")
	match type:
		"list_saves", "get_save", "put_save":
			return [_backup(id, me, request)]
		"create_code":
			var code := accounts.create_code(me, clock.call(), Accounts.DEVICE_CODE_SECONDS)
			return [_reply(id, {"code": code})]
		"unlink_others":
			accounts.unlink_others(me, client["key_hash"])
			return [_reply(id, {})]
		"list_friends":
			return [_reply(id, {"friends": _list_friends(me), "blocked": accounts.blocked_by(me)})]
		"add_friend":
			if not name is String:
				return [_error(id, "bad_request")]
			return [_result(id, accounts.add_friend(me, name, clock.call()))]
		"remove_friend":
			if not name is String:
				return [_error(id, "bad_request")]
			accounts.remove_friend(me, name)
			return [_reply(id, {})]
		"block", "unblock":
			if not name is String:
				return [_error(id, "bad_request")]
			var found := accounts.set_blocked(me, name, type == "block")
			return [_result(id, "" if found else "unknown_name")]
		"list_games":
			return [_reply(id, {"games": _list_games(me)})]
		"create_game":
			return _create_game(id, me, request.get("players"))
		"accept_invitation", "decline_invitation":
			var invitation := _game_inviting(me, request.get("game"))
			if invitation.is_empty():
				return [_error(id, "unknown_game")]
			return _answer_invitation(id, me, invitation, type == "accept_invitation")
	# Every other request is about one of my games, as a player.
	var record := _my_game(me, request.get("game"))
	if record.is_empty():
		return [_error(id, "unknown_game" if type in _GAME_REQUESTS else "bad_request")]
	match type:
		"start_game":
			return _start_game(id, me, record)
		"get_game":
			return _get_game(id, me, record)
		"submit_turn":
			return _submit_turn(id, me, record, request)
		"end_game":
			return _end_game(id, record)
	return [_error(id, "bad_request")]


# The connection whose state is `client` closed (server.gd tells): its
# player is online once fewer.
func disconnected(client: Dictionary) -> void:
	_set_offline(client)


# Takes the players whose account the operator just deleted (see
# Accounts.delete) out of the games: one being played ends for everyone, as
# with "end_game"; one still waiting goes on without them. Their name in
# the games kept becomes "Max (supprimé)", which no account can be called:
# whoever takes the name "Max" next doesn't get the old one's games.
func _forget_deleted() -> void:
	if accounts.deleted().is_empty():
		return
	for name: String in accounts.deleted():
		backups.delete_all(name)
		# A copy (`keys()`), as games are deleted on the way.
		for game_id in _games.keys():
			_take_out(name, _games[game_id])
	accounts.forget_deleted()


# Takes the deleted player `name` (lower-cased) out of one game, if in it.
func _take_out(name: String, record: Dictionary) -> void:
	var online: Dictionary = record["online"]
	var game_id: String = online["id"]
	var is_them := func(other: String) -> bool: return other.to_lower() == name
	var place: int = online["players"].find_custom(is_them)
	var invitation: int = online["invited"].find_custom(is_them)
	if online["status"] == "waiting" and (place >= 0 or invitation >= 0):
		if is_them.call(online["creator"]):
			_delete(game_id)
			return
		if place >= 0:
			online["players"].remove_at(place)
		if invitation >= 0:
			online["invited"].remove_at(invitation)
		_settle(record)
	elif place >= 0:
		var gone: String = online["players"][place] + " (supprimé)"
		if is_them.call(online["creator"]):
			online["creator"] = gone
		online["players"][place] = gone
		record["game"]["player_names"][place] = gone
		if online["status"] == "playing":
			online["status"] = "finished"
			online["finished_at"] = clock.call()
			_touch(game_id)
		else:
			_save(game_id)


# Deletes the games finished more than KEEP_FINISHED_SECONDS ago (server.gd
# calls this every hour).
func prune() -> void:
	var now: float = clock.call()
	for game_id in _games.keys():
		var online: Dictionary = _games[game_id]["online"]
		if online["status"] == "finished" and now - online["finished_at"] > KEEP_FINISHED_SECONDS:
			_delete(game_id)


# Game `game_id` as a GameSession (null while it's waiting for players).
func session(game_id: String) -> GameSession:
	return SaveGame.from_data(_games[game_id]["game"], _dictionary)


# Stores `a_session` as game `game_id`'s state, and saves it.
func store(game_id: String, a_session: GameSession) -> void:
	_games[game_id]["game"] = SaveGame.to_data(a_session)
	_save(game_id)


# "hello {protocol, key, name?}": who this connection is. A device key the
# server doesn't know needs a name, to create its account. A wrong
# protocol or a revoked account gets an error, and the connection closed.
func _hello(client: Dictionary, request: Dictionary) -> Array[Dictionary]:
	var id = request.get("id")
	# A new hello forgets who this connection was until it succeeds.
	_set_offline(client)
	var protocol = request.get("protocol")
	if not (protocol is int or protocol is float) or protocol != PROTOCOL:
		return [_closing(_error(id, "update_required"))]
	var key = request.get("key")
	if not Accounts.is_valid_key(key):
		return [_error(id, "bad_request")]
	var name := accounts.name_for_key(key)
	if name == "":
		var wanted = request.get("name")
		if not wanted is String:
			return [_error(id, "unknown_key")]
		var refused := accounts.create(key, wanted, clock.call())
		if refused != "":
			return [_error(id, refused)]
		name = wanted
	if accounts.is_revoked(name):
		return [_closing(_error(id, "revoked"))]
	client["name"] = name
	client["key_hash"] = key.sha256_text()
	_online[name] = _online.get(name, 0) + 1
	return [_reply(id, {"name": name, "protocol": PROTOCOL})]


# My saved games (see backups.gd and the app's backup.gd):
# "list_saves {solved}": their hashes by id, "" for a deleted one; also adds the
# crosswords solved on this device to mine, and returns them all.
# "get_save {save}": one game's text.
# "put_save {save, text, was}": keeps a game, or deletes it (empty text).
func _backup(id: Variant, me: String, request: Dictionary) -> Dictionary:
	if request["type"] == "list_saves":
		var solved = request.get("solved")
		if not solved is Array:
			return _error(id, "bad_request")
		return _reply(id, {"saves": backups.list(me), "solved": backups.add_solved(me, solved)})
	var save = request.get("save")
	if not Backups.is_valid_id(save):
		return _error(id, "bad_request")
	if request["type"] == "get_save":
		var kept := backups.text(me, save)
		return _reply(id, {"text": kept}) if kept != "" else _error(id, "save_changed")
	var text = request.get("text")
	var was = request.get("was")
	if not text is String or text.length() > Backups.MAX_LENGTH or not was is String:
		return _error(id, "bad_request")
	return _result(id, backups.put(me, save, text, was))


# "use_code {key, code}": links the device to the account the code is for.
# Sent instead of a name on a new device, or by one leaving its account;
# the app then says hello (again) to come in.
func _use_code(id: Variant, request: Dictionary) -> Dictionary:
	var key = request.get("key")
	var code = request.get("code")
	if not Accounts.is_valid_key(key) or not code is String:
		return _error(id, "bad_request")
	return _result(id, "" if accounts.use_code(code, key, clock.call()) else "bad_code")


# Forgets who `client` was, and counts their player online once fewer.
func _set_offline(client: Dictionary) -> void:
	var name = client.get("name")
	client.erase("name")
	if name != null and _online.has(name):
		_online[name] -= 1
		if _online[name] <= 0:
			_online.erase(name)


# My friends, each `{"name", "mutual", "online"}`: whether a friend is
# online is only told between mutual friends.
func _list_friends(me: String) -> Array:
	var listed := []
	for friend in accounts.friends_of(me):
		friend["online"] = friend["mutual"] and _online.has(friend["name"])
		listed.append(friend)
	return listed


# My games and the games I'm invited to, played last first, each summed up
# for the list ("invited" as their status for an invitation).
func _list_games(me: String) -> Array:
	var games := []
	for record in _games.values():
		var online: Dictionary = record["online"]
		var invited: bool = online["invited"].has(me)
		if not online["players"].has(me) and not invited:
			continue
		var game = record["game"]
		games.append({
			"game": online["id"],
			"status": "invited" if invited else online["status"],
			"players": online["players"],
			"invited": online["invited"],
			"creator": online["creator"],
			"scores": game["turns"]["scores"] if game != null else [],
			"current": game["turns"]["current_player_id"] if game != null else -1,
			"updated_at": online["updated_at"],
		})
	games.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a["updated_at"] > b["updated_at"])
	return games


# "create_game {players: [names]}": a new game, me in it, inviting 1 to 3
# of my friends.
func _create_game(id: Variant, me: String, names: Variant) -> Array[Dictionary]:
	if not names is Array or names.is_empty() or names.size() > MAX_PLAYERS - 1:
		return [_error(id, "bad_request")]
	var invited: Array[String] = []
	for name in names:
		if not name is String or not accounts.can_invite(me, name):
			return [_error(id, "not_friend")]
		var found := accounts.find(name)
		if not invited.has(found):
			invited.append(found)
	if _open_games(me) >= MAX_OPEN_GAMES:
		return [_error(id, "too_many_games")]
	var now: float = clock.call()
	if not accounts.count_invites(me, invited.size(), now):
		return [_error(id, "too_many_invites")]
	var game_id := Crypto.new().generate_random_bytes(8).hex_encode()
	_games[game_id] = {
		"online": {
			"id": game_id,
			"status": "waiting",
			"creator": me,
			# In the order they accepted, creator first: the turn order.
			"players": [me],
			# Still to answer.
			"invited": invited,
			"created_at": now,
			"updated_at": now,
			"finished_at": 0.0,
			# When the current player last opened the game on their turn
			# (see `_get_game`): caps the time their turn may count.
			"opened_at": 0.0,
			# How many turns were played: the app sends the count it saw with
			# its turn (see `_submit_turn`).
			"turns_played": 0,
		},
		"game": null,
	}
	_save(game_id)
	return _and(_reply(id, {"game": game_id}), _tell_all(game_id))


# "accept_invitation"/"decline_invitation {game}". Accepting makes me
# friends with every player already in, both ways (we play together). The
# game starts once nobody is left to answer (see `_settle`).
func _answer_invitation(id: Variant, me: String, record: Dictionary, accept: bool) -> Array[Dictionary]:
	var online: Dictionary = record["online"]
	var game_id: String = online["id"]
	if accept and _open_games(me) >= MAX_OPEN_GAMES:
		return [_error(id, "too_many_games")]
	online["invited"].erase(me)
	if accept:
		for player in online["players"]:
			accounts.befriend(me, player)
		online["players"].append(me)
	# Told before `_settle`, which may delete the game.
	var told := _tell_all(game_id)
	_settle(record)
	return _and(_reply(id, {}), told)


# Once every invitee has answered: starts the game if at least 2 players
# are in, else deletes it.
func _settle(record: Dictionary) -> void:
	var online: Dictionary = record["online"]
	if not online["invited"].is_empty():
		_touch(online["id"])
	elif online["players"].size() >= 2:
		_deal(record)
	else:
		_delete(online["id"])


# "start_game {game}": the creator starts with those who accepted (at
# least 2 players); the invitations not answered yet are dropped.
func _start_game(id: Variant, me: String, record: Dictionary) -> Array[Dictionary]:
	var online: Dictionary = record["online"]
	if online["creator"] != me:
		return [_error(id, "not_creator")]
	if online["status"] != "waiting":
		return [_error(id, "started")]
	if online["players"].size() < 2:
		return [_error(id, "too_few_players")]
	# The invitees still to answer are told too, before they're dropped.
	var told := _tell_all(online["id"])
	online["invited"].clear()
	_deal(record)
	return _and(_reply(id, {}), told)


# Deals the tiles: the game starts, its players in their order.
func _deal(record: Dictionary) -> void:
	var online: Dictionary = record["online"]
	var dealt := GameSession.new(online["players"].size(), _dictionary)
	dealt.player_names.assign(online["players"])
	online["status"] = "playing"
	record["game"] = SaveGame.to_data(dealt)
	_touch(online["id"])


# "get_game {game}": my view of it (see `_view`). The current player
# opening it starts their turn's clock.
func _get_game(id: Variant, me: String, record: Dictionary) -> Array[Dictionary]:
	if _is_my_turn(me, record):
		record["online"]["opened_at"] = clock.call()
		_save(record["online"]["id"])
	return [_reply(id, _view(record, me))]


# "submit_turn {game, actions, seconds, turns_played}": replays my turn's
# actions (see turn_actions.gd) on the stored game and ends the turn — or
# refuses it and changes nothing. `turns_played` is the count in the view
# the turn was played on: a turn sent again after its reply was lost,
# once my turn has come back, is refused ("game_changed") rather than
# played twice. Optional: 5.0.0 apps don't send it.
func _submit_turn(id: Variant, me: String, record: Dictionary, request: Dictionary) -> Array[Dictionary]:
	var online: Dictionary = record["online"]
	if online["status"] != "playing":
		return [_error(id, "not_playing")]
	if not _is_my_turn(me, record):
		return [_error(id, "not_your_turn")]
	var actions = request.get("actions")
	var seconds = request.get("seconds", 0.0)
	# Games created before the count existed have none: 0 for them.
	var played_count := int(online.get("turns_played", 0))
	var seen = request.get("turns_played", played_count)
	if (
		not actions is Array
		or actions.size() > MAX_ACTIONS
		or not (seconds is float or seconds is int)
		or not (seen is float or seen is int)
	):
		return [_error(id, "bad_request")]
	if int(seen) != played_count:
		return [_error(id, "game_changed")]
	# A fresh copy from the stored data: thrown away if the turn is refused.
	var played := SaveGame.from_data(record["game"], _dictionary)
	if not TurnActions.apply(played, actions) or not played.can_end_turn():
		return [_error(id, "turn_refused")]
	# The app counts the turn's time; at most the time since this player
	# opened the game, so a changed app can't stop or run the clock.
	var now: float = clock.call()
	var since_opened: float = now - online["opened_at"] if online["opened_at"] > 0 else 0.0
	played.add_play_time(clampf(seconds, 0.0, since_opened))
	played.end_turn()
	record["game"] = SaveGame.to_data(played)
	online["opened_at"] = 0.0
	online["turns_played"] = played_count + 1
	if played.is_game_over():
		online["status"] = "finished"
		online["finished_at"] = now
	_touch(online["id"])
	return _and(_reply(id, _view(record, me)), _tell_all(online["id"]))


# "end_game {game}": any player stops the game for everyone. One still
# waiting is simply deleted; a started one is finished with the scores as
# they stand.
func _end_game(id: Variant, record: Dictionary) -> Array[Dictionary]:
	var online: Dictionary = record["online"]
	var game_id: String = online["id"]
	var told := _tell_all(game_id)
	if online["status"] == "waiting":
		_delete(game_id)
	elif online["status"] == "playing":
		online["status"] = "finished"
		online["finished_at"] = clock.call()
		_touch(game_id)
	return _and(_reply(id, {}), told)


# What `me` may see of a game: everything stored, except the other
# players' hands (only how many tiles each holds) and the bag (only how
# many tiles are left in it, not their order). `me` is my place in the
# players' order.
func _view(record: Dictionary, me: String) -> Dictionary:
	var online: Dictionary = record["online"].duplicate()
	online.erase("opened_at")
	var my_index: int = online["players"].find(me)
	var game = record["game"]
	if game == null:
		return {"online": online, "me": my_index, "game": null}
	# `duplicate(true)` copies nested arrays and dictionaries too (a deep
	# copy, like Python's copy.deepcopy), so the stored game is untouched.
	var data: Dictionary = game.duplicate(true)
	var counts := []
	for player_id in range(online["players"].size()):
		counts.append(data["hands"][str(player_id)].size())
	data["hands"] = {str(my_index): data["hands"][str(my_index)]}
	data["hand_counts"] = counts
	data["bag_count"] = data["undrawn"].size()
	data.erase("undrawn")
	return {"online": online, "me": my_index, "game": data}


# Whether it's `me`'s turn in this started game.
func _is_my_turn(me: String, record: Dictionary) -> bool:
	if record["online"]["status"] != "playing":
		return false
	var current := int(record["game"]["turns"]["current_player_id"])
	return record["online"]["players"].find(me) == current


# How many games not finished `me` plays in (invitations not counted:
# someone else could fill them).
func _open_games(me: String) -> int:
	var count := 0
	for record in _games.values():
		if record["online"]["players"].has(me) and record["online"]["status"] != "finished":
			count += 1
	return count


# The record of game `game_id` if `me` is one of its players, else empty.
func _my_game(me: String, game_id: Variant) -> Dictionary:
	if not game_id is String or not _games.has(game_id):
		return {}
	var record: Dictionary = _games[game_id]
	return record if record["online"]["players"].has(me) else {}


# The record of game `game_id` if `me` is invited to it, else empty.
func _game_inviting(me: String, game_id: Variant) -> Dictionary:
	if not game_id is String or not _games.has(game_id):
		return {}
	var record: Dictionary = _games[game_id]
	return record if record["online"]["invited"].has(me) else {}


# "game_updated" for every player and invitee of `game_id`. The player who
# made the change too, for their other devices: server.gd leaves out the
# connection the change came from.
func _tell_all(game_id: String) -> Array[Dictionary]:
	var messages: Array[Dictionary] = []
	var online: Dictionary = _games[game_id]["online"]
	for player in online["players"] + online["invited"]:
		messages.append({"to_user": player, "msg": {"type": "game_updated", "game": game_id}})
	return messages


# Notes that game `game_id` just changed, and saves it.
func _touch(game_id: String) -> void:
	_games[game_id]["online"]["updated_at"] = clock.call()
	_save(game_id)


# Writes game `game_id` to its file: to a temporary file first, then
# renamed over the old one, so a crash mid-write never leaves half a game.
func _save(game_id: String) -> void:
	var path := _games_dir.path_join(game_id + ".json")
	var file := FileAccess.open(path + ".tmp", FileAccess.WRITE)
	if file == null:
		push_error("can't write " + path)
		return
	file.store_string(JSON.stringify(_games[game_id]))
	file.close()
	DirAccess.rename_absolute(path + ".tmp", path)


# Forgets game `game_id`, file and all.
func _delete(game_id: String) -> void:
	_games.erase(game_id)
	DirAccess.remove_absolute(_games_dir.path_join(game_id + ".json"))


# `first`, then `rest`. (`[a] + b` would give an untyped Array, which
# GDScript won't return as an `Array[Dictionary]`.)
static func _and(first: Dictionary, rest: Array[Dictionary]) -> Array[Dictionary]:
	rest.push_front(first)
	return rest


static func _reply(id: Variant, fields: Dictionary) -> Dictionary:
	fields["id"] = id
	return {"to": "client", "msg": fields}


static func _error(id: Variant, code: String) -> Dictionary:
	return {"to": "client", "msg": {"id": id, "error": code}}


# An empty reply if `error` is "", else that error.
static func _result(id: Variant, error: String) -> Dictionary:
	return _reply(id, {}) if error == "" else _error(id, error)


# `output` (see `handle`), closing the connection once it's sent.
static func _closing(output: Dictionary) -> Dictionary:
	output["close"] = true
	return output
