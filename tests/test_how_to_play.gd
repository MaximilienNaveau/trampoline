# Plays every "Comment jouer" card once, sped up, runnable via:
#   godot4 --headless --path . --script tests/test_how_to_play.gd
# A card naming a missing tile, button or cell would stop there (a script
# error): each must reach its last step, its caption fitting two lines.
extends SceneTree

var _failures := 0
var _finished := false


func _check(condition: bool, message: String) -> void:
	if condition:
		print("PASS: ", message)
	else:
		print("FAIL: ", message)
		_failures += 1


func _initialize() -> void:
	root.content_scale_mode = Window.CONTENT_SCALE_MODE_DISABLED
	await process_frame
	# The phone's logical screen (see project.godot).
	root.size = Vector2i(480, 854)
	var main: Node = load("res://scenes/main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	var view: HowToPlayView = main._how_to_play
	view.show()
	await process_frame
	# Every timer and tween runs 20 times faster.
	Engine.time_scale = 20.0
	for card: Dictionary in HowToPlayCards.CARDS:
		var caption: String = card["caption"]
		view._caption.text = caption
		await process_frame
		_finished = false
		_play(view, card)
		var deadline := Time.get_ticks_msec() + 5000
		while not _finished and Time.get_ticks_msec() < deadline:
			await process_frame
		_check(_finished, "plays to its end: " + caption)
		_check(view._caption.get_line_count() <= 2, "...its caption on two lines at most")
	if _failures == 0:
		print("\nAll checks passed.")
	else:
		print("\n", _failures, " check(s) failed.")
	quit(1 if _failures > 0 else 0)


# Plays `card` from its start to its last step.
func _play(view: HowToPlayView, card: Dictionary) -> void:
	view._reset(card)
	for step: Dictionary in card["steps"]:
		# A step nobody knows does nothing and returns true: caught here.
		var known := ["word", "drag", "tap", "float", "discard", "end_turn", "box", "arrange"]
		known.append_array(["button", "reset", "wait", "tap_hand", "status", "bad", "scroll", "page"])
		if not known.any(func(key: String) -> bool: return step.has(key)):
			return
		if not await view._do(step, card, view._run):
			return
	_finished = true
