extends Node
## Original sticky artwork, native controls and the authoritative wall-item protocol.
const COLORS := ["9CCEFF","FF9CFF","9CFF9C","FFFF33"]
const SKINS := {"post_it_shakesp":"shakesp","post_it_dreams":"dreams","post_it_xmas":"christmas","post_it_vd":"heart","post_it_juninas":"juninas"}
var game
var pending_id := 0
var item_id := 0
var window: Window
var background: TextureRect
var editor: TextEdit
var color := "FFFF33"
var saved := ""
var textures: Dictionary = {}
var dragging := false

func texture(name: String) -> Texture2D:
	if not textures.has(name):
		textures[name] = load("res://assets/ui/stickies/stickie-"+name+".png")
	return textures.get(name)

func open(id: int) -> void:
	if not game.objects.has(id): return
	close()
	pending_id = id
	game.net.send(3964,[id])

func receive(id: int, payload: String) -> void:
	if id != pending_id or not game.objects.has(id): return
	var parts := payload.split(" ",true,1)
	color = parts[0] if parts[0] in COLORS else "FFFF33"
	var text: String = parts[1] if parts.size() > 1 else ""
	if is_instance_valid(window): close(false)
	item_id = id; pending_id = id; saved = color+" "+text
	var editable: bool = game.room_rights > 0 or game.objects[id].owner_id == game.self_id
	window = Window.new(); window.title = "Nota adhesiva"; window.borderless = true
	window.size = Vector2i(185,178); window.unresizable = true; window.position = Vector2i(25,90)
	window.close_requested.connect(close); game.add_child(window)
	background = TextureRect.new(); background.size = Vector2(185,178)
	background.mouse_filter = Control.MOUSE_FILTER_IGNORE; background.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	window.add_child(background); update_skin()
	var header := Control.new(); header.position = Vector2(1,1); header.size = Vector2(183,18)
	header.gui_input.connect(func(event):
		if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT: dragging = event.pressed
		if event is InputEventMouseMotion and dragging: window.position += Vector2i(event.relative))
	window.add_child(header)
	var close_button := icon("close",Vector2(167,4),close); close_button.tooltip_text = "Cerrar"
	if editable:
		var trash := icon("trash",Vector2(7,4),func():game.net.send(3336,[item_id]); close(false))
		trash.tooltip_text = "Eliminar nota"
		for n in range(COLORS.size() if game.objects[id].library == "post_it" else 0):
			var next: String = COLORS[n]
			var button := Button.new(); button.position = Vector2(24+n*15,4); button.size = Vector2(10,10)
			var style := StyleBoxFlat.new(); style.bg_color = Color(next); style.set_border_width_all(1); style.border_color = Color.BLACK
			for state in ["normal","hover","pressed","focus"]: button.add_theme_stylebox_override(state,style)
			button.pressed.connect(func():color = next; update_skin(); save())
			window.add_child(button)
	editor = TextEdit.new(); editor.position = Vector2(8,22); editor.size = Vector2(169,145)
	editor.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY; editor.editable = editable
	editor.add_theme_font_size_override("font_size",12)
	for state in ["normal","focus","read_only"]: editor.add_theme_stylebox_override(state,StyleBoxEmpty.new())
	for state in ["font_color","font_readonly_color"]: editor.add_theme_color_override(state,Color.BLACK)
	editor.text = text; editor.focus_exited.connect(save)
	editor.text_changed.connect(limit_text)
	window.add_child(editor); window.show()

func limit_text() -> void:
	# The original server enforces 366 UTF-16 code units, including emoji.
	var units := 0; var end := 0
	for n in range(editor.text.length()):
		units += 2 if editor.text.unicode_at(n) > 65535 else 1
		if units > 366: break
		end = n+1
	if end < editor.text.length(): editor.text = editor.text.substr(0,end); editor.set_caret_column(end)

func icon(name: String, position: Vector2, action: Callable) -> TextureButton:
	var button := TextureButton.new(); button.texture_normal = texture(name); button.position = position
	button.pressed.connect(action); window.add_child(button); return button

func update_skin() -> void:
	var library: String = game.objects[item_id].library
	var skin: String = SKINS.get(library,["blue","pink","green","yellow"][maxi(0,COLORS.find(color))])
	background.texture = texture(skin)

func save() -> void:
	if not is_instance_valid(editor) or not editor.editable or not game.objects.has(item_id): return
	limit_text()
	var payload := color+" "+editor.text
	if payload == saved: return
	saved = payload; game.net.send(3666,[item_id,color,editor.text])

func close(persist := true) -> void:
	if persist: save()
	if is_instance_valid(window):
		# Suppress the focus-exit save when a room/session is being cleared.
		if is_instance_valid(editor): editor.editable = false
		window.hide(); window.queue_free()
	window = null; editor = null; item_id = 0; pending_id = 0; dragging = false
