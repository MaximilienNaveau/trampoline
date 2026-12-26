# The cream card on the box lid (see box_lid.gd): the title, the tagline,
# and the start menu — "Reprendre une partie" (then the list of games in
# progress), "Jouer en ligne" (see online_menu.gd), how many players (then their names),
# "Jeu libre", the crosswords, "Comment jouer". It only reports what the
# player chose, through its signals; main.gd starts it.
#
# Purely a menu: it creates no game itself.
class_name StartCard
extends VBoxContainer

# A game for `names.size()` players, `names[i]` what player i entered
# (maybe empty: see main.gd's `_player_name`).
signal game_chosen(names: Array[String])
# Free play (`puzzle_index` -1), or crossword number `puzzle_index + 1`.
signal free_play_chosen(puzzle_index: int)
signal how_to_play_chosen
# A game in progress, from "Reprendre une partie"'s list, its file at
# `path` (see SaveGame.saved_games) — turn-based or free play.
signal saved_game_chosen(path: String)

# The bin on each row of the list of games, to delete that game.
# `preload` loads the file once, when this script itself is loaded.
const _BIN_ICON := preload("res://assets/textures/bin_icon.svg")

# Keeps the saved games the same on the online server (see backup.gd).
var _backup := Backup.new()
# How many players the count buttons picked, kept until the names are
# confirmed (see `_on_names_confirmed`).
var _player_count := 0

@onready var _start_menu: Control = $StartMenu
@onready var _name_entry: Control = $NameEntry
@onready var _resume_button: Button = $StartMenu/ResumeButton
@onready var _online_button: Button = $StartMenu/OnlineButton
# The list of games in progress, and the rows in it. The rows sit in a
# ScrollContainer: a Godot node showing a fixed-height window onto its
# child, scrolled by the wheel or by dragging a finger — so any number of
# games fits on the card (its height is set in scenes/main.tscn).
@onready var _saved_games: Control = $SavedGames
@onready var _saved_scroll: ScrollContainer = $SavedGames/Scroll
@onready var _saved_list: VBoxContainer = $SavedGames/Scroll/List
# Whether they are backed up online, or how to have them be.
@onready var _backup_label: Label = $SavedGames/BackupLabel
# "Jouer en ligne": friends and games on the server (see online_menu.gd).
@onready var _online: OnlineMenu = $Online
# The 4 name fields, indexed 0..3 to match player_id — only the first
# `_player_count` of them are shown (see `_on_player_count_chosen`).
@onready var _name_edits: Array[LineEdit] = [
	$NameEntry/Name1Edit,
	$NameEntry/Name2Edit,
	$NameEntry/Name3Edit,
	$NameEntry/Name4Edit,
]


func _ready() -> void:
	_backup.synced.connect(_on_synced)
	add_child(_backup)
	# `Callable.bind(n)` hands the same method one extra fixed argument per
	# button (n itself), rather than four near-identical handlers.
	for count in range(1, 5):
		get_node("StartMenu/Players/Button%d" % count).pressed.connect(
			_on_player_count_chosen.bind(count)
		)
	$NameEntry/Buttons/StartButton.pressed.connect(_on_names_confirmed)
	$NameEntry/Buttons/BackButton.pressed.connect(show_menu)
	_resume_button.pressed.connect(_show_saved_games)
	$StartMenu/HowToPlayButton.pressed.connect(how_to_play_chosen.emit)
	$SavedGames/BackButton.pressed.connect(show_menu)
	_online_button.pressed.connect(show_online)
	_online.back.connect(show_menu)
	$StartMenu/FreePlayButton.pressed.connect(free_play_chosen.emit.bind(-1))
	# The 10 crossword buttons, each reporting its index in
	# CrosswordPuzzles.PUZZLES (see crossword_puzzles.gd).
	for i in range(CrosswordPuzzles.PUZZLES.size()):
		get_node("StartMenu/CrosswordGrid/CrosswordPuzzle%dButton" % (i + 1)).pressed.connect(
			free_play_chosen.emit.bind(i)
		)


# Shows the title and the start menu: "Reprendre une partie" only while
# a game is in progress; the crosswords already solved marked (cream,
# framed in green: the theme's DoneButton). The green buttons below
# "Reprendre une partie" always start a new game.
func show_menu() -> void:
	for node: Control in [$Title, $Tagline, _start_menu]:
		node.visible = true
	_name_entry.visible = false
	_saved_games.visible = false
	_online.visible = false
	_resume_button.visible = not SaveGame.saved_games().is_empty()
	var solved := SaveGame.solved_crosswords()
	for i in range(CrosswordPuzzles.PUZZLES.size()):
		var button: Button = get_node("StartMenu/CrosswordGrid/CrosswordPuzzle%dButton" % (i + 1))
		button.theme_type_variation = &"DoneButton" if solved.has(i) else &""
	_show_waiting_games()
	_sync_saves()


# At the menu, no game is open: the saved ones may be brought up to date.
func _sync_saves() -> void:
	# Set by main.gd after `_ready`, hence not there.
	_backup.client = _online.client
	_backup.at_menu = true
	_backup.sync()


# Games may have come from the server, or gone: shown, whichever part of the
# menu is up.
func _on_synced() -> void:
	if not _backup.at_menu:
		return
	_resume_button.visible = not SaveGame.saved_games().is_empty()
	if _saved_games.visible:
		var scrolled := _saved_scroll.scroll_vertical
		_show_saved_games()
		_saved_scroll.scroll_vertical = scrolled


