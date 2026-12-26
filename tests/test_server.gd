# Standalone checks for the online server's logic (accounts.gd and
# game_server.gd), without any socket, runnable via:
#   godot4 --headless --path . --script tests/test_server.gd
extends SceneTree

# The server's files, in a test folder of their own.
const _DIR := "user://test_server"
const _DAY := 24 * 3600.0

var _failures := 0
var _dictionary: FrenchDictionary
# The time the server sees (see GameServer.clock).
var _now := 1000.0


func _check(condition: bool, message: String) -> void:
	if condition:
		print("PASS: ", message)
	else:
		print("FAIL: ", message)
		_failures += 1


func _initialize() -> void:
	_dictionary = FrenchDictionary.new()
	_remove_dir(_DIR)

	_test_accounts()
	_remove_dir(_DIR)
	_test_friends()
	_remove_dir(_DIR)
	_test_game_flow()
	_remove_dir(_DIR)
	_test_blocked_listed()
	_remove_dir(_DIR)
	_test_devices()
	_remove_dir(_DIR)
	_test_operator_while_running()
	_remove_dir(_DIR)
	_test_delete_account()
	_remove_dir(_DIR)

	if _failures == 0:
		print("\nAll checks passed.")
	else:
		print("\n", _failures, " check(s) failed.")
	quit(1 if _failures > 0 else 0)


# Deletes `path` and everything in it.
func _remove_dir(path: String) -> void:
	if not DirAccess.dir_exists_absolute(path):
		return
	for dir in DirAccess.get_directories_at(path):
		_remove_dir(path.path_join(dir))
	for file in DirAccess.get_files_at(path):
		DirAccess.remove_absolute(path.path_join(file))
	DirAccess.remove_absolute(path)


# A device key, as the app makes them: 64 hex characters (here from `n`).
static func _key(n: int) -> String:
	return String.num_int64(n, 16).lpad(64, "0")


func _test_accounts() -> void:
	var path := _DIR.path_join("accounts.json")
	var accounts := Accounts.new(path)
	for bad in ["a", " Max", "Max ", "x_y", "a".repeat(21)]:
		_check(accounts.create(_key(1), bad, _now) == "bad_name", "refused name: '%s'" % bad)
	_check(accounts.create(_key(1), "Chloé", _now) == "", "an account named Chloé")
	_check(accounts.create(_key(2), "CHLOÉ", _now) == "name_taken", "...the name is taken whatever the case")
	_check(accounts.name_for_key(_key(1)) == "Chloé", "her key finds her account")
	_check(accounts.name_for_key(_key(2)) == "", "another key finds nothing")
	_check(accounts.find("chloé") == "Chloé", "her name finds her, in any case")
	_check(not FileAccess.get_file_as_string(path).contains(_key(1)), "the key itself isn't stored")
	for i in range(Accounts.MAX_NEW_PER_DAY - 1):
		accounts.create(_key(100 + i), "joueur %d" % i, _now)
	_check(accounts.create(_key(3), "Late", _now) == "too_many_accounts", "50 new accounts a day, no more")
	_check(accounts.create(_key(3), "Late", _now + _DAY) == "", "...the next day, again")
	_check(accounts.revoke("late") and accounts.is_revoked("Late"), "the operator can revoke an account")
	var reloaded := Accounts.new(path)
	_check(reloaded.name_for_key(_key(1)) == "Chloé" and reloaded.is_revoked("Late"), "the accounts are saved")
	_check(reloaded.names().has("Late (revoked)"), "...and listed, the revoked ones marked")


