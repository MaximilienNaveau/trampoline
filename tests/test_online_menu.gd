# Standalone checks for online_menu.gd's static helpers, runnable via:
#   godot4 --headless --path . --script tests/test_online_menu.gd
extends SceneTree

var _failures := 0


func _check(condition: bool, message: String) -> void:
	if condition:
		print("PASS: ", message)
	else:
		print("FAIL: ", message)
		_failures += 1


func _initialize() -> void:
	_test_sorted_friends()
	_test_describe_game()
	_test_picker()
	_test_waiting_on_me()
	_check(OnlineMenu.error_text("unreachable") == "Connexion impossible.", "a known error code: its French sentence")
	_check(OnlineMenu.error_text("new_code") == "new_code", "an unknown one: the code itself")

	if _failures == 0:
		print("\nAll checks passed.")
	else:
		print("\n", _failures, " check(s) failed.")
	quit(1 if _failures > 0 else 0)


# The names of `friends`, in order.
func _names(friends: Array) -> Array:
	return friends.map(func(friend: Dictionary) -> String: return friend["name"])


func _test_sorted_friends() -> void:
	var friends := [
		{"name": "zoé", "mutual": true, "online": false},
		{"name": "Bob", "mutual": false, "online": false},
		{"name": "Max", "mutual": true, "online": true},
		{"name": "Léa", "mutual": true, "online": false},
		{"name": "Anne", "mutual": false, "online": false},
	]
	_check(
		_names(OnlineMenu.sorted_friends(friends, "")) == ["Max", "Léa", "zoé", "Anne", "Bob"],
		"online first, then mutual, then by name, case ignored"
	)
	_check(_names(OnlineMenu.sorted_friends(friends, "A")) == ["Max", "Léa", "Anne"], "the filter keeps names containing it, case ignored")
	_check(OnlineMenu.sorted_friends(friends, "xyz").is_empty(), "nothing matches: empty")


func _test_describe_game() -> void:
	var invitation := {"status": "invited", "creator": "Max", "players": ["Max"], "invited": ["Moi", "Zoé"], "scores": [], "current": -1}
	_check(OnlineMenu.describe_game(invitation, "Moi") == "Invitation de Max", "an invitation names its creator")
	var waiting := {"status": "waiting", "creator": "Moi", "players": ["Moi"], "invited": ["Léa", "Zoé"], "scores": [], "current": -1}
	_check(OnlineMenu.describe_game(waiting, "Moi") == "En attente de Léa, Zoé", "a waiting game names who has yet to answer")
	var playing := {"status": "playing", "creator": "Max", "players": ["Max", "Zoé"], "invited": [], "scores": [12, 8], "current": 0}
	_check(OnlineMenu.describe_game(playing, "Max") == "À toi de jouer · Max 12, Zoé 8", "my turn, then the scores")
	_check(OnlineMenu.describe_game(playing, "Zoé") == "Au tour de Max · Max 12, Zoé 8", "someone else's turn")
	var finished := playing.duplicate()
	finished["status"] = "finished"
	finished["updated_at"] = 1000.0
	var day := 24 * 3600.0
	_check(
		OnlineMenu.describe_game(finished, "Zoé", 1000.0 + 18 * day) == "Terminée · Max 12, Zoé 8 · supprimée dans 12 jours",
		"a finished game: the scores, then the days until the server deletes it"
	)
	_check(OnlineMenu.describe_game(finished, "Zoé", 1000.0 + 29.5 * day).ends_with("dans 1 jour"), "...rounded up, singular")
	_check(OnlineMenu.describe_game(finished, "Zoé", 1000.0 + 31 * day).ends_with("dans 1 jour"), "...never less than a day")


func _test_picker() -> void:
	var friends := [
		{"name": "Léa", "mutual": true, "online": false},
		{"name": "Léane", "mutual": false, "online": false},
		{"name": "Bob", "mutual": false, "online": false},
	]
	_check(_names(OnlineMenu.pickable_friends(friends, ["Léa"], "")) == ["Bob", "Léane"], "the picker leaves out friends already in the game")
	_check(_names(OnlineMenu.pickable_friends(friends, [], "léa")) == ["Léa", "Léane"], "...and filters like the friends list")
	_check(not OnlineMenu.offers_add(friends, ""), "nothing typed: no Ajouter")
	_check(not OnlineMenu.offers_add(friends, "LÉA"), "a friend's exact name, case ignored: no Ajouter")
	_check(OnlineMenu.offers_add(friends, "Lé"), "a name no friend has exactly: Ajouter")


func _test_waiting_on_me() -> void:
	var games := [
		{"status": "invited", "creator": "Max"},
		{"status": "waiting", "invited": ["Léa"]},
		{"status": "playing", "players": ["Zoé", "Max"], "current": 0.0},
		{"status": "playing", "players": ["Zoé", "Max"], "current": 1.0},
		{"status": "finished", "players": ["Zoé", "Max"], "current": 0.0},
	]
	_check(OnlineMenu.waiting_on_me(games, "Zoé") == 2, "an invitation and my turn wait on me, nothing else")
	_check(OnlineMenu.waiting_on_me([], "Zoé") == 0, "no games: nothing")