# "Jouer en ligne" turns orange and counts the online games waiting on me
# (my turn, or an invitation: see OnlineMenu.waiting_on_me) — only for a
# player who has a name on the server, so nobody else goes online for it.
# Asked again whenever the start menu shows, the server says a game
# changed (see `_on_game_updated`) or the app comes back to the front.
func _show_waiting_games() -> void:
	var client := _online.client
	if client == null or client.saved_name() == "":
		return
	if not client.game_updated.is_connected(_on_game_updated):
		client.game_updated.connect(_on_game_updated)
	var count := 0
	# Unreachable or refused: shown as nothing waiting.
	if await client.connect_as() == "":
		var listed := await client.request("list_games")
		count = OnlineMenu.waiting_on_me(listed.get("games", []), client.saved_name())
	_online_button.text = "Jouer en ligne" if count == 0 else "Jouer en ligne · à toi (%d)" % count
	_online_button.theme_type_variation = &"PrimaryButton" if count > 0 else &""


# The server pushed a change to one of my games: counted again, if the
# start menu is what's showing.
func _on_game_updated(_game_id: String) -> void:
	if _start_menu.visible:
		_show_waiting_games()


# Godot calls `_notification` with engine events; APPLICATION_RESUMED is
# the app coming back to the front (Android), when a game may have moved.
func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_RESUMED and _start_menu.visible:
		_show_waiting_games()
		_sync_saves()


# Android's back (see main.gd's `_go_back`): one step back towards the
# start menu — a page of "Jouer en ligne" (see OnlineMenu.go_back), the
# saved games or the names back to the start menu. False on the start
# menu itself: nothing left to close.
func go_back() -> bool:
	if _online.visible:
		_online.go_back()
	elif _start_menu.visible:
		return false
	else:
		show_menu()
	return true


# Hides it all, as the lid opens on a game.
func close() -> void:
	_backup.at_menu = false
	for node: Control in [$Title, $Tagline, _start_menu, _name_entry, _saved_games, _online]:
		node.visible = false


# "Reprendre une partie": the games in progress, played last first, one
# row each — a button to carry on with it, saying when it was last played
# and what it is (see `_describe`), and a bin to delete it.
func _show_saved_games() -> void:
	_start_menu.visible = false
	_saved_games.visible = true
	for row in _saved_list.get_children():
		row.queue_free()
	var games := SaveGame.saved_games()
	if games.is_empty():
		show_menu()
		return
	_backup_label.text = _backup.status()
	# Back to the top: the game played last first.
	_saved_scroll.scroll_vertical = 0
	for game in games:
		var row := HBoxContainer.new()
		_saved_list.add_child(row)
		var load_button := Button.new()
		load_button.text = _describe(game)
		load_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		load_button.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		load_button.pressed.connect(saved_game_chosen.emit.bind(game["path"]))
		row.add_child(load_button)
		var delete_button := Button.new()
		delete_button.icon = _BIN_ICON
		# What a screen reader says for this icon-only button.
		delete_button.accessibility_name = "Supprimer cette partie"
		delete_button.pressed.connect(_delete_saved_game.bind(game["path"]))
		row.add_child(delete_button)


# "Jouer en ligne": the online menu instead of the start menu. Also how main.gd
# comes back from an online game.
func show_online() -> void:
	_start_menu.visible = false
	_online.open()
	_sync_saves()


# Deletes the game saved at `path`, and lists the others again.
func _delete_saved_game(path: String) -> void:
	DirAccess.remove_absolute(path)
	_show_saved_games()
	_sync_saves()


# One game in progress (see SaveGame.saved_games) in a line: when it was
# last played, in local time — "05/11 14:30" — then "Jeu libre", "Mots
# croisés n° 3", or each player's points (alone, just the points).
static func _describe(game: Dictionary) -> String:
	# The system's time zone, as minutes ahead of UTC (`bias`).
	var local: int = game["time"] + Time.get_time_zone_from_system()["bias"] * 60
	var date := Time.get_datetime_dict_from_unix_time(local)
	var when := "%02d/%02d %02d:%02d" % [date["day"], date["month"], date["hour"], date["minute"]]
	if game["kind"] == "free_play":
		var index: int = game["puzzle_index"]
		return "%s · %s" % [when, "Jeu libre" if index < 0 else "Mots croisés n° %d" % (index + 1)]
	return "%s · %s" % [when, _describe_players(game)]


# A turn-based game's players and points (a SaveGame.summary): "Alice 45,
# Bruno 30", or, alone, "Seul · 77 pts".
static func _describe_players(game: Dictionary) -> String:
	var names: Array = game["names"]
	var scores: Array = game["scores"]
	if names.size() == 1:
		return "Seul · %d pts" % scores[0]
	var players: Array[String] = []
	for i in range(names.size()):
		var player_name: String = names[i] if names[i] != "" else "Joueur %d" % (i + 1)
		players.append("%s %d" % [player_name, scores[i]])
	return ", ".join(players)


# A player-count button: shows the name fields, exactly `count` of them.
func _on_player_count_chosen(count: int) -> void:
	_player_count = count
	_start_menu.visible = false
	_name_entry.visible = true
	for i in range(_name_edits.size()):
		_name_edits[i].visible = i < count
		_name_edits[i].text = ""


# "Commencer": the names entered, trimmed of spaces.
func _on_names_confirmed() -> void:
	var names: Array[String] = []
	for i in range(_player_count):
		names.append(_name_edits[i].text.strip_edges())
	game_chosen.emit(names)
