# "En ligne", on the start card (see start_card.gd): my name on the server,
# my friends (add, remove, block, unblock), my games and invitations, and a
# new game inviting 1 to 3 friends. The talking is OnlineClient's job (see
# online_client.gd); this only shows its answers and sends what the player
# picks. Opening a game is main.gd's, told through `game_opened`.
class_name OnlineMenu
extends VBoxContainer

# A game row was pressed: open that game.
signal game_opened(game_id: String)
# "Retour": back to the start menu.
signal back

# What the player reads for the server's error codes; any other code is
# shown as it is.
const _ERRORS := {
	"unknown_name": "Aucun joueur de ce nom.",
	"bad_name": "Nom invalide : 2 à 20 lettres, chiffres, espaces ou tirets.",
	"name_taken": "Ce nom est déjà pris.",
	"update_required": "Mets le jeu à jour pour jouer en ligne.",
	"unreachable": "Connexion impossible",
}

# Set by main.gd before `open` is called.
var client: OnlineClient

# My friends, as `list_friends` last sent them (see `_refresh`).
var _friends: Array = []

# The status line: my name, or what went wrong.
@onready var _status: Label = $Status
# Asked once, the first time this device goes online.
@onready var _name_form: Control = $NameForm
@onready var _name_edit: LineEdit = $NameForm/NameEdit
# Everything else, scrolling like the start card's saved games.
@onready var _scroll: ScrollContainer = $Scroll
@onready var _filter_edit: LineEdit = $Scroll/Lists/FilterEdit
@onready var _friend_rows: VBoxContainer = $Scroll/Lists/Friends
@onready var _add_edit: LineEdit = $Scroll/Lists/AddRow/AddEdit
@onready var _blocked_rows: VBoxContainer = $Scroll/Lists/Blocked
@onready var _game_rows: VBoxContainer = $Scroll/Lists/Games
# One toggle button per friend, for "Nouvelle partie", in an HFlowContainer:
# it lines its children up left to right, wrapping onto a new line when the
# width runs out (like words in a paragraph).
@onready var _invitees: Container = $Scroll/Lists/Invitees
@onready var _invite_button: Button = $Scroll/Lists/InviteButton


func _ready() -> void:
	$BackButton.pressed.connect(back.emit)
	$NameForm/NameButton.pressed.connect(_on_name_chosen)
	# `text_changed` fires on every keystroke; the new text is ignored here
	# (`unbind(1)` drops that one argument, like a Python lambda *_).
	_filter_edit.text_changed.connect(_show_friends.unbind(1))
	$Scroll/Lists/AddRow/AddButton.pressed.connect(
		func() -> void: _act("add_friend", {"name": _add_edit.text.strip_edges()})
	)
	_invite_button.pressed.connect(
		func() -> void: _act("create_game", {"players": _invited_names()})
	)


# Shows the menu and goes online: the name prompt on a first visit, the
# error if the server can't be reached or refuses, else the lists.
func open() -> void:
	visible = true
	if not client.game_updated.is_connected(_on_game_updated):
		client.game_updated.connect(_on_game_updated)
	_status.text = "Connexion…"
	_name_form.visible = false
	_scroll.visible = false
	_show_connection(await client.connect_as())


# "Valider" on the name prompt: tries to come in under that name.
func _on_name_chosen() -> void:
	_show_connection(await client.connect_as(_name_edit.text.strip_edges()))


# After a hello: `error` "" means in, "unknown_key" means no name yet,
# anything else what went wrong (a refused name keeps the prompt up).
func _show_connection(error: String) -> void:
	_name_form.visible = error in ["unknown_key", "bad_name", "name_taken"]
	_scroll.visible = error == ""
	if error == "unknown_key":
		_status.text = "Ton nom de joueur :"
	elif error != "":
		_status.text = _ERRORS.get(error, error)
	else:
		_status.text = _name_line()
		await _refresh()


func _name_line() -> String:
	return "Ton nom : " + client.saved_name()


# A game of mine changed on the server: list again, if on screen.
func _on_game_updated(_game_id: String) -> void:
	if visible and _scroll.visible:
		await _refresh()


# Sends one request (add a friend, block, accept…), shows its error if
# refused, and lists everything again.
func _act(type: String, fields: Dictionary) -> void:
	var reply := await client.request(type, fields)
	_status.text = _ERRORS.get(reply["error"], reply["error"]) if reply.has("error") else _name_line()
	await _refresh()


# Asks the server for my friends and games, and rebuilds every list.
func _refresh() -> void:
	var friends := await client.request("list_friends")
	var games := await client.request("list_games")
	for reply in [friends, games]:
		if reply.has("error"):
			_status.text = _ERRORS.get(reply["error"], reply["error"])
			return
	_friends = friends["friends"]
	_show_friends()
	_show_blocked(friends["blocked"])
	_show_games(games["games"])
	_show_invitees()


# My friends matching the filter, "Max · en ligne", "Léa · mutuel" or just
# "Bob", each with "Retirer" and "Bloquer".
func _show_friends() -> void:
	_clear(_friend_rows)
	for friend in sorted_friends(_friends, _filter_edit.text):
		var friend_name: String = friend["name"]
		var state := "en ligne" if friend["online"] else "mutuel" if friend["mutual"] else ""
		var row := _row(_friend_rows, friend_name if state == "" else "%s · %s" % [friend_name, state])
		_button(row, "Retirer", _act.bind("remove_friend", {"name": friend_name}))
		_button(row, "Bloquer", _act.bind("block", {"name": friend_name}))


