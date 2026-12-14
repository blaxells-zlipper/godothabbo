extends Node
## Native character, equipment slots, bag, stats and drag/drop operations.
const Avatar = preload("res://scripts/avatar.gd")
const WindowSkin = preload("res://scripts/client_window_skin.gd")
const Ui = preload("res://scripts/ui_lifecycle.gd")
var game
var state: Dictionary = {}
var busy := false
var selected := 0
var direction := 2
var serial := 0
var built_serial := -1
var shell_content: VBoxContainer
var body: VBoxContainer
var feedback: Label
var preview
var bag_grid: GridContainer
var selected_label: Label
var slot_buttons: Dictionary = {}
var glyph_textures: Dictionary = {}
var slot_skin: StyleBoxTexture
var thumbnail_jobs: Array[Dictionary] = []
var thumbnail_preparing := false

func _ready() -> void:set_process(false)

func _process(_delta: float) -> void:
	if thumbnail_preparing:return
	while not thumbnail_jobs.is_empty():
		var job: Dictionary = thumbnail_jobs.pop_front()
		if not Ui.current(job.image):continue
		thumbnail_preparing = true
		await prepare_thumbnail(job)
		thumbnail_preparing = false
		break
	if thumbnail_jobs.is_empty():set_process(false)

func reset() -> void:
	serial += 1; state.clear(); selected = 0; busy = false; clear_view()
	thumbnail_jobs.clear();set_process(false)
	shell_content = null

func clear_view() -> void:
	built_serial = -1;slot_buttons.clear()
	body = null;feedback = null;preview = null;bag_grid = null;selected_label = null

func panel(caption: String,_active: String) -> VBoxContainer:
	var viewport_size: Vector2 = game.get_viewport_rect().size
	var dimensions := Vector2i(mini(440,int(viewport_size.x)-32),mini(620,int(viewport_size.y)-48))
	if not Ui.current(shell_content):
		shell_content = game.services.window("equipment",caption,dimensions,true)
		var shell := shell_content.get_window()
		shell.position = Vector2i(maxi(8,int(viewport_size.x)-dimensions.x-24),24)
	else:
		var shell := shell_content.get_window()
		shell.title = caption
		var header := shell.find_child("NitroHeader",true,false)
		var title := header.find_children("*","Label",true,false)[0] as Label
		title.text = caption
		for child in shell_content.get_children():
			Ui.retire(child)
			shell_content.remove_child(child)
		shell.show()
		shell.grab_focus()
	var content := VBoxContainer.new()
	content.size_flags_vertical = Control.SIZE_EXPAND_FILL
	shell_content.add_child(content)
	return content

func mode_tab(row: Control,caption: String,action: Callable,active := false) -> Button:
	var button: Button = game.services.tab(row,caption,action,active)
	if active:
		button.add_theme_stylebox_override("disabled",WindowSkin.box(Color("f2c94d"),Color("ffd65e"),1,0,6))
	return button

func glyph(name: String) -> Texture2D:
	if glyph_textures.is_empty():
		var entries = JSON.parse_string(FileAccess.get_file_as_string("res://assets/ui/equipment-glyphs.json"))
		for key in entries:
			var image := Image.new()
			var art := '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 32 32" width="32" height="32" shape-rendering="crispEdges" stroke="#12212b" stroke-width="2" stroke-linejoin="miter">%s</svg>' % entries[key]
			if image.load_svg_from_string(art) == OK:glyph_textures[key] = ImageTexture.create_from_image(image)
	return glyph_textures.get(name)

func style_cell(button: Button,empty := false) -> void:
	if slot_skin == null:
		slot_skin = WindowSkin.pixel_box("buttons/empty-slot",4)
	button.add_theme_stylebox_override("normal",slot_skin)
	button.add_theme_stylebox_override("hover",WindowSkin.box(Color("444939"),Color("b3a678"),2,0,2))
	button.add_theme_stylebox_override("pressed",WindowSkin.box(Color("564b2f"),Color("ffdf57"),2,0,2))
	button.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	button.expand_icon = true
	button.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
	if empty:button.focus_mode = Control.FOCUS_NONE

func grid_scroll(parent: Control,height := 0) -> ScrollContainer:
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL if height == 0 else Control.SIZE_FILL
	scroll.custom_minimum_size.y = height
	parent.add_child(scroll)
	return scroll

func thumbnail(figure: String,parent: Control,dimensions: Vector2i,head_only := false,magnify := 1.0) -> TextureRect:
	var image := TextureRect.new();image.name = "ItemArt";image.size = Vector2(dimensions);image.mouse_filter = Control.MOUSE_FILTER_IGNORE
	image.expand_mode = TextureRect.EXPAND_IGNORE_SIZE;image.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	image.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED;parent.add_child(image)
	image.set_meta("desired_figure",figure)
	thumbnail_jobs.append({"image":image,"dimensions":dimensions,"head":head_only,"scale":magnify})
	set_process(true)
	return image

func prepare_thumbnail(job: Dictionary) -> void:
	var image: TextureRect = job.image
	var dimensions: Vector2i = job.dimensions
	var viewport := SubViewport.new();viewport.name = "PreviewViewport";viewport.size = dimensions;viewport.transparent_bg = true;viewport.disable_3d = true;viewport.world_2d = World2D.new()
	image.add_child(viewport);image.texture = viewport.get_texture();viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
	var actor := Avatar.new();actor.name = "ItemAvatar";actor.configure(game.bank,game.metadata);viewport.add_child(actor);actor.set_process(false);actor.direction = 2
	await paint_thumbnail(actor,image,viewport,str(image.get_meta("desired_figure")),bool(job.head),float(job.scale))

func repaint_thumbnail(image: TextureRect,figure: String) -> void:
	image.set_meta("desired_figure",figure)
	var viewport := image.get_node_or_null("PreviewViewport") as SubViewport
	if viewport == null:return
	paint_thumbnail(viewport.get_node("ItemAvatar"),image,viewport,figure)

func paint_thumbnail(actor,image: Control,viewport: SubViewport,figure: String,head_only := false,magnify := 1.0) -> void:
	if not game.figure_known(figure):
		actor.wanted_figure = figure
		await game.services.resolve_figure(actor,figure)
		if not Ui.current(image) or image.get_meta("desired_figure") != figure:return
	actor.set_figure(figure)
	if head_only:
		actor.parts = actor.parts.filter(func(part):return part.type in ["hd","hr","ey","fc","ea","ha","he"])
	elif is_equal_approx(magnify,1.0):
		actor.parts = actor.parts.filter(func(part):return part.type != "bd")
		# Render the isolated piece at its authored scale instead of stretching each card.
		magnify = .85
	var bounds := Rect2()
	for layer in actor.render_layers(2,false,0):
		var rect := Rect2(layer.position,layer.texture.get_size())
		bounds = bounds.merge(rect) if bounds.has_area() else rect
	if bounds.has_area():
		var dimensions := viewport.size
		var ratio := minf(float(dimensions.x-4)/bounds.size.x,float(dimensions.y-4)/bounds.size.y)
		actor.scale = Vector2.ONE*minf(ratio,magnify);actor.position = Vector2(dimensions)*.5-bounds.get_center()*actor.scale
	viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
	actor.queue_redraw()
