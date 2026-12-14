extends Control
## Editable room grid. The server verifies ownership and commits the model.
const Ui = preload("res://scripts/ui_lifecycle.gd")
const CELL_SIZE := 22
const MAX_SIDE := 64
const LEVELS := "0123456789abcdefghijklmnopqrstuvwyz"
const FONT = preload("res://assets/Ubuntu-b.ttf")

var game
var rows := PackedStringArray()
var door := Vector2i.ZERO
var version := ""
var room_id := 0
var room_generation := 0
var tool: OptionButton
var height: SpinBox
var direction: OptionButton
var feedback: Label
var save_button: Button
var hover_cell := Vector2i(-1,-1)
var saving := false

func populate(content: VBoxContainer, owner_game, data: Dictionary) -> void:
	game = owner_game
	room_id = int(data.roomId)
	room_generation = game.native_room.generation
	version = str(data.version)
	rows = str(data.heightmap).split("\r")
	door = Vector2i(int(data.door[0]),int(data.door[1]))
	var dimensions: HBoxContainer = game.services.row(content)
	field_label(dimensions,"Ancho")
	var width := number(dimensions,rows[0].length(),1,MAX_SIDE)
	field_label(dimensions,"Fondo")
	var depth := number(dimensions,rows.size(),1,MAX_SIDE)
	game.services.button(dimensions,"Aplicar tamaño",func():resize_plan(int(width.value),int(depth.value)))

	var toolbar: HBoxContainer = game.services.row(content)
	tool = OptionButton.new()
	for caption in ["Pintar casillas","Borrar casillas","Colocar entrada"]:tool.add_item(caption)
	toolbar.add_child(tool)
	field_label(toolbar,"Altura")
	height = number(toolbar,0,0,34)
	field_label(toolbar,"Orientación")
	direction = OptionButton.new()
	for caption in ["Norte","Noreste","Este","Sureste","Sur","Suroeste","Oeste","Noroeste"]:direction.add_item(caption)
	direction.select(int(data.direction))
	toolbar.add_child(direction)
	game.services.note(content,"Pinta las casillas y marca la entrada. Usa Borrar para quitar suelo.")
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.follow_focus = true
	content.add_child(scroll)
	scroll.add_child(self)
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	mouse_default_cursor_shape = CURSOR_CROSS
	mouse_exited.connect(func():hover_cell = Vector2i(-1,-1);queue_redraw())
	resize_grid()
	feedback = game.services.note(content,"")
	save_button = game.services.button(content,"Guardar",save)

func field_label(parent: Control,caption: String) -> void:
	var label := Label.new()
	label.text = caption
	parent.add_child(label)

func number(parent: Control,value: int,minimum: int,maximum: int) -> SpinBox:
	var field := SpinBox.new()
	field.min_value = minimum
	field.max_value = maximum
	field.value = value
	field.custom_minimum_size.x = 55
	parent.add_child(field)
	return field

func resize_grid() -> void:
	custom_minimum_size = Vector2(rows[0].length()*CELL_SIZE,rows.size()*CELL_SIZE)
	queue_redraw()

func resize_plan(width: int,depth: int) -> void:
	if saving:return
	if door.x >= width or door.y >= depth:
		feedback.text = "Mueve la entrada antes de reducir el plano."
		return
	rows.resize(depth)
	for y in depth:
		rows[y] = rows[y].left(width).rpad(width,"x")
	resize_grid()

func _gui_input(event: InputEvent) -> void:
	if saving:return
	if event is InputEventMouseMotion:
		hover_cell = Vector2i((event.position/CELL_SIZE).floor())
		if event.button_mask & MOUSE_BUTTON_MASK_LEFT and tool.selected != 2:paint(hover_cell)
		queue_redraw()
	elif event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
		paint(Vector2i((event.position/CELL_SIZE).floor()))
		accept_event()

func paint(at: Vector2i) -> void:
	if not Rect2i(0,0,rows[0].length(),rows.size()).has_point(at):return
	if tool.selected == 2:
		if rows[at.y][at.x] == "x":
			feedback.text = "La entrada necesita una casilla de suelo."
			return
		door = at
	else:
		if tool.selected == 1 and at == door:
			feedback.text = "Mueve la entrada antes de borrar esa casilla."
			return
		var symbol := "x" if tool.selected == 1 else LEVELS[int(height.value)]
		rows[at.y] = rows[at.y].left(at.x)+symbol+rows[at.y].substr(at.x+1)
	feedback.text = ""
	queue_redraw()

func _draw() -> void:
	for y in rows.size():
		for x in rows[y].length():
			var at := Vector2i(x,y)
			var symbol := rows[y][x]
			var tile := Rect2(Vector2(at*CELL_SIZE),Vector2.ONE*CELL_SIZE).grow(-1)
			var tile_color := Color("212d30") if symbol == "x" else Color("3d6659").lightened(float(LEVELS.find(symbol))*.016)
			draw_rect(tile,Color("b58d43") if at == door else tile_color)
			if symbol != "x":
				draw_string(FONT,tile.position+Vector2(5,15),"E" if at == door else symbol.to_upper(),HORIZONTAL_ALIGNMENT_LEFT,-1,12,Color("fff3c6"))
			if at == hover_cell:draw_rect(tile,Color("f8d387"),false,1.0)

func save() -> void:
	if saving:return
	if not game.native_room.active or game.native_room.generation != room_generation:
		feedback.text = "Vuelve a abrir el editor desde tu sala."
		return
	saving = true
	save_button.disabled = true
	feedback.text = "Guardando plano…"
	var result: Dictionary = await game.cms.native.request("rooms.floor.save",{
		"roomId":room_id,"heightmap":"\r".join(rows),"door":[door.x,door.y],
		"direction":direction.selected,"version":version,
	})
	if not Ui.current(self):return
	saving = false
	save_button.disabled = false
	if result.has("error"):
		feedback.text = error_message(str(result.error))
	else:
		version = str(result.version)
		feedback.text = "Plano guardado."

static func error_message(error: String) -> String:
	return {
		"room_owner_required":"Solo el dueño puede editar este plano.",
		"room_session_required":"Entra a tu sala para editar el plano.",
		"floor_furniture_conflict":"Retira o mueve los muebles de las casillas que cambiaste.",
		"floor_occupied":"Hay un avatar o una mascota en una casilla que cambiaste.",
		"invalid_floor_entrance":"Deja una casilla libre y a la misma altura delante de la entrada.",
		"invalid_floor_plan":"Revisa el tamaño, las alturas y la entrada del plano.",
		"floor_plan_changed":"El plano cambió. Cierra el editor y vuelve a abrirlo.",
		"floor_plan_unsupported":"El tamaño o la forma de este plano no se puede editar aquí.",
		"database_commit_uncertain":"Vuelve a abrir el plano para confirmar el guardado.",
	}.get(error,"No se pudo guardar o cargar el plano.")
