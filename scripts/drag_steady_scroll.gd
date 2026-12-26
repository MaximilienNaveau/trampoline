# A ScrollContainer that holds still while a tile is dragged out of it,
# and that scrolls when a dragged tile nears its top or bottom edge.
# Used for the page (main.tscn's Layout, scrollable when it doesn't fit
# the screen, e.g. free play's palette in portrait) and the "À rendre"
# tray (discard_tray.gd), which scrolls sideways.
#
# On a touchscreen, a finger dragged across a ScrollContainer scrolls it,
# including the finger dragging a tile: the page slid under the tile. So
# a tile drag starting puts this back where it was when the finger went
# down, which also stops the scrolling there.
#
# But then nothing scrolls the page during the drag: with free play's
# palette scrolled into view under the board, a tile from its last lines
# (the Z) couldn't reach the board's top row, off the top of the screen.
# So, while a tile is dragged, holding it near the top or bottom edge
# scrolls the page that way — faster the closer to the edge.
#
# One finger on the board plays (moves a tile, draws the selection box, see
# board_view.gd), so it can't scroll too: two fingers scroll the page, from
# anywhere on it. The second finger cancels what the first one had begun,
# and the page alone hears them until both are lifted.
extends ScrollContainer

# How far from the top or bottom edge (in pixels of the 480x854 logical
# screen, see project.godot) a dragged tile starts scrolling the page.
const EDGE_BAND := 80.0
# The scrolling speed with the tile right at the edge, in pixels per
# second; it falls to 0 at the inner side of the band.
const EDGE_SPEED := 1200.0

# The scroll position when the last finger/button went down.
var _scroll_at_press := Vector2i.ZERO
# The scroll position as a float during an edge or two-finger scroll:
# `scroll_vertical` is a whole number of pixels, and a slow scroll moves
# less than one pixel a frame, which rounding down would lose every frame.
var _edge_scroll := 0.0
# The dragged tile's height in this container (the finger's: Godot reports
# a finger as the mouse), 0 at its top edge, kept up to date by `_input`.
var _pointer_y := 0.0
# The fingers on the screen now, by number (a Dictionary used as a set).
var _fingers := {}
# From a second finger touching the screen until none is left on it.
var _two_fingers := false


func _ready() -> void:
	# `_process` (below) runs only during a drag: Godot calls a node's
	# `_process` every frame unless it's switched off like this.
	set_process(false)


# Godot sends NOTIFICATION_DRAG_BEGIN to every node when a drag-and-drop
# starts (a tile picked up, see tile_panel.gd's `_get_drag_data`), and
# NOTIFICATION_DRAG_END when it ends, dropped or not.
func _notification(what: int) -> void:
	if what == NOTIFICATION_DRAG_BEGIN:
		# Setting the scroll position also ends the touch scroll under way,
		# and the glide it would have had on release (see Godot's
		# ScrollContainer.set_v_scroll).
		scroll_horizontal = _scroll_at_press.x
		scroll_vertical = _scroll_at_press.y
		_edge_scroll = scroll_vertical
		# Mid-height (no scrolling) until the finger's next move.
		_pointer_y = size.y / 2.0
		# Only a container that scrolls up and down, and is on screen, has
		# edges to scroll from — not the sideways tray, nor a hidden one.
		set_process(vertical_scroll_mode != SCROLL_MODE_DISABLED and is_visible_in_tree())
	elif what == NOTIFICATION_DRAG_END:
		set_process(false)


# Called with every input event, before any Control gets it — unlike
# `_gui_input`, also the presses a board cell keeps to itself, and the moves
# of a finger dragging a tile from elsewhere. A touch arrives here as a left
# mouse button too.
func _input(event: InputEvent) -> void:
	# A phone sends each finger's own events (these two), and the first
	# finger's a second time as the mouse's, which is what the board hears.
	if event is InputEventScreenTouch or event is InputEventScreenDrag:
		_follow_fingers(event)
	if _two_fingers:
		# Handled: Godot then gives it to no Control.
		if event is InputEventFromWindow:
			get_viewport().set_input_as_handled()
		return
	if event is InputEventMouseButton and event.pressed:
		_scroll_at_press = Vector2i(scroll_horizontal, scroll_vertical)
	elif event is InputEventMouseMotion and is_processing():
		# `event.position` is in screen (viewport) coordinates; the inverse
		# of this container's own screen transform brings it into ours.
		_pointer_y = (get_global_transform_with_canvas().affine_inverse() * event.position).y


# Counts the fingers down, and scrolls with them while there are two.
func _follow_fingers(event: InputEvent) -> void:
	if event is InputEventScreenDrag:
		if _two_fingers:
			# Each finger reports its own move: the page follows their average.
			_scroll_by(-event.relative.y / _fingers.size())
	elif not event.pressed:
		_fingers.erase(event.index)
		if _fingers.is_empty():
			_two_fingers = false
	else:
		_fingers[event.index] = true
		# Not for the sideways tray, nor a page that is hidden.
		var scrolls := vertical_scroll_mode != SCROLL_MODE_DISABLED and is_visible_in_tree()
		if _fingers.size() == 2 and scrolls:
			_cancel_first_finger()
			_edge_scroll = scroll_vertical
			_two_fingers = true


# Ends what the first finger had begun, without effect: a dragged tile goes
# back, and whatever it pressed is told it was released far off the screen
# (so nothing is tapped) and `canceled` (see board_cell.gd's `_gui_input`).
func _cancel_first_finger() -> void:
	get_viewport().gui_cancel_drag()
	var release := InputEventMouseButton.new()
	release.button_index = MOUSE_BUTTON_LEFT
	release.position = Vector2(-10000, -10000)
	release.canceled = true
	get_viewport().push_input(release)


# Called every frame during a drag (see `_ready`), `delta` being the
# seconds since the last frame: scrolls the page when the dragged tile is
# near an edge.
func _process(delta: float) -> void:
	var y := _pointer_y
	# How deep into the top or bottom band the finger is: 0 at its inner
	# side, 1 at the edge (or beyond, clamped), negative for upwards.
	var depth := 0.0
	if y < EDGE_BAND:
		depth = -minf((EDGE_BAND - y) / EDGE_BAND, 1.0)
	elif y > size.y - EDGE_BAND:
		depth = minf((y - (size.y - EDGE_BAND)) / EDGE_BAND, 1.0)
	if depth == 0.0:
		return
	_scroll_by(depth * EDGE_SPEED * delta)


# Scrolls the page by `distance` pixels (negative: up), as far as it goes.
func _scroll_by(distance: float) -> void:
	# The furthest the page can scroll, from its (hidden or not) scroll
	# bar: the content's height (`max_value`) minus the part on screen
	# (`page`). `clampf` keeps the position within 0..that.
	var bar := get_v_scroll_bar()
	var bottom := maxf(bar.max_value - bar.page, 0.0)
	_edge_scroll = clampf(_edge_scroll + distance, 0.0, bottom)
	scroll_vertical = int(_edge_scroll)
