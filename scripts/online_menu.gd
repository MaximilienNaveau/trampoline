# "Jouer en ligne", on the start card (see start_card.gd), in five pages (see
# doc/specs/2026-12-24-online-menu-pages-design.md): my games, a new game
# (its players, then OK), a friend picker for it, my friends to remove,
# block or unblock and my devices, and a code to type to come in under an
# account that exists already. The talking is OnlineClient's job (see
# online_client.gd); this only shows its answers and sends what the player
# picks. Opening a game is main.gd's, told through `game_opened`.
class_name OnlineMenu
extends VBoxContainer

# A game row was pressed: open that game.
signal game_opened(game_id: String)
# "Retour" on the games page: back to the start menu.
signal back

# What the player reads for the server's error codes; any other code is
# shown as it is.
const _ERRORS := {
	"unknown_name": "Aucun joueur de ce nom.",
	"bad_name": "Nom invalide : 2 à 20 lettres, chiffres, espaces ou tirets.",
	"name_taken": "Ce nom est déjà pris.",
	"update_required": "Mets le jeu à jour pour jouer en ligne.",
	"unreachable": "Connexion impossible.",
	"not_friend": "Un des joueurs ne peut plus être invité.",
	"too_many_games": "Trop de parties en cours.",
	"too_many_invites": "Trop d'invitations aujourd'hui.",
	"too_many_adds": "Trop d'amis ajoutés aujourd'hui.",
	"unknown_game": "Cette partie n'existe plus.",
	"too_few_players": "Personne n'a encore accepté.",
	"not_creator": "Seul le créateur peut commencer la partie.",
	"started": "La partie a déjà commencé.",
	"not_playing": "Cette partie n'est pas en cours.",
	"not_your_turn": "Ce n'est pas ton tour.",
	"turn_refused": "Tour refusé par le serveur.",
	"revoked": "Ce compte a été désactivé.",
	"too_many_accounts": "Trop de nouveaux joueurs aujourd'hui, réessaie demain.",
	"bad_request": "Demande refusée par le serveur.",
	"not_hello": "Connexion impossible.",
	"too_many_saves": "Trop de parties en cours : supprimes-en.",
	"bad_code": "Code faux, déjà utilisé ou trop ancien.",
	# Only once I had a name: without one, the name is asked for instead.
	"unknown_key": "Cet appareil a été déconnecté de ton compte.",
}

# The bin on a game's row (the same as the saved games', see start_card.gd).
const _BIN_ICON := preload("res://assets/textures/bin_icon.svg")

# Set by main.gd before `open` is called.
var client: OnlineClient

# My friends, as `list_friends` last sent them (see `_refresh`).
var _friends: Array = []
# The names picked for the new game so far (page "Nouvelle partie").
var _invited: Array = []
# The game the bin asked about, ended if the dialog is confirmed.
var _ending := ""
# True while the new game is being asked for: "OK" stays disabled.
var _creating := false

# The status line: my name, or what went wrong.
@onready var _status: Label = $Status
# Asked once, the first time this device goes online.
@onready var _name_form: Control = $NameForm
@onready var _name_edit: LineEdit = $NameForm/Row/NameEdit
# The five pages; one shows at a time (see `_show_page`).
@onready var _games_page: Control = $Games
@onready var _new_game_page: Control = $NewGame
@onready var _picker_page: Control = $Picker
@onready var _manage_page: Control = $Manage
@onready var _code_page: Control = $Code
@onready var _code_edit: LineEdit = $Code/Row/CodeEdit
@onready var _code_button: Button = $Code/Row/CodeOkButton
@onready var _add_device_button: Button = $Manage/AddDeviceButton
@onready var _game_rows: VBoxContainer = $Games/Scroll/Rows
@onready var _player_rows: VBoxContainer = $NewGame/Players
@onready var _plus_button: Button = $NewGame/PlusButton
@onready var _filter_edit: LineEdit = $Picker/FilterEdit
@onready var _pick_rows: VBoxContainer = $Picker/Scroll/Rows
@onready var _add_button: Button = $Picker/AddButton
@onready var _friend_rows: VBoxContainer = $Manage/Scroll/Lists/Friends
@onready var _blocked_rows: VBoxContainer = $Manage/Scroll/Lists/Blocked
# "Retour" (or "Annuler"): where it leads depends on the page.
@onready var _back_button: Button = $Bottom/BackButton
@onready var _ok_button: Button = $Bottom/OkButton
# "Arrêter cette partie pour tout le monde ?" before a bin's `end_game`. A
# ConfirmationDialog is a small popup window with OK and Cancel buttons; it
# isn't laid out by the VBoxContainer it sits in.
@onready var _end_dialog: ConfirmationDialog = $EndGameDialog
# The same, before my other devices are shut out.
@onready var _unlink_dialog: ConfirmationDialog = $UnlinkDialog