func _test_friends() -> void:
	var accounts := Accounts.new(_DIR.path_join("accounts.json"))
	for i in range(3):
		accounts.create(_key(i), ["Alice", "Bob", "Carol"][i], _now)
	_check(accounts.add_friend("Alice", "Nobody", _now) == "unknown_name", "no such name: nobody to add")
	_check(accounts.add_friend("Alice", "alice", _now) == "unknown_name", "nobody adds themselves")
	_check(accounts.add_friend("Alice", "bob", _now) == "", "Alice adds Bob")
	_check(accounts.friends_of("Alice") == [{"name": "Bob", "mutual": false}], "...one way: not mutual")
	_check(accounts.friends_of("Bob").is_empty(), "...Bob's list is unchanged")
	accounts.add_friend("Bob", "Alice", _now)
	_check(accounts.friends_of("Alice")[0]["mutual"], "once Bob adds her back: mutual")
	_check(accounts.can_invite("Alice", "Bob") and not accounts.can_invite("Alice", "Carol"), "Alice can invite her friends only")
	accounts.set_blocked("Bob", "Alice", true)
	_check(not accounts.can_invite("Alice", "Bob"), "Bob blocks Alice: she can't invite him")
	_check(accounts.friends_of("Bob").is_empty(), "...and she's out of his friends")
	accounts.befriend("Alice", "Bob")
	_check(accounts.friends_of("Bob").is_empty(), "...playing together doesn't make them friends again")
	accounts.set_blocked("Bob", "Alice", false)
	accounts.befriend("Carol", "Bob")
	_check(accounts.friends_of("Carol")[0]["mutual"], "playing together: mutual friends at once")
	for i in range(Accounts.MAX_ADDS_PER_DAY):
		accounts.add_friend("Carol", "Alice", _now)
	_check(accounts.add_friend("Carol", "Alice", _now) == "too_many_adds", "30 friends added a day, no more")
	_check(accounts.count_invites("Carol", 30, _now) and not accounts.count_invites("Carol", 1, _now), "30 invitations a day, no more")


# Sends `request` as the connection `client`; returns everything to send.
func _send(server: GameServer, client: Dictionary, request: Variant) -> Array[Dictionary]:
	return server.handle(client, request)


# The reply to the connection itself, among `outputs`.
func _reply(outputs: Array[Dictionary]) -> Dictionary:
	for output in outputs:
		if output.get("to") == "client":
			return output["msg"]
	return {}


# Who gets told a game changed, among `outputs`, sorted.
func _told(outputs: Array[Dictionary]) -> Array:
	var names := outputs.filter(func(o: Dictionary) -> bool: return o.has("to_user")).map(
		func(o: Dictionary) -> String: return o["to_user"]
	)
	names.sort()
	return names


# The status `client`'s player sees `game` with in their list ("" if not
# listed).
func _status(server: GameServer, client: Dictionary, game: String) -> String:
	for listed in _reply(_send(server, client, {"type": "list_games", "id": 0}))["games"]:
		if listed["game"] == game:
			return listed["status"]
	return ""


# Puts tiles whose yellow face spells `word` into player 0's hand (from
# any hand: all 3 M's are in player 0's about once in 1000 deals).
func _word_in_hand(a_session: GameSession, word: String) -> Array[int]:
	var indexes: Array[int] = []
	var places := [a_session.bag.undrawn_tiles(), a_session.bag.hand(1), a_session.bag.hand(0)]
	for letter in word:
		var found := false
		for place in places:
			for tile in place:
				var index: int = a_session.pool.tiles.find(tile)
				var fits: bool = tile.front_letter() == letter and tile.is_showing_front()
				if not found and fits and index not in indexes:
					place.erase(tile)
					a_session.bag.hand(0).append(tile)
					indexes.append(index)
					found = true
	return indexes


# list_friends also tells whom I blocked (by display name), not among
# my friends any more.
func _test_blocked_listed() -> void:
	var server := GameServer.new(_DIR, _dictionary)
	server.clock = func() -> float: return _now
	var a := {}
	var b := {}
	_send(server, a, {"type": "hello", "id": 1, "protocol": 1, "key": _key(0), "name": "Ann"})
	_send(server, b, {"type": "hello", "id": 1, "protocol": 1, "key": _key(1), "name": "Bea"})
	_send(server, a, {"type": "add_friend", "id": 2, "name": "Bea"})
	_send(server, a, {"type": "block", "id": 3, "name": "bea"})
	var reply := _reply(_send(server, a, {"type": "list_friends", "id": 4}))
	_check(reply["blocked"] == ["Bea"], "Ann blocked Bea: listed under Bea's display name")
	_check(reply["friends"].is_empty(), "...and no longer among the friends")
	_send(server, a, {"type": "unblock", "id": 5, "name": "Bea"})
	reply = _reply(_send(server, a, {"type": "list_friends", "id": 6}))
	_check(reply["blocked"] == [], "unblocked: not listed any more")


