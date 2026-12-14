extends Control

const WindowSkin = preload("res://scripts/client_window_skin.gd")
const Ui = preload("res://scripts/ui_lifecycle.gd")
const INK := Color("202c3a")
const GOLD := Color("f9c65c")
const LINE := Color("d7dcd9")
var hero: Control
var brand: TextureRect
var entry_area: MarginContainer
var heading: Label
var page_host: VBoxContainer
var page: VBoxContainer

func _ready() -> void:
	name = "AccessHome"
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	z_index = 20
	var backdrop := ColorRect.new()
	backdrop.color = Color("172231")
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(backdrop)
	hero = Control.new()
	hero.clip_contents = true
	hero.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	hero.anchor_right = .61
	add_child(hero)
	var sky := GradientTexture2D.new()
	sky.width = 2
	sky.height = 128
	sky.fill_from = Vector2.ZERO
	sky.fill_to = Vector2(0,1)
	sky.gradient = Gradient.new()
	sky.gradient.colors = PackedColorArray([Color("31253d"),Color("d77a5f")])
	var dusk := artwork(sky,TextureRect.STRETCH_SCALE)
	dusk.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	hero.add_child(dusk)
	var landscape := artwork(preload("res://assets/ui/access/hotel-sunset.png"),TextureRect.STRETCH_KEEP_ASPECT_COVERED)
	landscape.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	hero.add_child(landscape)
	brand = artwork(preload("res://assets/ui/access/hitty-logo.png"),TextureRect.STRETCH_KEEP_ASPECT_CENTERED)
	brand.position = Vector2(44,36)
	brand.size = Vector2(238,103)
	hero.add_child(brand)
	entry_area = MarginContainer.new()
	entry_area.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	entry_area.anchor_left = .61
	for side in ["left","right"]:entry_area.add_theme_constant_override("margin_"+side,28)
	for side in ["top","bottom"]:entry_area.add_theme_constant_override("margin_"+side,22)
	add_child(entry_area)
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	entry_area.add_child(scroll)
	var center := CenterContainer.new()
	center.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	center.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.add_child(center)
	var card := PanelContainer.new()
	card.theme = form_theme()
	card.custom_minimum_size.x = 352
	center.add_child(card)
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation",22)
	card.add_child(column)
	heading = Label.new()
	heading.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	heading.add_theme_font_override("font",preload("res://assets/Ubuntu-b.ttf"))
	heading.add_theme_font_size_override("font_size",30)
	column.add_child(heading)
	page_host = VBoxContainer.new()
	column.add_child(page_host)
	resized.connect(layout)
	layout()

func layout() -> void:
	if entry_area == null:return
	hero.visible = size.x >= 1060
	entry_area.anchor_left = .61 if hero.visible else 0.0

func open_page(caption: String) -> VBoxContainer:
	if Ui.current(page):
		page.hide()
		Ui.retire(page)
	heading.text = caption
	page = VBoxContainer.new()
	page.add_theme_constant_override("separation",11)
	page_host.add_child(page)
	return page

static func artwork(texture: Texture2D,mode: TextureRect.StretchMode) -> TextureRect:
	var control := TextureRect.new()
	control.texture = texture
	control.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	control.stretch_mode = mode
	control.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return control

static func form_theme() -> Theme:
	var theme := Theme.new()
	theme.default_font = preload("res://assets/Ubuntu-R.ttf")
	theme.default_font_size = 15
	var panel := WindowSkin.box(Color("fbf8f0"),Color("ffe0aa"),1,14,27)
	panel.shadow_color = Color(0,0,0,.26)
	panel.shadow_size = 9
	panel.shadow_offset = Vector2(0,7)
	theme.set_stylebox("panel","PanelContainer",panel)
	theme.set_color("font_color","Label",INK)
	for kind in ["LineEdit","Button","OptionButton"]:
		for color_name in ["font_color","font_focus_color","font_hover_color","font_pressed_color"]:theme.set_color(color_name,kind,INK)
		theme.set_color("font_disabled_color",kind,Color("727b83"))
		theme.set_stylebox("focus",kind,WindowSkin.box(Color.TRANSPARENT,Color("8c5d16"),2,6,0))
	theme.set_color("font_placeholder_color","LineEdit",Color("626c77"))
	theme.set_stylebox("normal","LineEdit",WindowSkin.box(Color.WHITE,LINE,1,6,11))
	for kind in ["Button","OptionButton"]:
		theme.set_font("font",kind,preload("res://assets/Ubuntu-b.ttf"))
		theme.set_stylebox("normal",kind,WindowSkin.box(Color("f1eee6"),LINE,1,6,10))
		theme.set_stylebox("hover",kind,WindowSkin.box(Color("e9e4d7"),LINE,1,6,10))
		theme.set_stylebox("pressed",kind,WindowSkin.box(Color("ddd7cb"),LINE,1,6,10))
		theme.set_stylebox("disabled",kind,WindowSkin.box(Color("f0ede7"),LINE,1,6,10))
	return theme

static func primary(button: Button) -> void:
	button.add_theme_stylebox_override("normal",WindowSkin.box(GOLD,Color("df9d36"),1,6,11))
	button.add_theme_stylebox_override("hover",WindowSkin.box(GOLD.lightened(.15),Color("df9d36"),1,6,11))
	button.add_theme_stylebox_override("pressed",WindowSkin.box(GOLD.darkened(.12),Color("df9d36"),1,6,11))