func _ready() -> void:
	_back_button.pressed.connect(go_back)
	_ok_button.pressed.connect(_create_game)
	_end_dialog.confirmed.connect(func() -> void: _act("end_game", {"game": _ending}))
	$NameForm/Row/NameButton.pressed.connect(_on_name_chosen)
	# `text_submitted`: Enter pressed in a LineEdit (the text is ignored).
	_name_edit.text_submitted.connect(_on_name_chosen.unbind(1))
	$NameForm/CodeButton.pressed.connect(_open_code_page)
	$Manage/CodeButton.pressed.connect(_open_code_page)
	_code_button.pressed.connect(_on_code_typed)
	_code_edit.text_submitted.connect(_on_code_typed.unbind(1))
	_add_device_button.pressed.connect(_add_device)
	$Manage/UnlinkButton.pressed.connect(_unlink_dialog.popup_centered)
	_unlink_dialog.confirmed.connect(_act.bind("unlink_others", {}))
	_filter_edit.text_submitted.connect(_on_filter_submitted.unbind(1))
	$Games/NewGameButton.pressed.connect(_start_new_game)
	$Games/ManageButton.pressed.connect(_show_page.bind(_manage_page))
	_plus_button.pressed.connect(_open_picker)
	# `text_changed` fires on every keystroke; the new text is ignored here
	# (`unbind(1)` drops that one argument, like a Python lambda *_).
	_filter_edit.text_changed.connect(_show_picker.unbind(1))
	_add_button.pressed.connect(
		func() -> void: _act("add_friend", {"name": _filter_edit.text.strip_edges()}, _add_button)
	)


# Enter in the filter: "Ajouter", when it is offered and not already sent.
func _on_filter_submitted() -> void:
	if _add_button.visible and not _add_button.disabled:
		_add_button.pressed.emit()


# Shows the menu on its games page and goes online: the name prompt on a
# first visit, the error if the server can't be reached or refuses.
func open() -> void:
	visible = true
	if not client.game_updated.is_connected(_on_game_updated):
		client.game_updated.connect(_on_game_updated)
		# Lists again (which reconnects): pushes may have been missed.
		client.disconnected.connect(_on_game_updated.bind(""))
	_show_status("Connexion…")
	_name_form.visible = false
	_show_page(null)
	_show_connection(await client.connect_as())


# Shows `page` (null: none, while connecting or asking a name) and the
# bottom buttons that go with it.
func _show_page(page: Control) -> void:
	for each: Control in [_games_page, _new_game_page, _picker_page, _manage_page, _code_page]:
		each.visible = each == page
	_back_button.text = "Annuler" if page == _new_game_page else "Retour"
	_ok_button.visible = page == _new_game_page


# Godot calls `_notification` for engine-wide events: this one when the app
# returns to the foreground (on Android), maybe after missing pushes.
func _notification(what: int) -> void:
	# `client` check: only once `open` has been used. With no name yet too:
	# a first connection that failed is tried again (see `_on_game_updated`).
	if what == NOTIFICATION_APPLICATION_RESUMED and client != null:
		_on_game_updated("")


# "Retour"/"Annuler", and Android's back (see StartCard.go_back): the
# picker leads back to the new game, the code to where it was opened from
# (the name prompt if I have no account), the other pages to the games, and
# the games page (or no page: the name prompt, an error) out of "Jouer en
# ligne". Back with a question open just closes it.
func go_back() -> void:
	if _end_dialog.visible:
		_end_dialog.hide()
	elif _unlink_dialog.visible:
		_unlink_dialog.hide()
	elif _code_page.visible:
		if client.saved_name() == "":
			_show_page(null)
			_show_connection("unknown_key")
		else:
			_show_status(_name_line())
			_show_page(_manage_page)
	elif _picker_page.visible:
		_show_new_game()
	elif _new_game_page.visible or _manage_page.visible:
		_show_page(_games_page)
	else:
		back.emit()


# "Valider" on the name prompt: tries to come in under that name.
func _on_name_chosen() -> void:
	_show_connection(await client.connect_as(_name_edit.text.strip_edges()))


