# The floating message over the header: why a turn can't end yet, or an
# online error. It fades in, stays 4 seconds, then fades out on its own —
# a notification, not a status line that stays until cleared.
#
# In main.tscn it is a direct child of Main (not inside Layout), so it
# draws OVER the header instead of pushing the board down. Its `z_index`
# (1, 0 by default) draws it over the nodes declared after it too — the
# box lid, the end screen — so an online error shows wherever it happens.
# Its `mouse_filter` is "ignore" (2): taps go through it to the buttons
# underneath, since a message only to be read must never swallow a tap.
class_name EndTurnBanner
extends PanelContainer

# How long it takes to fade in or out: snapping straight to full opacity
# read as too abrupt for something popping up over the header.
const _FADE_SECONDS := 0.25
const _SHOWN_SECONDS := 4.0

# Counts the 4 seconds (a Timer node: see turn_timer_label.gd).
var _timer := Timer.new()

@onready var _text: Label = $Text


func _ready() -> void:
	_timer.wait_time = _SHOWN_SECONDS
	_timer.one_shot = true
	_timer.timeout.connect(_fade_out)
	add_child(_timer)


# Shows `text` for 4 seconds; "" fades out what's showing now.
func say(text: String) -> void:
	_text.text = text
	_timer.stop()
	if text == "":
		_fade_out()
		return
	visible = true
	modulate.a = 0.0
	# `create_tween()` hands back a fresh Tween — Godot's way of animating a
	# property smoothly over time instead of jumping straight to the target
	# value; `tween_property` says WHICH property (here, the banner's own
	# alpha/transparency), to WHAT value, over how many seconds.
	create_tween().tween_property(self, "modulate:a", 1.0, _FADE_SECONDS)
	_timer.start()


# The message for a refused `end_turn()`: names the invalid word(s) (see
# game_session.gd's `invalid_words`), explains a broken single-row/
# single-word turn (see `invalid_cells`) and/or emptied cells (see
# `emptied_cells`) rather than just saying "no". Several can be true at
# once, so each gets its own line rather than one crowding the others out.
static func refused_turn_text(session: GameSession) -> String:
	var messages: Array[String] = []

	var words: Array[String] = []
	var misplaced := false
	for entry in session.invalid_words():
		if entry["misplaced"]:
			misplaced = true
		else:
			words.append(entry["word"])
	if misplaced:
		messages.append("Les mots commencent à la première colonne.")
	if words.size() == 1:
		messages.append("Mot invalide : %s" % words[0])
	elif words.size() > 1:
		messages.append("Mots invalides : %s" % ", ".join(words))

	if not session.invalid_cells().is_empty():
		messages.append(
			"Les lettres ajoutées ce tour doivent former un seul mot, sur une seule ligne."
		)

	# Cells left empty that held a letter when the turn began (framed in
	# red on the board, see GameSession.emptied_cells).
	if not session.emptied_cells().is_empty():
		messages.append("Une case remplie au début du tour doit l'être encore à la fin.")

	return "\n".join(messages)


# Animates the alpha back down to 0, then hides it only once that's done,
# so a still-fading banner doesn't just vanish mid-fade.
func _fade_out() -> void:
	if not visible:
		return
	var tween := create_tween()
	tween.tween_property(self, "modulate:a", 0.0, _FADE_SECONDS)
	tween.tween_callback(func() -> void: visible = false)