# One account on several devices: linked with a one-time code.
func _test_devices() -> void:
	var server := GameServer.new(_DIR, _dictionary)
	server.clock = func() -> float: return _now
	var phone := {}
	_send(server, phone, {"type": "hello", "id": 1, "protocol": 1, "key": _key(0), "name": "Max"})
	var code: String = _reply(_send(server, phone, {"type": "create_code", "id": 2}))["code"]
	_check(code.length() == 11 and code[5] == "-", "a code like K7QF2-MXD4P (%s)" % code)
	var file := _DIR.path_join("accounts.json")
	_check(not FileAccess.get_file_as_string(file).contains(code.replace("-", "")), "...not stored as it is")

	var laptop := {}
	var use := {"type": "use_code", "id": 3, "key": _key(1), "code": "AAAAA-AAAAA"}
	_check(_reply(_send(server, laptop, use)).get("error") == "bad_code", "a wrong code: refused")
	for bad in [5, null, {}]:
		use["code"] = bad
		_check(_reply(_send(server, laptop, use)).get("error") == "bad_request", "a code that isn't text: refused")
	# Typed in lower case, with spaces for the dash.
	use["code"] = " " + code.to_lower().replace("-", " ")
	_check(not _reply(_send(server, laptop, use)).has("error"), "the code links the laptop, however it's typed")
	var hello := {"type": "hello", "id": 4, "protocol": 1, "key": _key(1)}
	_check(_reply(_send(server, laptop, hello)).get("name") == "Max", "...which is now Max too")
	use["key"] = _key(2)
	_check(_reply(_send(server, {}, use)).get("error") == "bad_code", "the code works once")
	_check(Accounts.new(file).name_for_key(_key(1)) == "Max", "the link is saved")

	code = _reply(_send(server, phone, {"type": "create_code", "id": 5}))["code"]
	var newer: String = _reply(_send(server, phone, {"type": "create_code", "id": 6}))["code"]
	use["code"] = code
	_check(_reply(_send(server, {}, use)).get("error") == "bad_code", "a newer code cancels the one before")
	_now += Accounts.DEVICE_CODE_SECONDS + 1
	use["code"] = newer
	_check(_reply(_send(server, {}, use)).get("error") == "bad_code", "a code dies after 10 minutes")

	# A device that already had an account leaves it for the code's.
	var tablet := {}
	_send(server, tablet, {"type": "hello", "id": 7, "protocol": 1, "key": _key(3), "name": "Other"})
	use = {"type": "use_code", "id": 8, "key": _key(3)}
	use["code"] = _reply(_send(server, phone, {"type": "create_code", "id": 9}))["code"]
	_send(server, tablet, use)
	hello["key"] = _key(3)
	_check(_reply(_send(server, tablet, hello)).get("name") == "Max", "a device with an account moves to the code's")
	_check(server.accounts.find("Other") == "Other", "...the account it left still exists")

	# Shutting the others out: at once, even those connected.
	_send(server, laptop, {"type": "unlink_others", "id": 10})
	var out := _send(server, phone, {"type": "list_games", "id": 11})
	_check(_reply(out).get("error") == "unknown_key" and out[0].get("close"), "the other devices are out, though connected")
	_check(not _reply(_send(server, laptop, {"type": "list_games", "id": 12})).has("error"), "...the one that asked is still in")
	_check(Accounts.new(file).name_for_key(_key(0)) == "", "...and it's saved")

	# Never more than MAX_DEVICES: the one linked first goes.
	for i in range(Accounts.MAX_DEVICES):
		server.accounts.use_code(server.accounts.create_code("Max", _now, 60), _key(20 + i), _now)
	_check(server.accounts.name_for_key(_key(1)) == "", "one device too many: the oldest is out")
	_check(server.accounts.name_for_key(_key(20)) == "Max", "...the others are in")


