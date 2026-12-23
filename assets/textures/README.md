# Textures

`box_lid.jpg` — the start screen's closed box lid (see box_lid.gd); its
plain painted middle also paints the board's frame (see board_view.tscn).
Generated from scratch with ImageMagick (noise smeared into brush strokes,
mint-green colour ramp, brown dry-brush streaks for the wood showing
through, mitred bevel frame), matching the real lid's paint (from photos of
the original game). Original work, no third-party source.

`ribbon_bow.svg` — the orange bow on the lid. Hand-written SVG, original
work.

`lid_underside.jpg` — the back of the start screen's box lid, seen while
it turns over (see box_lid.gd). Generated from scratch with ImageMagick:
the painted middle of `box_lid.jpg` (so it's the exact same green as the
lid's top) with a wood grain soft-light-blended into it (wavy grain lines
from a noise-perturbed sawtooth, plus motion-blurred fibres). Original
work, no third-party source.

`menu_icon.svg` — the "☰" menu button's icon: three rounded bars in
`cream_text` (see doc/ART_DIRECTION.md). Hand-written SVG, original work.

`bin_icon.svg` — the bin on each row of "Reprendre une partie"'s list,
to delete that game (see start_card.gd): a lidded bin drawn in
`cream_text`, like the menu icon. Hand-written SVG, original work.

`godot_logo.svg` — the Godot Engine logo, by Andrea Calabró, under the
Creative Commons Attribution 4.0 International licence (CC BY 4.0,
https://creativecommons.org/licenses/by/4.0/), copied unchanged from
Godot 4.7.1's own files. Shown small, with "Fait avec Godot", in the
corner of the image seen while the game loads (see tools/build_splash.gd),
to credit the engine the game is made with.
