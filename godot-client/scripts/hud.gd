extends Control
## Hotel controls, wallet, avatar portrait and chat.
signal action(id: String)
signal message_submitted(message: String)
signal message_edited(message: String)
var chat := LineEdit.new()
var textures: Dictionary = {}
var skin_frames: Dictionary = {}
const PIXEL_ART := "res://assets/hud/pixel/"
var boxes: Dictionary = {}
var buttons: Array = []
var player_name := "Hitty"
var level := ""
var balances := ["",""]
var redraw_clock := 0.0
var portrait: Node2D
var notices: Array[Dictionary] = []
var notice_overlay := VBoxContainer.new()
var portrait_clip := Control.new()
var regular = preload("res://assets/Ubuntu-R.ttf")
var bold = preload("res://assets/Ubuntu-b.ttf")
const ROOM_AUX := ["home","inventory","catalog","party","settings","trophy"]
const WALLET_ICONS := ["coin","diamond"]
const WALLET_STARTS := [.08,.54]
const NOTICE_DURATION := 8.0

func _ready() -> void:

	mouse_filter = MOUSE_FILTER_IGNORE
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	var directory := DirAccess.open("res://assets/hud")
	for entry in directory.get_files():
		# Imported images are enumerated as *.import in a release PCK;
		# other converted resources can use *.remap.
		var file := entry.trim_suffix(".remap").trim_suffix(".import")
		var path := "res://assets/hud/"+file
		if file.ends_with(".png"): textures[file.get_basename()] = load(path)
		elif file.ends_with(".svg"):
			if not FileAccess.file_exists(path):
				if ResourceLoader.exists(path):textures[file.get_basename()] = load(path)
				continue
			var vector_image := Image.new()
			if vector_image.load_svg_from_string(FileAccess.get_file_as_string(path)) == OK:
				textures[file.get_basename()] = ImageTexture.create_from_image(vector_image)
	load_pixel_skin()
	portrait_clip.clip_contents = true
	portrait_clip.mouse_filter = MOUSE_FILTER_IGNORE
	add_child(portrait_clip)
	add_child(chat)
	notice_overlay.mouse_filter = MOUSE_FILTER_IGNORE
	notice_overlay.add_theme_constant_override("separation",2)
	notice_overlay.resized.connect(layout_notices)
	add_child(notice_overlay)
	chat.placeholder_text = "Escribe aquí…"
	chat.max_length = 200
	chat.add_theme_font_override("font",regular)
	chat.add_theme_font_size_override("font_size",12)
	chat.add_theme_color_override("font_color",Color("454c52"))
	chat.add_theme_color_override("font_placeholder_color",Color("737b7f"))
	chat.add_theme_stylebox_override("normal",StyleBoxEmpty.new())
	chat.add_theme_stylebox_override("focus",StyleBoxEmpty.new())
	chat.text_submitted.connect(func(text):
		message_edited.emit("")
		message_submitted.emit(text)
		chat.clear()
		chat.release_focus())
	chat.text_changed.connect(func(text):message_edited.emit(text))
	for id in ROOM_AUX + ["chat_style","emoji"]:add_hit(id)
	resized.connect(layout)
	layout()

func load_pixel_skin() -> void:
	var entries = JSON.parse_string(FileAccess.get_file_as_string(PIXEL_ART+"hud-bundle.json"))
	if not entries is Dictionary:return
	for id in entries:
		var entry: Dictionary = entries[id]
		var path := PIXEL_ART+str(entry.path)
		if not ResourceLoader.exists(path):continue
		var texture := load(path) as Texture2D
		textures[id] = texture
		if int(entry.margin) == 0:continue
		var frame := StyleBoxTexture.new()
		frame.texture = texture
		frame.draw_center = not bool(entry.hollow)
		frame.axis_stretch_horizontal = StyleBoxTexture.AXIS_STRETCH_MODE_TILE
		frame.axis_stretch_vertical = StyleBoxTexture.AXIS_STRETCH_MODE_TILE
		for side in [SIDE_LEFT,SIDE_TOP,SIDE_RIGHT,SIDE_BOTTOM]:
			frame.set_texture_margin(side,float(entry.margin))
		skin_frames[id] = frame

func draw_button(icon: String, area: Rect2, face := "button-well") -> void:
	tex(face,area)
	var art_size := floorf(minf(area.size.x,area.size.y)*.64)
	tex("icon-"+icon,Rect2((area.get_center()-Vector2.ONE*art_size*.5).round(),Vector2.ONE*art_size))

func add_hit(id: String) -> void:
	var button := Button.new()
	button.flat = true
	button.mouse_default_cursor_shape = CURSOR_POINTING_HAND
	button.tooltip_text = {"home":"Salas","party":"Amigos y mensajes","settings":"Ajustes","catalog":"Tienda","trophy":"Ruta de recompensas","inventory":"Mis cosas","emoji":"Acciones y gestos","chat_style":"Estilo e historial del chat"}[id]
	button.pressed.connect(func():action.emit(id))
	for state in ["normal","hover","pressed","focus"]: button.add_theme_stylebox_override(state,StyleBoxEmpty.new())
	button.set_meta("action",id)
	buttons.append(button)
	add_child(button)

func rect(box: String, x: float, y: float, w: float, h: float) -> Rect2:
	var b: Rect2 = boxes[box]
	return Rect2(b.position+b.size*Vector2(x,y),b.size*Vector2(w,h))