# "J'ai déjà un compte" on the name prompt, "J'ai un code" on the friends
# page: the page to type a code on.
func _open_code_page() -> void:
	var hint := "Le code vient de ton autre appareil : "
	hint += "Jouer en ligne, Amis et appareils, Ajouter un appareil."
	if client.saved_name() != "":
		hint += "\nCet appareil quittera le compte « %s » et ses parties." % client.saved_name()
	$Code/Hint.text = hint
	_code_edit.text = ""
	_name_form.visible = false
	_show_status("Relier cet appareil à un compte")
	_show_page(_code_page)


# "Valider" on the code page: in under the code's account, or why not (the
# page stays, to try again).
func _on_code_typed() -> void:
	# Enter pressed again while the first try is on its way.
	if _code_button.disabled:
		return
	_code_button.disabled = true
	var error := await client.use_code(_code_edit.text)
	_code_button.disabled = false
	if error == "":
		_show_connection("")
	else:
		_show_error(error)


# "Ajouter un appareil": a new code, shown on the status line.
func _add_device() -> void:
	_add_device_button.disabled = true
	var reply := await client.request("create_code")
	_add_device_button.disabled = false
	if reply.has("error"):
		_show_error(reply["error"])
	else:
		var how := "Sur l'autre appareil : Jouer en ligne, J'ai déjà un compte, puis"
		_show_status("%s\n%s\n(10 minutes, une seule fois)" % [how, reply["code"]])


# After a hello: `error` "" means in, "unknown_key" means no name yet,
# anything else what went wrong (a refused name keeps the prompt up).
func _show_connection(error: String) -> void:
	_name_form.visible = error in ["unknown_key", "bad_name", "name_taken"]
	if error == "unknown_key" and client.saved_name() != "":
		# Shut out from another device: a new name, or a code to come back.
		_show_error(error)
	elif error == "unknown_key":
		_show_status("Ton nom de joueur :")
	elif error != "":
		_show_error(error)
	else:
		_show_status(_name_line())
		_show_page(_games_page)
		await _refresh()


# While main.gd fetches the game picked in the list.
func show_loading() -> void:
	_show_status("Chargement…")


# The fetch is over: my name again, or the server's `error` code.
func show_loaded(error: String) -> void:
	if error == "":
		_show_status(_name_line())
	else:
		_show_error(error)


# The status line in ink: my name, or what is going on.
func _show_status(text: String) -> void:
	_status.theme_type_variation = &"InkLabel"
	_status.text = text


# The status line in red (`ErrorLabel`, assets/theme.tres): what the server
# code `error` means, or the code itself if unknown.
func _show_error(error: String) -> void:
	_status.theme_type_variation = &"ErrorLabel"
	_status.text = error_text(error)


# What the player reads for the server code `code`, or the code itself if
# unknown. Static: main.gd uses it too, for errors met during a game.
static func error_text(code: String) -> String:
	return _ERRORS.get(code, code)


func _name_line() -> String:
	return "Ton nom : " + client.saved_name()


# A game of mine changed on the server, or the app is back from the
# background: list again, if on screen. No page shown means the connection
# had failed (see `_show_connection`): it is tried again from the start.
func _on_game_updated(_game_id: String) -> void:
	if not visible or _name_form.visible or _code_page.visible:
		return
	var pages: Array[Control] = [_games_page, _new_game_page, _picker_page, _manage_page]
	if pages.any(func(page: Control) -> bool: return page.visible):
		await _refresh()
	else:
		_show_connection(await client.connect_as())


# Sends one request (add a friend, block, accept…), shows its error if
# refused, and lists everything again. Returns whether it was accepted.
# `button`, the one pressed, is disabled meanwhile: no sending twice.
func _act(type: String, fields: Dictionary, button: Button = null) -> bool:
	if button != null:
		button.disabled = true
	var reply := await client.request(type, fields)
	if reply.has("error"):
		_show_error(reply["error"])
	else:
		_show_status(_name_line())
	await _refresh()
	# A row's button is usually gone by now, its row rebuilt.
	if is_instance_valid(button):
		button.disabled = false
	return not reply.has("error")


# Asks the server for my friends and games, and rebuilds every list.
func _refresh() -> void:
	var friends := await client.request("list_friends")
	var games := await client.request("list_games")
	for reply in [friends, games]:
		if reply.has("error"):
			_show_error(reply["error"])
			return
	_friends = friends["friends"]
	# A picked friend who is no longer one (removed, gone) leaves the game.
	var names := _friends.map(func(friend: Dictionary) -> String: return friend["name"])
	_invited = _invited.filter(func(invited: String) -> bool: return names.has(invited))
	_show_games(games["games"])
	_show_players()
	_show_picker()
	_show_friends()
	_show_blocked(friends["blocked"])


# "Nouvelle partie" on the games page: an empty game, just me so far.
func _start_new_game() -> void:
	_invited.clear()
	_show_new_game()