# The operator's commands change accounts.json from another program while
# the server runs: it must notice, and not write its old copy back.
func _test_operator_while_running() -> void:
	var server := GameServer.new(_DIR, _dictionary)
	server.clock = func() -> float: return _now
	var max_phone := {}
	var eve := {}
	_send(server, max_phone, {"type": "hello", "id": 1, "protocol": 1, "key": _key(0), "name": "Max"})
	_send(server, eve, {"type": "hello", "id": 1, "protocol": 1, "key": _key(1), "name": "Eve"})
	var path := _DIR.path_join("accounts.json")

	var operator := Accounts.new(path)
	operator.revoke("Eve")
	operator.tell_server()
	var out := _send(server, eve, {"type": "list_games", "id": 2})
	_check(_reply(out).get("error") == "revoked" and out[0].get("close"), "revoked while connected: out at once")
	_send(server, max_phone, {"type": "add_friend", "id": 3, "name": "Eve"})
	_check(Accounts.new(path).is_revoked("Eve"), "...and still revoked once the server has saved")

	operator = Accounts.new(path)
	_check(operator.create_code("Nobody", _now, 60) == "", "no code for a name that doesn't exist")
	var code := operator.create_code("max", _now, Accounts.OPERATOR_CODE_SECONDS)
	operator.tell_server()
	var new_phone := {}
	_send(server, new_phone, {"type": "use_code", "id": 4, "key": _key(9), "code": code})
	out = _send(server, new_phone, {"type": "hello", "id": 5, "protocol": 1, "key": _key(9)})
	_check(_reply(out).get("name") == "Max", "the operator's code gives a lost account back")


# The operator deletes Max, from another program: his games end, and
# whoever takes his name next inherits nothing.
func _test_delete_account() -> void:
	var server := GameServer.new(_DIR, _dictionary)
	server.clock = func() -> float: return _now
	var clients := []
	for i in range(3):
		clients.append({})
		_send(server, clients[i], {"type": "hello", "id": 1, "protocol": 1, "key": _key(i), "name": ["Max", "Zoé", "Léa"][i]})
	for pair in [[0, "Zoé"], [0, "Léa"], [1, "Max"], [1, "Léa"]]:
		_send(server, clients[pair[0]], {"type": "add_friend", "id": 2, "name": pair[1]})
	var new_game := func(creator: int, players: Array) -> String:
		return _reply(_send(server, clients[creator], {"type": "create_game", "id": 3, "players": players}))["game"]
	var playing: String = new_game.call(0, ["Zoé"])
	_send(server, clients[1], {"type": "accept_invitation", "id": 4, "game": playing})
	var others: String = new_game.call(1, ["Léa"])
	_send(server, clients[2], {"type": "accept_invitation", "id": 5, "game": others})
	var his: String = new_game.call(0, ["Zoé", "Léa"])
	var invited: String = new_game.call(1, ["Max", "Léa"])
	_send(server, clients[2], {"type": "accept_invitation", "id": 6, "game": invited})
	_send(server, clients[0], {"type": "put_save", "id": 7, "save": "a", "text": "x", "was": ""})

	var operator := Accounts.new(_DIR.path_join("accounts.json"))
	_check(not operator.delete("Nobody"), "nobody of that name: nothing to delete")
	_check(operator.delete("max"), "the operator deletes Max")
	operator.tell_server()
	var games: Array = _reply(_send(server, clients[1], {"type": "list_games", "id": 8}))["games"]
	var status := {}
	for listed in games:
		status[listed["game"]] = listed["status"]
	_check(status.get(playing) == "finished", "the game he was playing is over")
	_check(status.get(others) == "playing", "...the others' goes on")
	_check(not status.has(his), "...the one he was starting is gone")
	_check(status.get(invited) == "playing", "...the one waiting only for him starts without him")
	_check(server.session(playing).player_names == ["Max (supprimé)", "Zoé"], "his name is marked in the game kept")
	_check(server.accounts.friends_of("Zoé").size() == 1, "he's no one's friend any more")
	var out := _send(server, clients[0], {"type": "list_games", "id": 9})
	_check(_reply(out).get("error") == "unknown_key", "his device is out")

	var new_max := {}
	_send(server, new_max, {"type": "hello", "id": 1, "protocol": 1, "key": _key(9), "name": "Max"})
	_check(_reply(_send(server, new_max, {"type": "list_games", "id": 10}))["games"].is_empty(), "a new Max sees none of his games")
	var saves := {"type": "list_saves", "id": 11, "solved": []}
	_check(_reply(_send(server, new_max, saves))["saves"].is_empty(), "...nor his saved games")
	var restarted := GameServer.new(_DIR, _dictionary)
	_check(restarted.accounts.find("Max") == "Max", "the new Max isn't deleted at the next start")

	# Deleted while the server is stopped: dealt with as it starts.
	operator = Accounts.new(_DIR.path_join("accounts.json"))
	operator.delete("Léa")
	restarted = GameServer.new(_DIR, _dictionary)
	restarted.clock = func() -> float: return _now
	_check(restarted._games[others]["online"]["status"] == "finished", "deleted while stopped: the game ends at the start")
	operator = Accounts.new(_DIR.path_join("accounts.json"))
	operator.revoke("Zoé")
	operator.revoke("Zoé", false)
	_check(not operator.is_revoked("Zoé"), "a revoked account can be let in again")


