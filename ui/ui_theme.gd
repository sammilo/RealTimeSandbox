class_name UiTheme
extends RefCounted
## Colors and the shared Theme for every screen (dark background, light text).
##
## Use case (once, on a screen's root Control):
##     theme = UiTheme.build()

const BG := Color("#19183B") # page background
const PANEL := Color("#24234F") # panels and input fields, one step lighter
const ACCENT := Color("#708993") # buttons, borders
const ACCENT_LIGHT := Color("#A1C2BD") # headings, hover, focus
const TEXT := Color("#E7F2EF") # body and small text
const TEXT_DIM := Color("#8FA8B0") # hints, placeholders, disabled text
const ERROR := Color("#FF8A8A") # invalid fields and error messages
const WARNING := Color("#F2D27A") # warnings
const SUCCESS := Color("#9BE3B0") # "valid" status
const SELECTED := Color("#3A4670") # selected table row 

const FONT_SIZE := 18
const FONT_SIZE_SMALL := 15
const FONT_SIZE_HEADER := 16
const FONT_SIZE_TITLE := 30
const FONT_SIZE_TABLE := 16

## Flat style box. 
static func box(bg: Color, border: Color = Color(0, 0, 0, 0), border_width: int = 0,
		radius: int = 4, pad: int = 6) -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = bg
	s.border_color = border
	s.set_border_width_all(border_width)
	s.set_corner_radius_all(radius)
	s.content_margin_left = pad + 2
	s.content_margin_right = pad + 2
	s.content_margin_top = pad
	s.content_margin_bottom = pad
	return s

## Outline for an input field with an error.
static func error_field_style() -> StyleBoxFlat:
	return box(PANEL, ERROR, 2)

## Outline for an option button with an error.
static func error_button_style() -> StyleBoxFlat:
	return box(ACCENT, ERROR, 3)