func _show_new_game() -> void:
	_show_players()
	_show_page(_new_game_page)


# Me, then each friend picked with "−" to take them out; "+" while fewer
# than 3 are in (4 players at most), "OK" once at least one is.
func _show_players() -> void:
	_clear(_player_rows)
	_row(_player_rows, client.saved_name() + " (toi)")
	for invited: String in _invited:
		_button(
			_row(_player_rows, invited),
			"−",
			func() -> void:
				_invited.erase(invited)
				_show_players()
		)
	_plus_button.visible = _invited.size() < OnlineClient.MAX_PLAYERS - 1
	_ok_button.disabled = _invited.is_empty() or _creating


# "OK": asks the server for the game. Accepted, back to the games, where
# it waits for answers; refused, the page stays as it was, with why.
func _create_game() -> void:
	_creating = true
	_ok_button.disabled = true
	var accepted := await _act("create_game", {"players": _invited})
	_creating = false
	if accepted:
		_invited.clear()
		_show_page(_games_page)
	else:
		_ok_button.disabled = _invited.is_empty()


# "+": the picker, with an empty filter.
func _open_picker() -> void:
	_filter_edit.text = ""
	_show_picker()
	_show_page(_picker_page)


# My friends matching the filter and not picked yet; pressing one picks
# them and goes back to the new game. "Ajouter « … »" when the filter
# names no friend exactly (see `offers_add`).
func _show_picker() -> void:
	_clear(_pick_rows)
	for friend in pickable_friends(_friends, _invited, _filter_edit.text):
		var friend_name: String = friend["name"]
		var pick := _button(
			_pick_rows,
			_friend_line(friend),
			func() -> void:
				_invited.append(friend_name)
				_show_new_game()
		)
		pick.alignment = HORIZONTAL_ALIGNMENT_LEFT
	var typed := _filter_edit.text.strip_edges()
	_add_button.visible = offers_add(_friends, typed)
	_add_button.text = "Ajouter « %s »" % typed


# "Léa · en ligne", "Léa · mutuel" or just "Bob".
func _friend_line(friend: Dictionary) -> String:
	var state := "en ligne" if friend["online"] else "mutuel" if friend["mutual"] else ""
	return friend["name"] if state == "" else "%s · %s" % [friend["name"], state]


# "Amis et appareils": every friend, each with "Retirer" and "Bloquer".
func _show_friends() -> void:
	_clear(_friend_rows)
	for friend in sorted_friends(_friends, ""):
		var friend_name: String = friend["name"]
		var row := _row(_friend_rows, _friend_line(friend))
		_action_button(row, "Retirer", "remove_friend", {"name": friend_name})
		_action_button(row, "Bloquer", "block", {"name": friend_name})


# "Bloqués :" and a row per name with "Débloquer"; nothing if none.
func _show_blocked(blocked: Array) -> void:
	_clear(_blocked_rows)
	if not blocked.is_empty():
		# A list title: `SectionLabel` (assets/theme.tres) is InkLabel with
		# space above, to set the lists apart.
		_row(_blocked_rows, "Bloqués :").get_child(0).theme_type_variation = &"SectionLabel"
	for blocked_name: String in blocked:
		_action_button(
			_row(_blocked_rows, blocked_name), "Débloquer", "unblock", {"name": blocked_name}
		)


# A row per game (see `describe_game`), invitations first, finished last: pressing a
# row opens the game. An invitation is accepted or declined instead; a
# game still waiting for answers has no board to open, and its creator can
# start it with those who accepted.
func _show_games(games: Array) -> void:
	_clear(_game_rows)
	var me := client.saved_name()
	var invitations := games.filter(
		func(game: Dictionary) -> bool: return game["status"] == "invited"
	)
	var finished := games.filter(
		func(game: Dictionary) -> bool: return game["status"] == "finished"
	)
	var others := games.filter(
		func(game: Dictionary) -> bool: return not game["status"] in ["invited", "finished"]
	)
	for game: Dictionary in invitations + others + finished:
		var fields := {"game": game["game"]}
		if game["status"] == "invited":
			var answers := HBoxContainer.new()
			answers.alignment = BoxContainer.ALIGNMENT_CENTER
			_box(_game_rows, describe_game(game, me)).add_child(answers)
			_action_button(answers, "Accepter", "accept_invitation", fields)
			_action_button(answers, "Refuser", "decline_invitation", fields)
			continue
		# A finished game is only its final scores and when the server
		# deletes it, greyed out (`modulate` tints a node and its children;
		# alpha 0.5 = half see-through).
		if game["status"] == "finished":
			_row(_game_rows, describe_game(game, me)).modulate.a = 0.5
			continue
		var row: HBoxContainer
		if game["status"] == "waiting":
			var lines := _box(_game_rows, describe_game(game, me))
			row = lines.get_parent().get_parent()
			if game["creator"] == me:
				var start := _action_button(lines, "Commencer", "start_game", fields)
				start.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		else:
			row = HBoxContainer.new()
			_game_rows.add_child(row)
			var open_button := _button(
				row, describe_game(game, me), game_opened.emit.bind(game["game"])
			)
			open_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			open_button.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		# The bin: any player may end a game for everyone, once confirmed.
		var bin := _button(row, "", _confirm_end.bind(game["game"]))
		bin.icon = _BIN_ICON
		# What a screen reader says for this icon-only button.
		bin.accessibility_name = "Arrêter cette partie"
		# Centred beside a taller box rather than stretched along it.
		bin.size_flags_vertical = Control.SIZE_SHRINK_CENTER