func layout() -> void:
	var chat_width := clampf(size.x*.224,216,440)
	var wallet_width := clampf(size.x*.255,238,454)
	var identity_width := clampf(size.x*.1872,264,360)
	var chat_height := chat_width*162/665
	var wallet_height := wallet_width*303/918
	boxes = {
		"identity":Rect2(12,16,identity_width,identity_width*215/622),
		"chat":Rect2(12,size.y-12-chat_height,chat_width,chat_height),
		"wallet":Rect2(size.x-12-wallet_width,size.y-12-wallet_height,wallet_width,wallet_height)
	}
	var hit := {"chat_style":rect("chat",.038,.30,.105,.42),"emoji":rect("chat",.857,.30,.105,.42)}
	for index in ROOM_AUX.size():hit[ROOM_AUX[index]] = auxiliary_rect(index)
	for button in buttons:
		var area: Rect2 = hit[button.get_meta("action")]
		button.position = area.position
		button.size = area.size
	var field := rect("chat",.17143,.25309,.65714,.51235)
	chat.position = field.position+Vector2(6,0)
	chat.size = field.size-Vector2(12,0)
	portrait_clip.position = rect("identity",.037,.093,.244,.726).position
	portrait_clip.size = rect("identity",.037,.093,.244,.726).size
	if is_instance_valid(portrait):portrait.position = portrait_clip.size*Vector2(.5,1.26)
	layout_notices()
	queue_redraw()

func layout_notices() -> void:
	if not boxes.has("chat"):return
	var area: Rect2 = boxes.chat
	notice_overlay.custom_minimum_size.x = maxf(1,area.size.x-8)
	notice_overlay.position = Vector2(area.position.x+4,area.position.y-notice_overlay.size.y-5)

func post_notice(value: String) -> void:
	if value.strip_edges().is_empty():return
	while notices.size() >= 6:remove_notice()
	var line := Label.new()
	line.text = value
	line.mouse_filter = MOUSE_FILTER_IGNORE
	line.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	line.add_theme_font_override("font",regular)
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

func set_portrait(avatar: Node2D) -> void:
	if is_instance_valid(portrait): portrait.queue_free()
	portrait = avatar
	portrait.z_index = 0
	portrait.process_mode = Node.PROCESS_MODE_DISABLED
	portrait_clip.add_child(portrait)
	layout()

func _process(delta: float) -> void:
	redraw_clock += delta
	if redraw_clock < .1:return
	redraw_clock = 0
	var now := Time.get_ticks_msec()/1000.0
	while not notices.is_empty() and now >= notices[0].until:remove_notice()
	for entry in notices:
		entry.line.modulate.a = clampf(float(entry.until)-now,0.0,1.0)

func tex(id: String, area: Rect2, canvas: CanvasItem = null) -> void:
	var target: CanvasItem = self if canvas == null else canvas
	if skin_frames.has(id):
		target.draw_style_box(skin_frames[id],Rect2(area.position.round(),area.size.round()))
	elif textures.has(id) and textures[id] != null:
		target.draw_texture_rect(textures[id],Rect2(area.position.round(),area.size.round()),false)

func auxiliary_rect(index: int) -> Rect2:
	return rect("wallet",.042+index*.156,.415,.142,.475)

func text(value: String, area: Rect2, font_size := 12, color := Color.WHITE, center := false, canvas: CanvasItem = null) -> void:
	var width: float = bold.get_string_size(value,HORIZONTAL_ALIGNMENT_LEFT,-1,font_size).x
	if width > area.size.x:
		font_size = maxi(8,floori(font_size*area.size.x/width))
		width = bold.get_string_size(value,HORIZONTAL_ALIGNMENT_LEFT,-1,font_size).x
	var pos := area.position+Vector2((area.size.x-width)/2 if center else 0,(area.size.y+font_size*.65)/2)
	var target: CanvasItem = self if canvas == null else canvas
	target.draw_string(bold,pos+Vector2(1,1),value,HORIZONTAL_ALIGNMENT_LEFT,-1,font_size,Color("101419"))
	target.draw_string(bold,pos,value,HORIZONTAL_ALIGNMENT_LEFT,-1,font_size,color)

func _draw() -> void:
	if boxes.is_empty():return
	tex("portrait-panel",rect("identity",0,0,.297,1))
	tex("level-plate",rect("identity",.112,.787,.095,.279))
	text(level,rect("identity",.112,.787,.095,.279),13,Color("fff2c8"),true)
	tex("wallet-panel",boxes.wallet)
	for index in ROOM_AUX.size():
		var id: String = ROOM_AUX[index]
		draw_button("backpack" if id == "inventory" else id,auxiliary_rect(index))
	for i in range(WALLET_ICONS.size()):
		var start: float = WALLET_STARTS[i]
		tex("wallet-balance",rect("wallet",start-.035,.045,.45,.30))
		var icon_area := rect("wallet",start,.078,.074,.228)
		var icon_size := minf(icon_area.size.x,icon_area.size.y)
		tex("icon-"+WALLET_ICONS[i],Rect2(icon_area.get_center()-Vector2.ONE*icon_size*.5,Vector2.ONE*icon_size))
		text(balances[i],rect("wallet",start+.089,.05,.30,.29),13,Color("ffe9bd") if i == 0 else Color("c8f9ed"))
	tex("chat-panel",boxes.chat)
	tex("chat-field",rect("chat",.17143,.25309,.65714,.51235))
	draw_button("chat",rect("chat",.038,.30,.105,.42))
	draw_button("emoji",rect("chat",.857,.30,.105,.42))
