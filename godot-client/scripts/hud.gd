extends Control
## Room controls, avatar shortcut and chat from the desktop hotel interface.
signal action(id: String)
signal message_submitted(message: String)
signal message_edited(message: String)

const ART := "res://assets/hud/classic/"
const ROOM_ACTIONS := [
	["home","Todas las salas","navigator.png"],
	["catalog","Tienda","shop.png"],
	["party","Amigos","friends.png"],
	["trophy","Ruta de recompensas","rewards.png"],
	["settings","Ajustes","settings.png"],
]
const NOTICE_DURATION := 8.0
const REGULAR = preload("res://assets/Ubuntu-R.ttf")

var chat := LineEdit.new()
var player_name := "Hitty"
var balances := ["",""]
var portrait: Node2D
var portrait_figure := ""
var room_chat_visible := false
var expanded := true
var dock_rect := Rect2()
var chat_rect := Rect2()
var chat_field := Rect2()
var dock_frame: StyleBoxTexture
var portrait_frame: StyleBoxTexture
var field_frame: StyleBoxTexture
var controls := {}
var icons := {}
var notice_overlay := VBoxContainer.new()
var notices: Array[Dictionary] = []
var redraw_clock := 0.0

func _ready() -> void:
	mouse_filter = MOUSE_FILTER_IGNORE
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	set_anchors_and_offsets_preset(PRESET_TOP_LEFT)
	dock_frame = frame("dock.png",7,true)
	portrait_frame = frame("portrait.png",7,false)
	field_frame = frame("chat-field.png",20,true)
	for entry in ROOM_ACTIONS:
		add_hit(entry[0],entry[1])
		icons[entry[0]] = load(ART+entry[2])
	for file in ["chat_style_block","chat_style_arrow","chat_styles","sticky_note","sticky_note2","clip"]:
		icons[file] = load(ART+file+".png")
	add_hit("toggle","Ocultar accesos de sala")
	add_hit("inventory","Abrir baúl")
	add_hit("chat_style","Estilo de chat")
	add_hit("emoji","Emoticonos")
	add_child(chat)
	chat.placeholder_text = "Escribe aquí…"
	chat.max_length = 200
	chat.add_theme_font_override("font",REGULAR)
	chat.add_theme_font_size_override("font_size",17)
	chat.add_theme_color_override("font_color",Color("222222"))
	chat.add_theme_color_override("font_placeholder_color",Color("777777"))
	var field_style := StyleBoxEmpty.new()
	field_style.content_margin_left = 11
	field_style.content_margin_right = 11
	chat.add_theme_stylebox_override("normal",field_style)
	chat.add_theme_stylebox_override("focus",field_style)
	chat.text_submitted.connect(func(message):
		message_edited.emit("")
		message_submitted.emit(message)
		chat.clear()
		chat.release_focus())
	chat.text_changed.connect(func(value):message_edited.emit(value))
	notice_overlay.mouse_filter = MOUSE_FILTER_IGNORE
	notice_overlay.add_theme_constant_override("separation",2)
	notice_overlay.resized.connect(layout_notices)
	add_child(notice_overlay)
	resized.connect(layout)
	get_viewport().size_changed.connect(fit_viewport)
	fit_viewport()

func fit_viewport() -> void:
	# The web dock is sized in screen pixels even when the room view scales.
	var stretch := get_viewport().get_stretch_transform().get_scale()
	scale = Vector2.ONE/stretch
	size = get_viewport_rect().size*stretch
	layout()

func frame(file: String,margin: float,draw_center: bool) -> StyleBoxTexture:
	var result := StyleBoxTexture.new()
	result.texture = load(ART+file)
	result.draw_center = draw_center
	for side in [SIDE_LEFT,SIDE_TOP,SIDE_RIGHT,SIDE_BOTTOM]:
		result.set_texture_margin(side,margin)
	return result

