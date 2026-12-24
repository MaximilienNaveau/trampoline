# The header's optional 3-minute turn countdown ("2:41", then "Temps
# écoulé !" in red), switched on in the ☰ menu. It's the RULES.md "soft"
# limit: a reminder, nothing is forced when it runs out.
class_name TurnTimerLabel
extends Label

const _TURN_SECONDS := 180.0
const _OVER_COLOR := Color(0.96, 0.4, 0.4, 1)

# Switched by the ☰ menu's toggle: off hides the countdown rather than
# leaving a stale number on screen.
var enabled := false:
	set(value):
		enabled = value
		if not enabled:
			stop(true)

# A Timer is a node that counts down on its own and can be asked
# `time_left`; one-shot, it stops at zero instead of starting over.
var _timer := Timer.new()


func _ready() -> void:
	_timer.wait_time = _TURN_SECONDS
	_timer.one_shot = true
	add_child(_timer)


# Starts the 3 minutes from the top, if switched on; `shown` false (online,
# someone else's turn) counts without showing it.
func restart(shown: bool) -> void:
	if not enabled:
		return
	visible = shown
	_timer.start()


# Stops counting (the handoff screen, the end of the game); `hidden` also
# hides it (switched off, or back to the start menu).
func stop(hidden := false) -> void:
	_timer.stop()
	if hidden:
		visible = false


# Runs every frame (defining `_process` is all a node needs to opt in):
# shows the time left. A stopped Timer's `time_left` reads 0.
func _process(_delta: float) -> void:
	if not enabled:
		return
	var seconds_left := int(ceil(_timer.time_left))
	if seconds_left > 0:
		remove_theme_color_override("font_color")
		text = "%d:%02d" % [seconds_left / 60, seconds_left % 60]
	else:
		add_theme_color_override("font_color", _OVER_COLOR)
		text = "Temps écoulé !"