static func build() -> Theme:
	var t := Theme.new()
	t.default_font_size = FONT_SIZE

	t.set_color("font_color", "Label", TEXT)

	# Buttons and drop-downs: accent background, dark text.
	for type: String in ["Button", "OptionButton", "MenuButton"]:
		t.set_stylebox("normal", type, box(ACCENT))
		t.set_stylebox("hover", type, box(ACCENT_LIGHT))
		t.set_stylebox("pressed", type, box(ACCENT_LIGHT, TEXT, 2))
		t.set_stylebox("hover_pressed", type, box(ACCENT_LIGHT, TEXT, 2))
		t.set_stylebox("focus", type, box(Color(0, 0, 0, 0), TEXT, 2))
		t.set_stylebox("disabled", type, box(PANEL, ACCENT, 1))
		for c: String in ["font_color", "font_hover_color", "font_pressed_color",
				"font_hover_pressed_color", "font_focus_color"]:
			t.set_color(c, type, BG)
		t.set_color("font_disabled_color", type, TEXT_DIM)

	# Check boxes: text sits on the background, so it stays light.
	for state: String in ["normal", "hover", "pressed", "hover_pressed", "disabled"]:
		t.set_stylebox(state, "CheckBox", StyleBoxEmpty.new())
	t.set_stylebox("focus", "CheckBox", box(Color(0, 0, 0, 0), ACCENT_LIGHT, 1))
	for c: String in ["font_color", "font_hover_color", "font_pressed_color",
			"font_hover_pressed_color", "font_focus_color"]:
		t.set_color(c, "CheckBox", TEXT)
	t.set_color("font_disabled_color", "CheckBox", TEXT_DIM)

	# Text fields (SpinBox uses a LineEdit inside, so it follows these too).
	t.set_stylebox("normal", "LineEdit", box(PANEL, ACCENT, 1))
	t.set_stylebox("focus", "LineEdit", box(Color(0, 0, 0, 0), ACCENT_LIGHT, 2))
	t.set_stylebox("read_only", "LineEdit", box(BG, PANEL, 1))
	t.set_color("font_color", "LineEdit", TEXT)
	t.set_color("font_placeholder_color", "LineEdit", TEXT_DIM)
	t.set_color("font_uneditable_color", "LineEdit", TEXT_DIM)
	t.set_color("caret_color", "LineEdit", TEXT)
	t.set_color("selection_color", "LineEdit", ACCENT)

	# Rich text (error summary).
	t.set_color("default_color", "RichTextLabel", TEXT)
	t.set_font_size("normal_font_size", "RichTextLabel", FONT_SIZE_SMALL)
	t.set_font_size("bold_font_size", "RichTextLabel", FONT_SIZE_SMALL)

	# Panels and the page.
	t.set_stylebox("panel", "PanelContainer", box(PANEL, ACCENT, 1, 6, 14))
	t.set_stylebox("panel", "Panel", box(BG, Color(0, 0, 0, 0), 0, 0, 0))

	# Drop-down lists, tooltips, dialogs.
	t.set_stylebox("panel", "PopupMenu", box(PANEL, ACCENT, 1))
	t.set_stylebox("hover", "PopupMenu", box(ACCENT_LIGHT))
	t.set_color("font_color", "PopupMenu", TEXT)
	t.set_color("font_hover_color", "PopupMenu", BG)
	t.set_stylebox("panel", "TooltipPanel", box(PANEL, ACCENT_LIGHT, 1))
	t.set_color("font_color", "TooltipLabel", TEXT)
	t.set_font_size("font_size", "TooltipLabel", FONT_SIZE_SMALL)
	t.set_stylebox("panel", "AcceptDialog", box(BG))
	t.set_stylebox("embedded_border", "Window", box(BG, ACCENT, 2))
	t.set_color("title_color", "Window", TEXT)

	# Tables (results screen). The selected row keeps light text on a muted
	# accent, so colored cells (red misses, green verdicts) stay readable.
	t.set_stylebox("panel", "Tree", box(BG, ACCENT, 1, 4, 4))
	t.set_stylebox("focus", "Tree", StyleBoxEmpty.new())
	t.set_stylebox("selected", "Tree", box(SELECTED, ACCENT_LIGHT, 1, 2, 2))
	t.set_stylebox("selected_focus", "Tree", box(SELECTED, ACCENT_LIGHT, 1, 2, 2))
	t.set_stylebox("hovered", "Tree", box(Color(ACCENT, 0.18), Color(0, 0, 0, 0), 0, 2, 2))
	t.set_stylebox("cursor", "Tree", StyleBoxEmpty.new())
	t.set_stylebox("cursor_unfocused", "Tree", StyleBoxEmpty.new())
	t.set_stylebox("title_button_normal", "Tree", box(PANEL, ACCENT, 1, 0, 4))
	t.set_stylebox("title_button_hover", "Tree", box(PANEL, ACCENT_LIGHT, 1, 0, 4))
	t.set_stylebox("title_button_pressed", "Tree", box(PANEL, ACCENT_LIGHT, 2, 0, 4))
	t.set_color("font_color", "Tree", TEXT)
	t.set_color("font_selected_color", "Tree", TEXT)
	t.set_color("font_hovered_color", "Tree", TEXT)
	t.set_color("title_button_color", "Tree", ACCENT_LIGHT)
	t.set_color("guide_color", "Tree", Color(ACCENT, 0.35))
	t.set_constant("draw_guides", "Tree", 1)
	t.set_constant("v_separation", "Tree", 6)
	t.set_constant("inner_item_margin_left", "Tree", 8)
	t.set_constant("inner_item_margin_right", "Tree", 8)
	t.set_font_size("font_size", "Tree", FONT_SIZE_TABLE)
	t.set_font_size("title_button_font_size", "Tree", FONT_SIZE_SMALL)

	# Tabs (results details): the open tab looks like a light button.
	t.set_stylebox("panel", "TabContainer", box(PANEL, ACCENT, 1, 6, 14))
	t.set_stylebox("tab_selected", "TabContainer", box(ACCENT_LIGHT, Color(0, 0, 0, 0), 0, 4, 8))
	t.set_stylebox("tab_unselected", "TabContainer", box(PANEL, ACCENT, 1, 4, 8))
	t.set_stylebox("tab_hovered", "TabContainer", box(ACCENT, Color(0, 0, 0, 0), 0, 4, 8))
	t.set_stylebox("tab_disabled", "TabContainer", box(BG, PANEL, 1, 4, 8))
	t.set_stylebox("tab_focus", "TabContainer", box(Color(0, 0, 0, 0), TEXT, 2, 4, 8))
	t.set_color("font_selected_color", "TabContainer", BG)
	t.set_color("font_hovered_color", "TabContainer", BG)
	t.set_color("font_unselected_color", "TabContainer", TEXT)
	t.set_color("font_disabled_color", "TabContainer", TEXT_DIM)
	t.set_constant("side_margin", "TabContainer", 0)

	# Label variations.
	t.set_type_variation("TitleLabel", "Label")
	t.set_font_size("font_size", "TitleLabel", FONT_SIZE_TITLE)
	t.set_color("font_color", "TitleLabel", TEXT)
	t.set_type_variation("HeaderLabel", "Label")
	t.set_font_size("font_size", "HeaderLabel", FONT_SIZE_HEADER)
	t.set_color("font_color", "HeaderLabel", ACCENT_LIGHT)
	t.set_type_variation("HintLabel", "Label")
	t.set_font_size("font_size", "HintLabel", FONT_SIZE_SMALL)
	t.set_color("font_color", "HintLabel", TEXT_DIM)
	t.set_type_variation("ColumnLabel", "Label")
	t.set_font_size("font_size", "ColumnLabel", FONT_SIZE_SMALL)
	t.set_color("font_color", "ColumnLabel", ACCENT_LIGHT)
	return t