func add_hit(id: String,caption: String) -> void:
	var button := Button.new()
	button.tooltip_text = caption
	button.accessibility_name = caption
	button.mouse_default_cursor_shape = CURSOR_POINTING_HAND
	for state in ["normal","hover","pressed"]:
		button.add_theme_stylebox_override(state,StyleBoxEmpty.new())
	var focus := StyleBoxFlat.new()
	focus.draw_center = false
	focus.set_border_width_all(2)
	focus.border_color = Color("fac15b")
	button.add_theme_stylebox_override("focus",focus)
	button.mouse_entered.connect(queue_redraw)
	button.mouse_exited.connect(queue_redraw)
	button.pressed.connect(func():
		if id == "toggle":
			expanded = not expanded
			var label := "Ocultar accesos de sala" if expanded else "Mostrar accesos de sala"
			button.tooltip_text = label
			button.accessibility_name = label
			layout()
		else:
			action.emit(id))
	controls[id] = button
	add_child(button)

func place(id: String,area: Rect2,shown := true) -> void:
	var button: Button = controls[id]
	button.position = area.position
	button.size = area.size
	button.visible = shown

func set_room_chat(enabled: bool) -> void:
	if enabled:expanded = true
	else:chat.release_focus()
	room_chat_visible = enabled
	layout()

func layout() -> void:
	if controls.is_empty():return
	var compact := size.x <= 640.0
	var margin := 4.0 if compact else 6.0
	var gap := 0.0 if compact else 3.0
	var action_gap := 0.0 if compact else 4.0
	var action_width := clampf(size.x*.10,35.0,43.0) if compact else 43.0
	var action_height := 41.0 if size.x <= 420.0 else 44.0
	var portrait_size := 48.0 if compact else 62.0
	var action_strip := ROOM_ACTIONS.size()*action_width+(ROOM_ACTIONS.size()-1)*action_gap if expanded else 0.0
	var dock_width := portrait_size+24.0+gap+2.0*margin+(action_strip+gap if expanded else 0.0)
	var dock_height := portrait_size+2.0*margin
	dock_rect = Rect2(Vector2(size.x-dock_width-12.0,size.y-dock_height-12.0).round(),Vector2(dock_width,dock_height).round())
	var x := dock_rect.position.x+margin
	for entry in ROOM_ACTIONS:
		place(entry[0],Rect2(x,dock_rect.get_center().y-action_height*.5,action_width,action_height),expanded)
		x += action_width+action_gap
	x = dock_rect.position.x+margin+(action_strip+gap if expanded else 0.0)
	place("toggle",Rect2(x,dock_rect.get_center().y-22.0,24.0,44.0))
	place("inventory",Rect2(x+24.0+gap,dock_rect.position.y+margin,portrait_size,portrait_size))
	var chat_width := minf(468.0,size.x-24.0)
	# At narrow window sizes the chat sits above the dock instead of overlapping.
	var bottom := 71.0 if compact else 12.0
	if not compact and chat_width+dock_width+36.0 > size.x:bottom += dock_height+5.0
	chat_rect = Rect2(12.0,size.y-bottom-38.0,chat_width,38.0)
	chat_field = Rect2(chat_rect.position+Vector2(50,0),Vector2(maxf(1,chat_width-107.0),38))
	chat.position = chat_field.position
	chat.size = chat_field.size
	chat.visible = room_chat_visible
	place("chat_style",Rect2(chat_rect.position,Vector2(57,38)),room_chat_visible)
	place("emoji",Rect2(chat_rect.end.x-41,chat_rect.position.y,41,38),room_chat_visible)
	layout_portrait()
	layout_notices()
	queue_redraw()

func set_portrait(avatar: Node2D) -> void:
	if is_instance_valid(portrait):portrait.queue_free()
	portrait = avatar
	portrait.set_process(false)
	portrait.z_index = 1
	add_child(portrait)
	layout_portrait()