func _test_game_flow() -> void:
	var server := GameServer.new(_DIR, _dictionary)
	server.clock = func() -> float: return _now
	var names := ["Alice", "Bob", "Carol", "Dave", "Eve"]
	var clients := {}

	# Saying who you are.
	var alice := {}
	var out := _send(server, alice, {"type": "list_games", "id": 1})
	_check(_reply(out).get("error") == "not_hello", "nothing before hello")
	out = _send(server, alice, {"type": "hello", "id": 1, "protocol": 2, "key": _key(0)})
	_check(_reply(out).get("error") == "update_required" and out[0].get("close"), "another protocol: update, and closed")
	out = _send(server, alice, {"type": "hello", "id": 1, "protocol": "1", "key": _key(0)})
	_check(_reply(out).get("error") == "update_required", "a protocol that isn't a number: refused, no crash")
	out = _send(server, alice, {"type": "hello", "id": 1, "protocol": 1, "key": "short"})
	_check(_reply(out).get("error") == "bad_request", "a key that isn't one: refused")
	out = _send(server, alice, {"type": "hello", "id": 1, "protocol": 1, "key": _key(0)})
	_check(_reply(out).get("error") == "unknown_key", "a new key without a name: asked for one")
	out = _send(server, alice, {"type": "hello", "id": 1, "protocol": 1, "key": _key(0), "name": "x"})
	_check(_reply(out).get("error") == "bad_name", "...a name too short: refused")
	for i in range(names.size()):
		clients[names[i]] = {}
		out = _send(server, clients[names[i]], {"type": "hello", "id": 1, "protocol": 1.0, "key": _key(i), "name": names[i]})
	_check(_reply(out).get("name") == "Eve", "a new key with a name: the account is made")
	out = _send(server, {}, {"type": "hello", "id": 1, "protocol": 1, "key": _key(4)})
	_check(_reply(out).get("name") == "Eve", "...and found by its key next time, without the name")
	alice = clients["Alice"]

	# Garbage.
	for garbage in ["text", {}, {"type": 5}, {"type": "fly"}, {"type": "get_game", "game": 5}, {"type": "add_friend", "name": 3}]:
		var error = _reply(_send(server, alice, garbage)).get("error")
		_check(error in ["bad_request", "unknown_game"], "refused: %s" % JSON.stringify(garbage))

	# Friends, and who's online.
	out = _send(server, alice, {"type": "add_friend", "id": 2, "name": "bob"})
	_check(not _reply(out).has("error"), "Alice adds Bob")
	var friends: Array = _reply(_send(server, alice, {"type": "list_friends", "id": 3}))["friends"]
	_check(friends == [{"name": "Bob", "mutual": false, "online": false}], "...not mutual: his being online isn't shown")
	_send(server, clients["Bob"], {"type": "add_friend", "id": 4, "name": "Alice"})
	friends = _reply(_send(server, alice, {"type": "list_friends", "id": 5}))["friends"]
	_check(friends[0]["mutual"] and friends[0]["online"], "mutual: Bob is shown online")
	var bob_phone := {}
	_send(server, bob_phone, {"type": "hello", "id": 1, "protocol": 1, "key": _key(1)})
	server.disconnected(clients["Bob"])
	friends = _reply(_send(server, alice, {"type": "list_friends", "id": 6}))["friends"]
	_check(friends[0]["online"], "...still online on his phone after closing the other connection")
	server.disconnected(bob_phone)
	friends = _reply(_send(server, alice, {"type": "list_friends", "id": 7}))["friends"]
	_check(not friends[0]["online"], "...offline once both are closed")
	_send(server, clients["Bob"], {"type": "hello", "id": 1, "protocol": 1, "key": _key(1)})

	# Invitations.
	out = _send(server, alice, {"type": "create_game", "id": 8, "players": ["Carol"]})
	_check(_reply(out).get("error") == "not_friend", "only friends can be invited")
	out = _send(server, alice, {"type": "create_game", "id": 8, "players": []})
	_check(_reply(out).get("error") == "bad_request", "a game invites someone")
	out = _send(server, alice, {"type": "create_game", "id": 9, "players": ["bob"]})
	var game: String = _reply(out)["game"]
	_check(_told(out) == ["Alice", "Bob"], "Alice invites Bob; he's told, and her other devices")
	_check(_status(server, clients["Bob"], game) == "invited", "...it's an invitation in his list")
	out = _send(server, clients["Bob"], {"type": "get_game", "id": 10, "game": game})
	_check(_reply(out).get("error") == "unknown_game", "...he can't see the game before accepting")
	out = _send(server, clients["Bob"], {"type": "accept_invitation", "id": 11, "game": game})
	_check(_told(out) == ["Alice", "Bob"], "Bob accepts; Alice is told")
	_check(_status(server, alice, game) == "playing", "...nobody left to answer: the game starts")

	for name in ["Carol", "Dave", "Eve"]:
		_send(server, alice, {"type": "add_friend", "id": 12, "name": name})
	var big: String = _reply(_send(server, alice, {"type": "create_game", "id": 13, "players": ["Carol", "Dave", "Eve"]}))["game"]
	_send(server, clients["Carol"], {"type": "decline_invitation", "id": 14, "game": big})
	_check(_status(server, clients["Carol"], big) == "", "Carol declines: the game leaves her list")
	_send(server, clients["Dave"], {"type": "accept_invitation", "id": 15, "game": big})
	_check(_status(server, alice, big) == "waiting", "...Eve hasn't answered: still waiting")
	friends = _reply(_send(server, clients["Dave"], {"type": "list_friends", "id": 16}))["friends"]
	_check(friends.size() == 1 and friends[0]["name"] == "Alice" and friends[0]["mutual"], "Dave and Alice are now friends both ways")
	out = _send(server, clients["Dave"], {"type": "start_game", "id": 17, "game": big})
	_check(_reply(out).get("error") == "not_creator", "only the creator starts early")
	out = _send(server, alice, {"type": "start_game", "id": 18, "game": big})
	_check(_told(out) == ["Alice", "Dave", "Eve"] and _status(server, alice, big) == "playing", "Alice starts with Dave; Dave and Eve are told")
	out = _send(server, clients["Eve"], {"type": "accept_invitation", "id": 19, "game": big})
	_check(_reply(out).get("error") == "unknown_game", "...Eve's invitation is gone")
	var lonely: String = _reply(_send(server, alice, {"type": "create_game", "id": 20, "players": ["Eve"]}))["game"]
	_send(server, clients["Eve"], {"type": "decline_invitation", "id": 21, "game": lonely})
	_check(not server._games.has(lonely), "everyone declines: the game is deleted")
	_send(server, clients["Eve"], {"type": "block", "id": 22, "name": "Alice"})
	out = _send(server, alice, {"type": "create_game", "id": 23, "players": ["Eve"]})
	_check(_reply(out).get("error") == "not_friend", "Eve blocked Alice: no more invitations from her")

	# What each player sees.
	var view := _reply(_send(server, alice, {"type": "get_game", "id": 24, "game": game}))
	_check(view["me"] == 0 and view["game"]["hands"].keys() == ["0"], "Alice sees her own hand only")
	_check(view["game"]["hand_counts"] == [13, 13], "...and how many tiles Bob holds")
	_check(not view["game"].has("undrawn") and view["game"]["bag_count"] == 117 - 26, "...and the bag's count, not its order")
	_check(not view["online"].has("opened_at"), "...nothing about the clock's inner workings")

	# Turns.
	out = _send(server, clients["Bob"], {"type": "submit_turn", "id": 25, "game": game, "actions": [], "seconds": 1})
	_check(_reply(out).get("error") == "not_your_turn", "Bob can't play on Alice's turn")
	var file := _DIR.path_join("games/%s.json" % game)
	var before := FileAccess.get_file_as_string(file)
	var bobs_tile: int = server.session(game).pool.tiles.find(server.session(game).bag.hand(1)[0])
	var not_mine := [{"type": "place", "row": 0, "col": 0, "tile": bobs_tile}]
	out = _send(server, alice, {"type": "submit_turn", "id": 26, "game": game, "actions": not_mine, "seconds": 1})
	_check(_reply(out).get("error") == "turn_refused", "a turn with Bob's tile is refused")
	_check(FileAccess.get_file_as_string(file) == before, "...and the game is unchanged")

	var rigged := server.session(game)
	var word := _word_in_hand(rigged, "MAISON")
	server.store(game, rigged)
	var actions := []
	for i in range(word.size()):
		actions.append({"type": "place", "row": 4, "col": i, "tile": word[i]})
	# And one tile given back: her hand is one short until she draws.
	var spare := rigged.pool.tiles.find(rigged.bag.hand(0).filter(
		func(tile: Tile) -> bool: return not word.has(rigged.pool.tiles.find(tile)))[0])
	actions.append({"type": "discard", "tile": spare, "marked": true})
	var live := server.session(game)
	TurnActions.apply(live, actions)
	var expected := live.turn_points()
	_send(server, alice, {"type": "get_game", "id": 27, "game": game})  # opens her turn
	_now += 30.0
	out = _send(server, alice, {"type": "submit_turn", "id": 28, "game": game, "actions": actions, "seconds": 9999})
	var after := server.session(game)
	_check(not _reply(out).has("error") and _told(out) == ["Alice", "Bob"], "Alice's word is accepted; Bob is told")
	_check(_reply(out)["game"]["hands"]["0"].size() == 13, "...and she sees her new tiles at once")
	_check(expected > 0 and after.turns.player_score(0) == expected, "...worth what it's worth live (%d)" % expected)
	_check(is_equal_approx(after.play_time, 30.0), "...the clock counts 30 s, not the 9999 claimed")
	_check(after.turns.current_player_id() == 1, "...and it's Bob's turn")
	view = _reply(_send(server, alice, {"type": "get_game", "id": 40, "game": game}))
	_check(view["online"]["turns_played"] == 1, "...one turn played, the view says")

	# Bob passes (no actions): Alice's turn again. Her word sent once more
	# (its reply lost, say) carries the count it was played on: refused.
	out = _send(server, clients["Bob"], {"type": "submit_turn", "id": 41, "game": game, "actions": [], "seconds": 1, "turns_played": 1})
	_check(not _reply(out).has("error"), "Bob passes")
	var replay := {"type": "submit_turn", "id": 42, "game": game, "actions": actions, "seconds": 1, "turns_played": 0}
	_check(_reply(_send(server, alice, replay)).get("error") == "game_changed", "Alice's word sent again is refused")
	_check(server.session(game).turns.player_score(0) == expected, "...and isn't counted twice")
	replay["turns_played"] = "x"
	_check(_reply(_send(server, alice, replay)).get("error") == "bad_request", "a count that isn't a number is refused")

	# Ending, revoking, restarting, cleaning up.
	out = _send(server, clients["Bob"], {"type": "end_game", "id": 29, "game": game})
	_check(_told(out) == ["Alice", "Bob"], "Bob ends the game; Alice is told")
	var games: Array = _reply(_send(server, alice, {"type": "list_games", "id": 30}))["games"]
	var listed: Array = games.filter(func(g: Dictionary) -> bool: return g["game"] == game)
	_check(listed.size() == 1 and listed[0]["status"] == "finished", "...it's listed as finished")
	_check(listed[0]["scores"] == [expected, 0], "...with the scores as they stood")

	server.accounts.revoke("Eve")
	out = _send(server, {}, {"type": "hello", "id": 31, "protocol": 1, "key": _key(4)})
	_check(_reply(out).get("error") == "revoked" and out[0].get("close"), "a revoked account is turned away")

	var restarted := GameServer.new(_DIR, _dictionary)
	restarted.clock = func() -> float: return _now
	_check(restarted.session(game).turns.player_score(0) == expected, "a restarted server still has the game")
	_now += 31 * _DAY
	restarted.prune()
	_check(not FileAccess.file_exists(file), "a game finished 31 days ago is deleted")
	_check(restarted._games.has(big), "...a game still playing is kept")
