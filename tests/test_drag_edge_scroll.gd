# Standalone checks for drag_steady_scroll.gd, runnable via:
#   godot4 --headless --path . --script tests/test_drag_edge_scroll.gd
# See tests/test_tiles.gd for why this isn't a test-framework addon.
#
# A page taller than its ScrollContainer, a drag started by script
# (`force_drag`, what a picked-up tile does, see tile_panel.gd) and fake
# mouse moves (`push_input`, which is how Godot hands real ones over):
# the page must hold still mid-screen, and scroll near its edges.
extends SceneTree

const DragSteadyScroll := preload("res://scripts/drag_steady_scroll.gd")

var _failures := 0
var _scroll: ScrollContainer


func _check(condition: bool, message: String) -> void:
	if condition:
		print("PASS: ", message)
	else:
		print("FAIL: ", message)
		_failures += 1


# A SceneTree script's entry point. The checks need frames to go by
# (`await`, below), so they run in `_run`, which Godot resumes frame after
# frame while this returns straight away.
func _initialize() -> void:
	_run()


func _run() -> void:
	# The phone's logical screen (see project.godot), unscaled: a script
	# run like this one gets a 64x64 window, onto which Godot would scale
	# the 480x854 screen — and every fake mouse position with it.
	root.content_scale_mode = Window.CONTENT_SCALE_MODE_DISABLED
	root.size = Vector2i(480, 854)
	# The page: 400 px of screen showing a 2000 px tall content.
	_scroll = DragSteadyScroll.new()
	_scroll.size = Vector2(480, 400)
	var content := Control.new()
	content.custom_minimum_size = Vector2(480, 2000)
	# PASS: let the press reach the page too, as tiles and cells do.
	content.mouse_filter = Control.MOUSE_FILTER_PASS
	_scroll.add_child(content)
	root.add_child(_scroll)
	await _frames(2)
	_scroll.scroll_vertical = 1000

	# A finger goes down mid-page and picks a tile up there.
	_mouse(Vector2(240, 200), true)
	content.force_drag("tile", null)
	await _frames(10)
	_check(_scroll.scroll_vertical == 1000, "the page holds still with the tile mid-screen")

	_mouse(Vector2(240, 395))
	_check(await _scrolls(func(v: int) -> bool: return v > 1000), "near the bottom edge, the page scrolls down")

	_mouse(Vector2(240, 5))
	var from := _scroll.scroll_vertical
	_check(await _scrolls(func(v: int) -> bool: return v < from), "near the top edge, the page scrolls up")
	_check(await _scrolls(func(v: int) -> bool: return v == 0), "it stops at the top of the page")

	# The finger lifts, dropping the tile nowhere: the drag ends.
	_mouse(Vector2(240, 5), false)
	await _frames(2)
	_check(not _scroll.is_processing(), "the edge scrolling stops with the drag")

	# A board cell keeps its presses to itself (STOP): picking its tile up
	# after the page was scrolled must not bring back an older position.
	content.mouse_filter = Control.MOUSE_FILTER_STOP
	_scroll.scroll_vertical = 600
	await _frames(2)
	_mouse(Vector2(240, 200), true)
	content.force_drag("tile", null)
	await _frames(10)
	_check(_scroll.scroll_vertical == 600, "the page holds still for a tile picked up on the board")
	_mouse(Vector2(240, 200), false)
	await _frames(2)

	# Two fingers scroll the page, wherever they are; one alone doesn't.
	var got: Array[InputEvent] = []
	content.gui_input.connect(got.append)
	_finger(0, Vector2(200, 300), true)
	_mouse(Vector2(200, 300), true)
	_slide(0, Vector2(200, 280), -20)
	_check(_scroll.scroll_vertical == 600, "one finger on the board doesn't scroll the page")
	got.clear()
	_finger(1, Vector2(300, 300), true)
	_check(
		got.any(func(e: InputEvent) -> bool: return e is InputEventMouseButton and e.canceled),
		"a second finger cancels what the first one was doing"
	)
	got.clear()
	_slide(0, Vector2(200, 230), -50)
	_slide(1, Vector2(300, 250), -50)
	_check(_scroll.scroll_vertical == 650, "two fingers moving 50 px scroll the page by 50")
	_finger(1, Vector2(300, 250), false)
	_slide(0, Vector2(200, 200), -30)
	_mouse(Vector2(200, 200), false)
	_check(got.is_empty(), "...and the board hears nothing until both are lifted")
	_finger(0, Vector2(200, 200), false)
	_mouse(Vector2(200, 300), true)
	_check(not got.is_empty(), "...then one finger works on the board again")
	_mouse(Vector2(200, 300), false)

	if _failures == 0:
		print("\nAll checks passed.")
	else:
		print("\n", _failures, " check(s) failed.")
	quit(1 if _failures > 0 else 0)


# Moves the fake mouse to `at`, pressing or releasing the left button
# first when `pressed` is given (true/false; null: just a move).
func _mouse(at: Vector2, pressed: Variant = null) -> void:
	if pressed != null:
		var button := InputEventMouseButton.new()
		button.button_index = MOUSE_BUTTON_LEFT
		button.pressed = pressed
		button.position = at
		button.global_position = at
		root.push_input(button)
	var motion := InputEventMouseMotion.new()
	motion.position = at
	motion.global_position = at
	motion.button_mask = MOUSE_BUTTON_MASK_LEFT if pressed != false else 0
	root.push_input(motion)


# Finger number `index` goes down on the screen at `at`, or lifts.
func _finger(index: int, at: Vector2, pressed: bool) -> void:
	var touch := InputEventScreenTouch.new()
	touch.index = index
	touch.position = at
	touch.pressed = pressed
	root.push_input(touch)


# Finger number `index` slides to `at`, `down` pixels from where it was.
func _slide(index: int, at: Vector2, down: float) -> void:
	var drag := InputEventScreenDrag.new()
	drag.index = index
	drag.position = at
	drag.relative = Vector2(0, down)
	root.push_input(drag)


# Lets `count` frames go by.
func _frames(count: int) -> void:
	for i in count:
		await process_frame


# Whether the page's scroll position satisfies `reached` within 3 seconds
# of frames (headless frames are as fast as the machine, so their number
# says nothing about how far the page went).
func _scrolls(reached: Callable) -> bool:
	var deadline := Time.get_ticks_msec() + 3000
	while Time.get_ticks_msec() < deadline:
		if reached.call(_scroll.scroll_vertical):
			return true
		await process_frame
	return false