# A new row at the end of `list` holding one outlined box (`RowBox`,
# assets/theme.tres: a PanelContainer draws its style behind its one child,
# sized to fit it) with `text` centred in ink. Returns the box's column, for
# the buttons that go under the text.
func _box(list: Node, text: String) -> VBoxContainer:
	var row := HBoxContainer.new()
	list.add_child(row)
	var box := PanelContainer.new()
	box.theme_type_variation = &"RowBox"
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(box)
	var lines := VBoxContainer.new()
	box.add_child(lines)
	var label := _row(lines, text).get_child(0) as Label
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	return lines


# The bin on game `game_id`'s row: asks before ending it for everyone.
func _confirm_end(game_id: String) -> void:
	_ending = game_id
	_end_dialog.popup_centered()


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


# A button that sends request `type` (see `_act`), which it is given to.
func _action_button(parent: Node, text: String, type: String, fields: Dictionary) -> Button:
	var button := Button.new()
	button.text = text
	button.pressed.connect(_act.bind(type, fields, button))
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
	kept.sort_custom(
		func(a: Dictionary, b: Dictionary) -> bool:
			if a["online"] != b["online"]:
				return a["online"]
			if a["mutual"] != b["mutual"]:
				return a["mutual"]
			return a["name"].naturalnocasecmp_to(b["name"]) < 0
	)
	return kept


# The picker's list: `friends` matching `filter` (see `sorted_friends`),
# minus those already in `invited`.
static func pickable_friends(friends: Array, invited: Array, filter: String) -> Array:
	return sorted_friends(friends, filter).filter(
		func(friend: Dictionary) -> bool: return not invited.has(friend["name"])
	)


# Whether the picker offers "Ajouter « typed »": something is typed and no
# friend has exactly that name (case ignored, as the server's names are).
static func offers_add(friends: Array, typed: String) -> bool:
	return (
		typed != ""
		and not friends.any(
			func(friend: Dictionary) -> bool: return friend["name"].nocasecmp_to(typed) == 0
		)
	)


# How many of `games` (from `list_games`) wait on `me`: an invitation to
# answer, or a game where it's my turn. "Jouer en ligne" shows it on the
# start menu (see start_card.gd).
static func waiting_on_me(games: Array, me: String) -> int:
	var count := 0
	for game: Dictionary in games:
		# JSON numbers are floats: int() to index with "current".
		var mine: bool = game["status"] == "playing" and game["players"][int(game["current"])] == me
		if game["status"] == "invited" or mine:
			count += 1
	return count


# A `list_games` entry in a line, as seen by `me`: "Invitation de Max",
# "En attente de Léa, Zoé", "À toi de jouer · Max 12, Zoé 8", "Au tour de
# Zoé · …" or "Terminée · … · supprimée dans 12 jours" (`now`: the time
# in seconds since 1970, a parameter so tests can fix it).
static func describe_game(
	game: Dictionary, me: String, now: float = Time.get_unix_time_from_system()
) -> String:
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
		# Nothing changes a game once it has ended, so `updated_at` is when;
		# the days left are rounded up (`ceili`), so never "dans 0 jours".
		var days := maxi(
			1, ceili((game["updated_at"] + OnlineClient.KEEP_FINISHED_SECONDS - now) / 86400.0)
		)
		return "Terminée · %s · supprimée dans %d jour%s" % [line, days, "s" if days > 1 else ""]
	# JSON numbers are floats: int() to index with it.
	var current: String = players[int(game["current"])]
	return ("À toi de jouer · " if current == me else "Au tour de %s · " % current) + line