func layout_portrait() -> void:
	if not is_instance_valid(portrait):return
	portrait_figure = portrait.figure
	var bounds := Rect2()
	for layer in portrait.render_layers(4,false,0):
		var part := Rect2(layer.position,layer.texture.get_size())
		bounds = bounds.merge(part) if bounds.has_area() else part
	var button: Control = controls.inventory
	if not bounds.has_area():return
	var side := 37.0 if size.x <= 640.0 else 48.0
	portrait.scale = Vector2.ONE*(side/maxf(bounds.size.x,bounds.size.y))
	portrait.position = (button.get_rect().get_center()-bounds.get_center()*portrait.scale).round()

func layout_notices() -> void:
	notice_overlay.custom_minimum_size.x = maxf(1,chat_rect.size.x-8)
	notice_overlay.position = Vector2(chat_rect.position.x+4,chat_rect.position.y-notice_overlay.size.y-5)

func post_notice(value: String) -> void:
	if value.strip_edges().is_empty():return
	while notices.size() >= 6:remove_notice()
	var line := Label.new()
	line.text = value
	line.mouse_filter = MOUSE_FILTER_IGNORE
	line.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	line.add_theme_font_override("font",REGULAR)
	line.add_theme_font_size_override("font_size",14)
	line.add_theme_color_override("font_color",Color("fff2ca"))
	line.add_theme_color_override("font_outline_color",Color("141817"))
	line.add_theme_constant_override("outline_size",4)
	notice_overlay.add_child(line)
	notices.append({"line":line,"until":Time.get_ticks_msec()/1000.0+NOTICE_DURATION})
	notice_overlay.reset_size()

func remove_notice() -> void:
	var line: Label = notices.pop_front().line
	notice_overlay.remove_child(line)
	line.queue_free()
	notice_overlay.reset_size()

func clear_notices() -> void:
	while not notices.is_empty():remove_notice()

func _process(delta: float) -> void:
	redraw_clock += delta
	if redraw_clock < .1:return
	redraw_clock = 0
	if is_instance_valid(portrait) and portrait.figure != portrait_figure:layout_portrait()
	var now := Time.get_ticks_msec()/1000.0
	while not notices.is_empty() and now >= notices[0].until:remove_notice()
	for entry in notices:
		entry.line.modulate.a = clampf(float(entry.until)-now,0.0,1.0)

func _draw() -> void:
	if dock_frame == null:return
	draw_style_box(dock_frame,dock_rect)
	if expanded:
		for entry in ROOM_ACTIONS:
			var button: Button = controls[entry[0]]
			var icon: Texture2D = icons[entry[0]]
			var factor := minf(1.0,minf(button.size.x/icon.get_width(),button.size.y/icon.get_height()))
			var dimensions := (icon.get_size()*factor).round()
			var pos := (button.get_rect().get_center()-dimensions*.5).round()
			draw_texture_rect(icon,Rect2(pos,dimensions),false,Color(1.25,1.25,1.25) if button.is_hovered() else Color.WHITE)
	var toggle_center: Vector2 = controls.toggle.get_rect().get_center().round()
	var facing := 1.0 if expanded else -1.0
	draw_polygon(PackedVector2Array([toggle_center+Vector2(-5*facing,-7),toggle_center+Vector2(5*facing,0),toggle_center+Vector2(-5*facing,7)]),
		PackedColorArray([Color("ffd96d"),Color("f2a22a"),Color("ec8217")]))
	draw_style_box(portrait_frame,controls.inventory.get_rect())
	if not room_chat_visible:return
	draw_set_transform(chat_field.position,0,Vector2.ONE*.5)
	draw_style_box(field_frame,Rect2(Vector2.ZERO,chat_field.size*2.0))
	draw_set_transform(Vector2.ZERO)
	draw_texture(icons.chat_style_block,chat_rect.position)
	draw_texture(icons.chat_styles,chat_rect.position+Vector2(25,10))
	draw_texture(icons.chat_style_arrow,chat_rect.position+Vector2(10,17))
	var emoji := Vector2(chat_rect.end.x-41,chat_rect.position.y)
	draw_texture(icons.sticky_note,emoji)
	draw_texture(icons.sticky_note2,emoji+Vector2(24,26))
	draw_texture(icons.clip,emoji+Vector2(23,2))