# "Bloqués :" and a row per name with "Débloquer"; nothing if none.
func _show_blocked(blocked: Array) -> void:
	_clear(_blocked_rows)
	if not blocked.is_empty():
		# A list title: `SectionLabel` (assets/theme.tres) is InkLabel with
		# space above, to set the lists apart.
		_row(_blocked_rows, "Bloqués :").get_child(0).theme_type_variation = &"SectionLabel"
	for blocked_name: String in blocked:
		_button(_row(_blocked_rows, blocked_name), "Débloquer", _act.bind("unblock", {"name": blocked_name}))


# A row per game (see `describe_game`): pressing it opens the game; an
# invitation can be accepted or declined instead, and the creator of a
# game still waiting for answers can start it with those who accepted.
func _show_games(games: Array) -> void:
	_clear(_game_rows)
	var me := client.saved_name()
	for game: Dictionary in games:
		var fields := {"game": game["game"]}
		if game["status"] == "invited":
			var row := _row(_game_rows, describe_game(game, me))
			_button(row, "Accepter", _act.bind("accept_invitation", fields))
			_button(row, "Refuser", _act.bind("decline_invitation", fields))
			continue
		var row := HBoxContainer.new()
		_game_rows.add_child(row)
		var open_button := _button(row, describe_game(game, me), game_opened.emit.bind(game["game"]))
		open_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		open_button.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		if game["status"] == "waiting" and game["creator"] == me:
			_button(row, "Commencer", _act.bind("start_game", fields))


# "Nouvelle partie": a toggle button per friend (pressed in = invited);
# "Inviter" only works with 1 to 3 of them pressed in. Friends already
# picked stay picked across refreshes (while still friends).
func _show_invitees() -> void:
	var picked := _invited_names()
	_clear(_invitees)
	for friend in sorted_friends(_friends, ""):
		var toggle := _button(_invitees, friend["name"], _update_invite_button)
		# A toggle button stays pressed in until pressed again (a checkbox
		# that looks like a button).
		toggle.toggle_mode = true
		toggle.button_pressed = picked.has(friend["name"])
	_update_invite_button()


func _update_invite_button() -> void:
	var count := _invited_names().size()
	_invite_button.disabled = count < 1 or count > OnlineClient.MAX_PLAYERS - 1


func _invited_names() -> Array[String]:
	var names: Array[String] = []
	for toggle: Button in _invitees.get_children():
		if toggle.button_pressed:
			names.append(toggle.text)
	return names


# Frees every child of `list` (its rows), at the end of this frame; taken
# out of `list` now, so they aren't counted with the new rows meanwhile.
func _clear(list: Node) -> void:
	for child in list.get_children():
		list.remove_child(child)
		child.queue_free()


# A new row at the end of `list`: `text` in ink, wrapping, taking the
# width the row's buttons leave.
func _row(list: Node, text: String) -> HBoxContainer:
	var row := HBoxContainer.new()
	list.add_child(row)
	var label := Label.new()
	label.theme_type_variation = &"InkLabel"
	label.text = text
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	row.add_child(label)
	return row


# A new button saying `text` at the end of `parent`, running `on_pressed`.
func _button(parent: Node, text: String, on_pressed: Callable) -> Button:
	var button := Button.new()
	button.text = text
	button.pressed.connect(on_pressed)
	parent.add_child(button)
	return button


# `friends` (from `list_friends`) whose name contains `filter`, case
# ignored: online first, then mutual, then by name, case ignored.
static func sorted_friends(friends: Array, filter: String) -> Array:
	# `filter` with a lambda keeps the items it says true for, like
	# Python's [f for f in friends if …]; `containsn` ignores case (and
	# finds no "" in anything, hence the first test).
	var kept := friends.filter(
		func(friend: Dictionary) -> bool: return filter == "" or friend["name"].containsn(filter)
	)
	# `sort_custom` sorts in place with a "comes before" function (like
	# C++'s std::sort comparator).
	kept.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if a["online"] != b["online"]:
			return a["online"]
		if a["mutual"] != b["mutual"]:
			return a["mutual"]
		return a["name"].naturalnocasecmp_to(b["name"]) < 0
	)
	return kept


# A `list_games` entry in a line, as seen by `me`: "Invitation de Max",
# "En attente de Léa, Zoé", "À toi de jouer · Max 12, Zoé 8", "Au tour de
# Zoé · …" or "Terminée · …".
static func describe_game(game: Dictionary, me: String) -> String:
	if game["status"] == "invited":
		return "Invitation de " + game["creator"]
	if game["status"] == "waiting":
		return "En attente de " + ", ".join(game["invited"])
	var players: Array = game["players"]
	var scores: Array[String] = []
	for i in range(players.size()):
		scores.append("%s %d" % [players[i], game["scores"][i]])
	var line := ", ".join(scores)
	if game["status"] == "finished":
		return "Terminée · " + line
	# JSON numbers are floats: int() to index with it.
	var current: String = players[int(game["current"])]
	return ("À toi de jouer · " if current == me else "Au tour de %s · " % current) + line
