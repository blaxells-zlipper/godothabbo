extends Node
const FloorEditor = preload("res://scripts/room_floor_editor.gd")
const Ui = preload("res://scripts/ui_lifecycle.gd")
## Native game windows. All mutations go through the authoritative server.
var game
var room_texts: Dictionary = {}

func localize_categories(source: Array) -> Array:
	if room_texts.is_empty(): room_texts = game.bank.json_file(game.bank.root.path_join("gamedata/ExternalTexts.json"))
	var result: Array = []
	for entry in source:
		var value: Dictionary = entry.duplicate(true); var caption := str(value.name)
		if caption.begins_with("${") and caption.ends_with("}"): caption = str(room_texts.get(caption.substr(2,caption.length()-3),caption))
		value.name = caption; result.append(value)
	return result
var windows: Dictionary = {}
var views: Dictionary = {}
var friends: Dictionary = {}
var requests: Dictionary = {}
var conversations: Dictionary = {}
var inventory: Dictionary = {}
var navigator: Array = []
var categories: Array = []
var room_options: Dictionary = {}
var catalog_pages: Array = []
var offers: Array = []
var catalog_page := -1
var trade: Dictionary = {}
var placement: Dictionary = {}
var catalog_placement_queue: Array[Dictionary] = []
var catalog_preferences := ConfigFile.new()
var catalog_preferences_loaded := false
var identity: Dictionary = {}
var initialized := false
var definitions_loading := false
var native_catalog_generation := 0
var native_offer_generation := 0
var native_offer_cursor := 0
var native_offer_loading_page := -1
var theme := Theme.new()
var list_icons = preload("res://scripts/list_icons.gd").new()

func reset_session() -> void:
	list_icons.reset()
	native_catalog_generation += 1; native_offer_generation += 1; native_offer_cursor = 0; native_offer_loading_page = -1
	for win in windows.values():
		Ui.retire(win)
	windows.clear(); views.clear(); friends.clear(); requests.clear(); conversations.clear()
	inventory.clear(); navigator.clear(); categories.clear(); room_options.clear(); catalog_pages.clear(); offers.clear()
	trade.clear(); placement.clear(); identity.clear(); initialized = false

func _ready() -> void:
	theme = preload("res://scripts/client_window_skin.gd").create_theme()
	list_icons.resolve = item_icon

func _process(_delta: float) -> void:
	list_icons.process()

func window(key: String, caption: String, dimensions := Vector2i(620,480),force_pixel := false) -> VBoxContainer:
	var previous = windows.get(key)
	var previous_position: Variant = null
	if Ui.current(previous):
		if previous.visible:previous_position = previous.position
		Ui.retire(previous)
	var pixel: bool = force_pixel
	var skin := preload("res://scripts/client_window_skin.gd")
	var window_theme: Theme = skin.classic_pixel_theme() if pixel else theme
	var win := Window.new()
	win.title = caption
	var available := Vector2i(game.get_viewport_rect().size)-Vector2i(16,16)
	dimensions = dimensions.min(available.max(Vector2i(260,200)))
	win.size = dimensions
	win.min_size = Vector2i(mini(360,dimensions.x),mini(200,dimensions.y))
	win.transient = true
	win.theme = window_theme
	win.set_meta("classic_pixel_skin",pixel)
	win.set_meta("retained_position",previous_position != null)
	game.ui.add_child(win)
	windows[key] = win
	win.close_requested.connect(func():
		if windows.get(key) != win:return
		if key == "trade" and not trade.is_empty():
			if game.native_room.enabled: game.native_trade.request_cancel()
			else: game.net.send(2341,[])
		windows.erase(key)
		if key == "catalog":native_catalog_generation += 1;native_offer_generation += 1
		if key == "room_settings":game.native_room.editor_generation += 1
		Ui.retire(win))
	var box: VBoxContainer = skin.install(win,window_theme,pixel)
	win.popup_centered()
	if previous_position != null:win.position = (previous_position as Vector2i).clamp(Vector2i.ZERO,(available-win.size).max(Vector2i.ZERO))
	return box

func note(parent: Node, value: String) -> Label:
	var label := Label.new()
	label.text = value
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	parent.add_child(label)
	return label

func input(parent: Node, placeholder: String, value := "") -> LineEdit:
	var field := LineEdit.new()
	field.placeholder_text = placeholder
	field.text = value
	parent.add_child(field)
	return field

func row(parent: Node) -> HBoxContainer:
	var box := HBoxContainer.new()
	parent.add_child(box)
	return box

func flowing_controls(parent: Node) -> HFlowContainer:
	var controls := HFlowContainer.new();controls.add_theme_constant_override("h_separation",5);controls.add_theme_constant_override("v_separation",5)
	parent.add_child(controls);return controls

func tab(parent: Node,label: String,callback: Callable,selected := false) -> Button:
	var control := button(parent,label,callback)
	preload("res://scripts/client_window_skin.gd").style_tab(control,selected)
	return control

func tab_page(tabs: TabContainer,label: String) -> VBoxContainer:
	var content := VBoxContainer.new()
	content.name = label
	tabs.add_child(content)
	return content

func list(parent: Node) -> ItemList:
	var items := ItemList.new()
	items.size_flags_vertical = Control.SIZE_EXPAND_FILL
	items.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	parent.add_child(items)
	return items

func button(parent: Node, label: String, callback: Callable) -> Button:
	return game.add_button(parent,label,callback)

func notify(value: String) -> VBoxContainer:
	game.status.text = value
	var content := window("notice","Hitty",Vector2i(440,180));note(content,value);return content

func online() -> bool:
	if game.net.online: return true
	if game.native_room.enabled: notify("Esta opción todavía no está disponible en esta sala."); return false
	game.show_connect()
	return false

func resolve_figure(avatar, figure: String) -> void:
	while definitions_loading:
		await get_tree().create_timer(.05).timeout
		if not is_instance_valid(avatar): return
	if game.figure_known(figure):
		if avatar.wanted_figure == figure: avatar.set_figure(figure)
		return
	definitions_loading = true
	var definitions: Dictionary = await game.cms.native.request("economy.equipment.definitions")
	if not definitions.has("error"):
		for set_type in definitions.get("setTypes",[]):
			if not game.metadata.sets.has(set_type.type): continue
			for definition in set_type.get("sets",[]): game.metadata.sets[set_type.type].sets[str(int(definition.id))] = definition
		for palette in definitions.get("palettes",[]):
			var key := str(int(palette.id))
			if not game.metadata.palettes.has(key): game.metadata.palettes[key] = {}
			for color in palette.colors: game.metadata.palettes[key][str(int(color.id))] = color.hexCode
	definitions_loading = false
	if is_instance_valid(avatar) and avatar.wanted_figure == figure and not definitions.has("error"): avatar.set_figure(figure)

func item_name(item: Dictionary) -> String:
	var data: Dictionary = (game.wall_furniture_data if str(item.get("type","")).to_upper() == "I" else game.furniture_data).get(str(int(item.get("sprite_id",0))),{})
	var label: String = data.get("name",data.get("classname",item.get("name","Objeto #"+str(item.get("id",0)))))
	var serial := str(item.get("limited_data","0:0")).split(":")
	if serial.size() == 2 and int(serial[0]) > 0: label += " · Limitado #%d / %d" % [int(serial[1]),int(serial[0])]
	return label

func item_icon(item: Dictionary) -> Texture2D:
	var library: String = game.bank.furniture_classname(item).get_slice("*",0)
	library = game.bank.furniture_library(library)
	if library.is_empty(): return null
	var sprite: Dictionary = game.bank.sprite("furniture",library,library+"_icon")
	if sprite.is_empty(): sprite = game.bank.sprite("furniture",library,library+"_icon_a")
	if sprite.is_empty() and library == "s_snowball_machine":sprite = game.bank.sprite("furniture",library,library+"_32_a_0_0")
	return sprite.get("texture",null)

func show_rooms() -> void:
	if game.native_room.enabled: show_native_rooms(); return
	if not game.net.online:
		game.show_rooms()
		return
	var content := window("rooms","Salas")
	var tabs := row(content)
	button(tabs,"Mis salas",func():search_rooms("myworld_view",""))
	button(tabs,"Salas ocupadas",func():search_rooms("hotel_view",""))
	button(tabs,"Crear sala",show_create_room)
	button(tabs,"Juegos",game.minigames.show_launcher)
	var search := input(content,"Buscar salas…")
	search.text_submitted.connect(func(value):search_rooms("hotel_view",value))
	views.rooms = list(content)
	views.rooms.item_activated.connect(func(index):
		var data: Dictionary = views.rooms.get_item_metadata(index)
		if int(data.id) == 1576: game.minigames.open("lido"); return
		var password := ""
		if int(data.get("door",0)) == 2:
			var prompt := window("room_password","Contraseña de la sala",Vector2i(400,180))
			var field := input(prompt,"Contraseña")
			field.secret = true
			button(prompt,"Entrar",func():game.net.send(2312,[int(data.id),field.text]); windows.room_password.queue_free())
		else: game.net.send(2312,[int(data.id),password]))
	search_rooms("myworld_view","")

func show_native_rooms() -> void:
	var content := window("rooms","Navegador",Vector2i(505,480),true)
	var tabs := row(content)
	var scopes := ButtonGroup.new()
	var all_rooms := button(tabs,"Todas las salas",func():pass)
	var my_rooms := button(tabs,"Mis salas",func():pass)
	for tab in [all_rooms,my_rooms]:
		tab.toggle_mode = true
		tab.button_group = scopes
		tab.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	all_rooms.set_pressed_no_signal(true)
	var create := button(tabs,"Crear sala",show_create_room)
	create.disabled = true

	var search_row := row(content)
	var filter := OptionButton.new()
	var filters := ["any","name","owner","tag","group","official"]
	for choice in ["Todo","Nombre","Propietario","Etiqueta","Grupo","Oficiales"]:
		filter.add_item(choice)
	search_row.add_child(filter)
	var search := input(search_row,"Buscar salas…")
	search.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	search.max_length = 64
	var submit := button(search_row,"Buscar",func():pass)

	var header := row(content)
	var caption := note(header,"")
	caption.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var layout := button(header,"Miniaturas",func():pass)
	layout.toggle_mode = true
	layout.tooltip_text = "Cambiar entre lista y miniaturas"
	var feedback := note(content,"Cargando salas…")

	var rooms := Tree.new()
	rooms.name = "RoomDirectory"
	rooms.hide_root = true
	rooms.columns = 4
	rooms.set_column_titles_visible(true)
	rooms.set_column_title(0,"En sala")
	rooms.set_column_title(1,"Sala")
	rooms.set_column_title(2,"Propietario")
	rooms.set_column_expand(0,false)
	rooms.set_column_custom_minimum_width(0,52)
	rooms.set_column_expand(2,false)
	rooms.set_column_custom_minimum_width(2,102)
	rooms.set_column_expand(3,false)
	rooms.set_column_custom_minimum_width(3,44)
	rooms.size_flags_vertical = Control.SIZE_EXPAND_FILL
	content.add_child(rooms)
	views.rooms = rooms

	var tiles := list(content)
	tiles.name = "RoomThumbnails"
	tiles.max_columns = 3
	tiles.fixed_column_width = 120
	tiles.fixed_icon_size = Vector2i(80,49)
	tiles.icon_mode = ItemList.ICON_MODE_TOP
	tiles.max_text_lines = 2
	tiles.hide()

	var footer := row(content)
	var more := button(footer,"Ver más salas",func():pass)
	more.hide()
	var games := button(footer,"Juegos",game.minigames.show_launcher)
	games.hide()
	var directory := {"request":0,"rooms":[],"next":0,"filter":"any","query":""}
	var placeholder := hotel_art("thumbnail_placeholder.png")
	var populate := func():
		rooms.clear()
		tiles.clear()
		var root := rooms.create_item()
		var sorted: Array = directory.rooms.duplicate()
		sorted.sort_custom(func(first,second):
			var online_first := int(first.get("users",0))
			var online_second := int(second.get("users",0))
			if online_first != online_second:return online_first > online_second
			return str(first.name).naturalnocasecmp_to(str(second.name)) < 0)
		for room in sorted:
			var name := str(room.name)
			var owner := str(room.owner_name)
			var people := int(room.get("users",0))
			var item := rooms.create_item(root)
			item.set_text(0,str(people))
			item.set_text_alignment(0,HORIZONTAL_ALIGNMENT_CENTER)
			var occupancy := float(people)/maxf(1.0,float(room.get("users_max",1)))
			item.set_custom_bg_color(0,Color("784c39") if occupancy >= .9 else Color("405935") if people > 0 else Color("354141"))
			item.set_text(1,name)
			item.set_tooltip_text(1,name)
			item.set_text(2,owner)
			item.set_tooltip_text(2,owner)
			item.set_metadata(1,room)
			for column in [0,2,3]:item.set_selectable(column,false)
			var access := str(room.state)
			if access in ["locked","password","invisible"]:
				item.set_icon(3,hotel_art("room_"+access+".png"))
			item.add_button(3,hotel_art("info.png"),0,false,"Información de la sala")
			if layout.button_pressed:
				var preview: Texture2D = game.camera_windows.original_texture("thumbnail/%d.png" % int(room.id))
				var at := tiles.add_item("%s · %d" % [name,people],preview if preview != null else placeholder)
				tiles.set_item_metadata(at,room)
				tiles.set_item_tooltip(at,name+" · "+owner)
		var has_rows := not sorted.is_empty()
		rooms.visible = has_rows and not layout.button_pressed
		tiles.visible = has_rows and layout.button_pressed
		layout.text = "Lista" if layout.button_pressed else "Miniaturas"
		feedback.text = "Aún no tienes salas." if my_rooms.button_pressed and str(directory.query).is_empty() and directory.filter == "any" else "No hay salas que coincidan."
		feedback.visible = not has_rows
		more.visible = int(directory.next) > 0
		caption.text = "%d sala" % sorted.size() if sorted.size() == 1 else "%d salas" % sorted.size()

	var load_rooms := func(append: bool):
		directory.request += 1
		var request := int(directory.request)
		if not append:
			directory.filter = filters[filter.selected]
			directory.query = search.text.strip_edges()
			directory.rooms.clear()
			directory.next = 0
			populate.call()
		feedback.text = "Cargando salas…"
		feedback.visible = true
		more.disabled = true
		var params := {"scope":"mine" if my_rooms.button_pressed else "all","filter":directory.filter,"query":directory.query,"afterRoomId":int(directory.next) if append else 0}
		var result: Dictionary = await game.cms.native.request("rooms.list",params)
		if not Ui.current(content) or int(directory.request) != request:return
		more.disabled = false
		if result.has("error"):
			feedback.text = "No se pudieron cargar las salas. Pulsa Buscar para reintentar."
			return
		create.disabled = not result.get("canManage",false)
		directory.rooms.append_array(result.rooms)
		directory.next = int(result.get("nextRoomId",0))
		populate.call()

	submit.pressed.connect(load_rooms.bind(false))
	search.text_submitted.connect(func(_query):load_rooms.call(false))
	all_rooms.pressed.connect(load_rooms.bind(false))
	my_rooms.pressed.connect(load_rooms.bind(false))
	more.pressed.connect(load_rooms.bind(true))
	layout.toggled.connect(func(_active):populate.call())
	rooms.item_mouse_selected.connect(func(_position,mouse_button):
		var item := rooms.get_selected()
		if mouse_button == MOUSE_BUTTON_LEFT and item != null:visit_navigator_room(item.get_metadata(1)))
	rooms.button_clicked.connect(func(item,_column,_id,_mouse_button):show_navigator_info(item.get_metadata(1)))
	tiles.item_clicked.connect(func(index,_position,mouse_button):
		var room: Dictionary = tiles.get_item_metadata(index)
		if mouse_button == MOUSE_BUTTON_LEFT:visit_navigator_room(room)
		elif mouse_button == MOUSE_BUTTON_RIGHT:show_navigator_info(room))
	await load_rooms.call(false)
	if not Ui.current(content):return
	var available: Array = await game.minigames.available_games()
	if Ui.current(content):games.visible = not available.is_empty()

func visit_navigator_room(data: Dictionary) -> void:
	if str(data.state) == "password" and int(data.owner_id) != int(game.self_id):
		native_room_password(int(data.id))
	else:
		await game.native_room.open(int(data.id))

func show_navigator_info(data: Dictionary) -> void:
	var content := window("navigator_info",str(data.name),Vector2i(292,196),true)
	note(content,"%s · %d/%d" % [str(data.owner_name),int(data.get("users",0)),int(data.get("users_max",0))])
	var description := str(data.get("description",""))
	if not description.is_empty():note(content,description)
	if int(data.owner_id) == int(game.self_id):
		button(content,"Ajustes de la sala",func():game.native_room.edit(int(data.id)))
	button(content,"Entrar",visit_navigator_room.bind(data))

static func hotel_art(file: String) -> Texture2D:
	var path := "res://assets/hotel-ui/"+file
	return load(path) as Texture2D if ResourceLoader.exists(path) else null

func show_room_sales(after: int) -> void:
	var content := window("rooms_for_sale","Salas en venta",Vector2i(610,460))
	var feedback := note(content,"Cargando salas en venta…")
	var result: Dictionary = await game.cms.native.request("rooms.sale.list",{"afterRoomId":after})
	if not Ui.current(content):return
	if result.has("error"):
		feedback.text = "No se pudo abrir la lista de salas en venta."
		button(content,"Reintentar",show_room_sales.bind(after))
		return
	if result.rooms.is_empty():
		feedback.text = "No hay salas en venta."
	else:
		feedback.text = "Elige una sala para visitarla."
		var offers := list(content)
		for offer in result.rooms:
			var label := "%s · %s · %d %s" % [offer.name,offer.owner_name,int(offer.price),str(result.currencyName)]
			offers.add_item(label)
			offers.set_item_metadata(offers.item_count-1,offer)
			offers.set_item_tooltip(offers.item_count-1,str(offer.description))
		var visit := func(index: int):
			var data: Dictionary = offers.get_item_metadata(index)
			if str(data.state)=="password" and int(data.owner_id)!=game.self_id:native_room_password(int(data.id))
			else:await game.native_room.open(int(data.id))
		offers.item_activated.connect(visit)
		button(content,"Visitar sala",func():
			if not offers.get_selected_items().is_empty():visit.call(offers.get_selected_items()[0]))
	var controls := row(content)
	if after>0:button(controls,"Volver al inicio",show_room_sales.bind(0))
	if int(result.get("nextRoomId",0))>0:button(controls,"Más salas",show_room_sales.bind(int(result.nextRoomId)))
	button(controls,"Actualizar",show_room_sales.bind(after))

func search_rooms(context: String, query: String) -> void:
	game.net.send(2110,[])
	game.net.send(249,[context,query])

func show_create_room() -> void:
	var content := window("create_room","Crear sala",Vector2i(520,340))
	var feedback := note(content,"Cargando opciones de salas…")
	var meta: Dictionary = {}
	if game.native_room.enabled:
		meta = await game.cms.native.request("rooms.metadata")
		if not Ui.current(content):return
		if meta.has("error"):
			feedback.text = "No se pudieron cargar las opciones de salas. "+str(meta.error)
			button(content,"Reintentar",show_create_room)
			return
		categories = localize_categories(meta.categories)
	feedback.text = "Elige el nombre, categoría y modelo de tu sala."
	var name_field := input(content,"Nombre de la sala")
	var description := input(content,"Descripción")
	name_field.max_length = 25
	description.max_length = 128
	var category := OptionButton.new()
	for data in categories:
		category.add_item(data.name,int(data.id))
	content.add_child(category)
	var models := OptionButton.new()
	if game.native_room.enabled:
		for model in meta.models: models.add_item(str(model.name))
	else:
		for id in ["model_a","model_b","model_c","model_d","model_e","model_f","model_g","model_h","model_i","model_j","model_k","model_l","model_m","model_n","model_o","model_p","model_q","model_r","model_s","model_t"]: models.add_item(id)
	content.add_child(models)
	var visitors := SpinBox.new()
	visitors.min_value = 10; visitors.max_value = 50; visitors.value = 25
	content.add_child(visitors)
	button(content,"Crear",func():
		if name_field.text.strip_edges().is_empty(): return
		if category.item_count == 0: return
		if game.native_room.enabled:
			var result: Dictionary = await game.native_room.create({"name":name_field.text,"description":description.text,"model":models.get_item_text(models.selected),"category":category.get_selected_id(),"capacity":int(visitors.value),"trade":2})
			if not result.has("error") and Ui.current(content):Ui.retire(content.get_window())
		else: game.net.send(2752,[name_field.text,description.text,models.get_item_text(models.selected),category.get_selected_id(),int(visitors.value),2]))

func show_friends() -> void:
	if game.native_room.enabled: show_native_friends(); return
	if not online(): return
	var content := window("friends","Amigos y mensajes")
	var request_name := input(content,"Nombre para añadir a amigos")
	button(content,"Enviar solicitud",func():game.net.send(3157,[request_name.text]))
	views.friends = list(content)
	views.friends.item_activated.connect(func(index):
		var data: Dictionary = views.friends.get_item_metadata(index)
		if data.get("request",false): game.net.send(137,[1,int(data.id)])
		else: show_conversation(int(data.id)))
	var actions := row(content)
	button(actions,"Mensaje",func():friend_action("message"))
	button(actions,"Seguir",func():friend_action("follow"))
	button(actions,"Aceptar",func():friend_action("accept"))
	button(actions,"Rechazar",func():friend_action("decline"))
	button(actions,"Eliminar",func():friend_action("remove"))
	refresh_friends()
	game.net.send(1419,[])
	game.net.send(2448,[])

func native_room_password(id: int) -> void:
	var content := window("room_password","Contraseña de la sala",Vector2i(390,190))
	var field := input(content,"Contraseña"); field.secret = true; field.secret_character = "*"
	button(content,"Entrar",func():game.native_room.open(id,field.text); windows.room_password.queue_free())

func show_native_friends() -> void:
	var content := window("friends","Amigos",Vector2i(250,300),true)
	var tab := note(content,"Amigos  ▾")
	tab.autowrap_mode = TextServer.AUTOWRAP_OFF
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	content.add_child(scroll)
	var sections := VBoxContainer.new()
	sections.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(sections)
	var headers := {}
	var bodies := {}
	var selected := {}
	var actions := row(content)
	actions.hide()
	hotel_icon_button(actions,friend_icon("follow"),"Invitar a mi sala",func():game.profile_windows.show_invite(selected.keys()))
	hotel_icon_button(actions,friend_icon("deny"),"Eliminar amigos seleccionados",func():
		for id in selected.keys():await game.native_social.action("remove",{"userId":int(id)}))
	views.friend_actions = actions
	views.friend_selected = selected
	for entry in [["online","Amigos en línea",true],["offline","Desconectados",false],["requests","Solicitudes",true],["search","Buscar personas",false]]:
		var header := button(sections,entry[1],func():pass)
		header.alignment = HORIZONTAL_ALIGNMENT_LEFT
		header.toggle_mode = true
		header.set_pressed_no_signal(entry[2])
		var body := VBoxContainer.new()
		body.visible = entry[2]
		sections.add_child(body)
		header.toggled.connect(func(expanded):body.visible = expanded)
		headers[entry[0]] = header
		bodies[entry[0]] = body
	views.friend_headers = headers
	views.friend_bodies = bodies
	var search_bar := row(bodies.search)
	var field := input(search_bar,"Buscar jugadores")
	field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var results := VBoxContainer.new()
	bodies.search.add_child(results)
	var search_players := func():
		var query := field.text.strip_edges()
		if query.is_empty():return
		var receipt: Dictionary = await game.cms.native.request("friends.search",{"name":query})
		if not Ui.current(results) or field.text.strip_edges() != query:return
		clear_hotel_rows(results)
		if receipt.has("error"):
			note(results,game.native_social.message(str(receipt.error)))
			return
		if receipt.get("users",[]).is_empty():note(results,"No se encontraron jugadores.")
		for user in receipt.get("users",[]):
			var line := friend_identity(results,user)
			hotel_icon_button(line,friend_icon("add"),"Enviar solicitud",func():
				game.native_social.action("request",{"name":str(user.name)}))
	button(search_bar,"⌕",search_players).tooltip_text = "Buscar jugadores"
	field.text_submitted.connect(func(_value):search_players.call())
	var footer := row(content)
	hotel_icon_button(footer,friend_icon("chat"),"Abrir chats",show_friend_chats)
	hotel_icon_button(footer,friend_icon("follow"),"Invitar a una sala",func():game.profile_windows.show_invite(selected.keys()))
	button(footer,"⌂",show_native_rooms).tooltip_text = "Abrir salas"
	button(footer,"×",func():content.get_window().close_requested.emit()).tooltip_text = "Cerrar"
	var preferences := button(content,"⚙  Ajustes",show_native_room_preferences)
	preferences.alignment = HORIZONTAL_ALIGNMENT_LEFT
	refresh_native_friend_sections()
	await game.native_social.reload()

func show_friend_chats() -> void:
	var content := window("friend_chats","Chats",Vector2i(250,300),true)
	var messages := list(content)
	var contacts := friends.keys()
	for id in conversations.keys():
		if id not in contacts:contacts.append(id)
	for id in contacts:
		var caption := str(friends.get(id,{}).get("name",id))
		var index := messages.add_item(caption,friend_icon("chat"))
		messages.set_item_metadata(index,int(id))
	if contacts.is_empty():note(content,"Todavía no tienes conversaciones.")
	messages.item_activated.connect(func(index):show_conversation(int(messages.get_item_metadata(index))))

func refresh_native_friend_sections() -> void:
	var bodies: Dictionary = views.get("friend_bodies",{})
	if not Ui.current(bodies.get("online")):return
	var headers: Dictionary = views.friend_headers
	var selected: Dictionary = views.friend_selected
	var actions: Control = views.friend_actions
	for key in ["online","offline","requests"]:clear_hotel_rows(bodies[key])
	for id in selected.keys():
		if not friends.has(id):selected.erase(id)
	actions.visible = not selected.is_empty()
	var ordered := friends.values()
	ordered.sort_custom(func(a,b):return str(a.name).naturalnocasecmp_to(str(b.name)) < 0)
	var online := 0
	var offline := 0
	for data in ordered:
		if game.native_social.selected_category >= 0 and int(data.get("category",0)) != game.native_social.selected_category:continue
		var id := int(data.id)
		var is_online := bool(data.get("online",false))
		if is_online:online += 1
		else:offline += 1
		var line := friend_identity(bodies.online if is_online else bodies.offline,data)
		var select := CheckBox.new()
		select.tooltip_text = "Seleccionar "+str(data.name)
		select.set_pressed_no_signal(selected.has(id))
		line.add_child(select)
		line.move_child(select,0)
		select.toggled.connect(func(checked):
			if checked:selected[id] = true
			else:selected.erase(id)
			actions.visible = not selected.is_empty())
		if is_online:
			hotel_icon_button(line,friend_icon("follow"),"Seguir",func():game.native_social.follow(id)).disabled = not bool(data.get("inRoom",true))
			hotel_icon_button(line,friend_icon("chat"),"Enviar mensaje",show_conversation.bind(id))
		var relation := clampi(int(data.get("relation",0)),0,3)
		var kind := ["none","heart","smile","bobba"]
		var relation_control := MenuButton.new()
		relation_control.icon = friend_icon(kind[relation])
		relation_control.tooltip_text = "Relación"
		line.add_child(relation_control)
		var menu := relation_control.get_popup()
		for index in kind.size():menu.add_icon_item(friend_icon(kind[index]),["Sin relación","Corazón","Sonrisa","Bobba"][index],index)
		menu.id_pressed.connect(func(value):game.native_social.action("relation",{"userId":id,"relation":value}))
	for data in requests.values():
		var id := int(data.id)
		var line := friend_identity(bodies.requests,data)
		hotel_icon_button(line,friend_icon("accept"),"Aceptar",func():game.native_social.action("accept",{"userId":id}))
		hotel_icon_button(line,friend_icon("deny"),"Rechazar",func():game.native_social.action("decline",{"userId":id}))
	headers.online.text = "Amigos en línea (%d)" % online
	headers.offline.text = "Desconectados (%d)" % offline
	headers.requests.text = "Solicitudes (%d)" % requests.size()

func friend_identity(parent: Node,data: Dictionary) -> HBoxContainer:
	var line := row(parent)
	hotel_icon_button(line,friend_icon("profile"),"Ver perfil",func():game.profile_windows.show_profile(int(data.id)))
	var label := note(line,str(data.name))
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	return line

static func clear_hotel_rows(parent: Node) -> void:
	for child in parent.get_children():
		parent.remove_child(child)
		child.queue_free()

static func friend_icon(kind: String) -> AtlasTexture:
	var frames := {"profile":Rect2(51,91,13,11),"follow":Rect2(96,29,16,14),"chat":Rect2(69,5,17,16),"none":Rect2(31,67,16,14),"heart":Rect2(5,67,16,14),"smile":Rect2(57,67,16,14),"bobba":Rect2(96,5,16,14),"accept":Rect2(5,91,13,14),"deny":Rect2(28,91,13,14),"add":Rect2(69,31,16,15)}
	var texture := AtlasTexture.new()
	texture.atlas = preload("res://assets/hotel-ui/friends-spritesheet.png")
	texture.region = frames[kind]
	return texture

func hotel_icon_button(parent: Node,icon: Texture2D,tooltip: String,action: Callable) -> Button:
	var control := button(parent,"",action)
	control.icon = icon
	control.tooltip_text = tooltip
	control.custom_minimum_size = Vector2(24,24)
	return control

func show_friend_preferences() -> void:
	var content := window("friend_preferences","Preferencias de amigos",Vector2i(330,236),true)
	var requests_control := CheckBox.new();requests_control.text = "Bloquear solicitudes"
	requests_control.button_pressed = bool(game.native_social.privacy.get("blockRequests",false));content.add_child(requests_control)
	var following := CheckBox.new();following.text = "Bloquear seguimiento"
	following.button_pressed = bool(game.native_social.privacy.get("blockFollowing",false));content.add_child(following)
	var save := func(_value):game.native_social.action("privacy",{"blockRequests":requests_control.button_pressed,"blockFollowing":following.button_pressed})
	requests_control.toggled.connect(save);following.toggled.connect(save)
	button(content,"Categorías",show_native_friend_categories)
	button(content,"Conocer jugadores",func():game.profile_windows.find_friends())
	button(content,"Rechazar solicitudes",func():game.native_social.action("decline",{"all":true}))

func show_native_friend_search(value: String) -> void:
	var content := window("friend_search","Buscar jugadores")
	var feedback := note(content,"Buscando jugadores…")
	var result: Dictionary = await game.cms.native.request("friends.search",{"name":value})
	if not Ui.current(content):return
	if result.has("error"):feedback.text = game.native_social.message(str(result.error));return
	feedback.text = "No se encontraron jugadores." if result.users.is_empty() else "Selecciona un jugador para enviarle una solicitud."
	var results := list(content)
	for user in result.users:
		results.add_item(str(user.name)); results.set_item_metadata(results.item_count-1,user)
	results.item_activated.connect(func(index):game.native_social.action("request",{"name":str(results.get_item_metadata(index).name)}))
	button(content,"Enviar solicitud",func():
		var selected = results.get_selected_items()
		if not selected.is_empty(): game.native_social.action("request",{"name":str(results.get_item_metadata(selected[0]).name)}))

func show_native_friend_categories() -> void:
	var content := window("friend_categories","Categorías de amigos",Vector2i(460,420))
	var categories := OptionButton.new()
	categories.add_item("Sin categoría",0)
	for category in game.native_social.categories:categories.add_item(str(category.name),int(category.id))
	content.add_child(categories)
	var name_field := input(content,"Nombre de categoría")
	name_field.max_length = 25
	var controls := flowing_controls(content)
	button(controls,"Crear",func():friend_category_change(content,"create",{"name":name_field.text}))
	button(controls,"Renombrar",func():friend_category_change(content,"rename",{"categoryId":categories.get_selected_id(),"name":name_field.text}))
	button(controls,"Eliminar",func():friend_category_change(content,"delete",{"categoryId":categories.get_selected_id()}))
	var selected := OptionButton.new()
	for friend in friends.values():selected.add_item(str(friend.name),int(friend.id))
	content.add_child(selected)
	var assign := button(content,"Mover amigo a la categoría",func():
		if selected.get_selected_id()>0:friend_category_change(content,"assign",{"categoryId":categories.get_selected_id(),"userId":selected.get_selected_id()}))
	assign.disabled = selected.item_count==0

func friend_category_change(content: Control,method: String,params: Dictionary) -> void:
	var result: Dictionary = await game.native_social.action("categories."+method,params)
	if not result.has("error") and not result.get("cancelled",false):
		await game.native_social.reload()
		if Ui.current(content):show_native_friend_categories()

func refresh_friends() -> void:
	if game.native_room.enabled and Ui.current(views.get("friend_bodies",{}).get("online")):
		refresh_native_friend_sections()
		return
	if not views.has("friends") or not is_instance_valid(views.friends): return
	var selected_id := 0
	var selected = views.friends.get_selected_items()
	if not selected.is_empty(): selected_id = int(views.friends.get_item_metadata(selected[0]).id)
	var scope := str(views.get("friend_scope","all")) if game.native_room.enabled else "all"
	var headers: Dictionary = views.get("friend_headers",{})
	if Ui.current(headers.get("online")):
		var online := friends.values().filter(func(data):return bool(data.get("online",false))).size()
		headers.online.text = "Amigos en línea (%d)" % online
		headers.offline.text = "Desconectados (%d)" % (friends.size()-online)
		headers.requests.text = "Solicitudes (%d)" % requests.size()
	views.friends.clear()
	for data in requests.values() if scope in ["all","requests"] else []:
		views.friends.add_item("Solicitud · "+data.name)
		views.friends.set_item_metadata(views.friends.item_count-1,data)
		views.friends.set_item_custom_fg_color(views.friends.item_count-1,Color("e6c17b"))
	var ordered: Array = friends.values()
	ordered.sort_custom(func(a,b):return (a.online and not b.online) if a.online != b.online else str(a.name).naturalnocasecmp_to(str(b.name)) < 0)
	for data in ordered:
		if scope == "requests" or scope == "search" or (scope in ["online","offline"] and data.online != (scope == "online")):continue
		if game.native_room.enabled and game.native_social.selected_category >= 0 and int(data.get("category",0)) != game.native_social.selected_category:continue
		views.friends.add_item(("● " if data.online else "○ ")+data.name)
		views.friends.set_item_metadata(views.friends.item_count-1,data)
		views.friends.set_item_custom_fg_color(views.friends.item_count-1,Color("cee49e") if data.online else Color("ccbea3"))
	for index in range(views.friends.item_count):
		if int(views.friends.get_item_metadata(index).id) == selected_id:
			views.friends.select(index)
			if game.native_room.enabled and is_instance_valid(views.get("friend_relation")): views.friend_relation.select(clampi(int(views.friends.get_item_metadata(index).get("relation",0)),0,3))

func friend_action(action: String) -> void:
	var selected = views.friends.get_selected_items()
	if selected.is_empty(): return
	var data: Dictionary = views.friends.get_item_metadata(selected[0])
	if game.native_room.enabled:
		if action == "message": show_conversation(int(data.id))
		elif action == "follow": game.native_social.follow(int(data.id))
		else: game.native_social.action(action,{"userId":int(data.id)})
		return
	match action:
		"message": show_conversation(int(data.id))
		"follow": game.net.send(3997,[int(data.id)])
		"accept": game.net.send(137,[1,int(data.id)]); requests.erase(data.id)
		"decline": game.net.send(2890,[false,1,int(data.id)]); requests.erase(data.id)
		"remove": game.net.send(1689,[1,int(data.id)])
	refresh_friends()

func show_conversation(id: int) -> void:
	var key := "im_"+str(id)
	if Ui.current(windows.get(key)):
		windows[key].show()
		windows[key].grab_focus()
		return
	var content := window(key,"Mensaje · "+str(friends.get(id,{}).get("name",id)),Vector2i(280,410))
	var history := TextEdit.new()
	history.editable = false
	history.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	history.size_flags_vertical = Control.SIZE_EXPAND_FILL
	content.add_child(history)
	views[key] = history
	history.text = "\n".join(conversations.get(id,[]))
	history.set_caret_line(history.get_line_count()-1)
	var controls := row(content)
	var field := input(controls,"Escribe un mensaje…")
	field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var submit := func(value: String):
		if value.strip_edges().is_empty(): return
		if game.native_room.enabled:
			var result: Dictionary = await game.native_social.send_message(id,value)
			if (result.get("delivered",false) or result.get("queued",false)) and Ui.current(field) and field.text == value: field.clear()
			return
		game.net.send(3567,[id,value])
		append_message(id,"Yo: "+value)
		field.clear()
	field.text_submitted.connect(submit)
	button(controls,"Enviar",func():submit.call(field.text))
	if game.native_room.enabled:button(content,"Reportar conversación",func():game.moderation_windows.show_report({"kind":"private","userId":id}))

func append_message(id: int, value: String) -> void:
	if not conversations.has(id): conversations[id] = []
	conversations[id].append(value)
	if conversations[id].size() > 200:conversations[id].pop_front()
	var key := "im_"+str(id)
	if Ui.current(views.get(key)):
		var history: TextEdit = views[key]
		var at_end := history.get_last_full_visible_line() >= history.get_line_count()-1
		var line := history.get_first_visible_line()
		history.text = "\n".join(conversations[id])
		if at_end:history.set_caret_line(history.get_line_count()-1)
		else:history.set_line_as_first_visible(line)

func show_inventory() -> void:
	if game.native_room.enabled: show_native_inventory(); return
	if not online(): return
	var content := window("inventory","Mis cosas")
	var tabs := row(content)
	button(tabs,"Furnis",show_inventory)
	button(tabs,"Mascotas",func():game.companions.show_inventory("pet"))
	button(tabs,"Bots",func():game.companions.show_inventory("bot"))
	views.inventory = list(content)
	views.inventory.item_activated.connect(func(index):begin_placement(views.inventory.get_item_metadata(index)))
	button(content,"Colocar selección",func():
		var selected = views.inventory.get_selected_items()
		if not selected.is_empty(): begin_placement(views.inventory.get_item_metadata(selected[0])))
	refresh_inventory()
	game.net.send(3150,[])

func show_native_inventory(category := "furni") -> void:
	var content: VBoxContainer = views.get("inventory_content")
	if not Ui.current(content):
		content = window("inventory","Mis cosas",Vector2i(528,320),true)
		views.inventory_content = content
	else:
		for child in content.get_children():
			Ui.retire(child)
			content.remove_child(child)
		content.get_window().show()
		content.get_window().grab_focus()
	views.erase("inventory")
	views.erase("inventory_detail")
	var tabs := row(content)
	tab(tabs,"Furnis",show_native_inventory.bind("furni"),category == "furni")
	tab(tabs,"Mascotas",show_native_inventory.bind("pet"),category == "pet")
	tab(tabs,"Bots",show_native_inventory.bind("bot"),category == "bot")
	if category != "furni":
		game.companions.embed_inventory(category,content)
		return
	var columns := row(content)
	columns.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var left := VBoxContainer.new();left.custom_minimum_size.x = 278
	left.size_flags_horizontal = Control.SIZE_EXPAND_FILL;columns.add_child(left)
	var search := input(left,"Buscar muebles")
	var items := list(left)
	items.name = "FurnitureOwned"
	items.max_columns = 5;items.fixed_column_width = 49
	items.fixed_icon_size = Vector2i(35,35);items.icon_mode = ItemList.ICON_MODE_TOP
	views.inventory = items;views.inventory_search = search
	var detail := VBoxContainer.new()
	detail.custom_minimum_size.x = 185
	columns.add_child(detail)
	var preview := TextureRect.new()
	preview.name = "InventoryPreview";preview.custom_minimum_size = Vector2(150,124)
	preview.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	preview.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	preview.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	detail.add_child(preview)
	var summary := note(detail,"Selecciona un mueble")
	var place := button(detail,"Colocar en sala",func():
		var selected := items.get_selected_items()
		if not selected.is_empty():items.item_activated.emit(selected[0]))
	place.disabled = true
	views.inventory_detail = summary;views.inventory_use = place;views.inventory_preview = preview
	items.item_selected.connect(func(index):apply_inventory_selection(items,index))
	items.item_activated.connect(func(index):begin_placement(items.get_item_metadata(index)))
	search.text_changed.connect(func(_query):refresh_inventory())
	var bar := items.get_v_scroll_bar()
	bar.value_changed.connect(func(value):
		if Ui.current(items) and value > 0 and value >= bar.max_value-bar.page-45:game.native_room.load_next_inventory())
	refresh_inventory()
	await game.native_room.load_inventory()

func apply_inventory_selection(items: ItemList,index: int) -> void:
	var selected: Dictionary = items.get_item_metadata(index)
	views.inventory_detail.text = item_name(selected)
	set_furniture_preview(views.inventory_preview,selected,items.get_item_icon(index))
	views.inventory_use.disabled = not game.native_room.active or not (selected.get("placeable",false) or not str(selected.get("use_action","")).is_empty())

func set_furniture_preview(panel: TextureRect,item: Dictionary,icon: Texture2D = null) -> void:
	var old := panel.get_node_or_null("FurnitureIllustration")
	if old != null:panel.remove_child(old);old.queue_free()
	panel.texture = icon
	if item.is_empty():return
	var object := preload("res://scripts/furniture.gd").new()
	object.configure(game.bank,item)
	var bounds := object.pick_bounds
	if not bounds.has_area():
		object.free()
		if icon == null:panel.texture = item_icon(item)
		return
	panel.texture = null
	panel.clip_contents = true
	object.name = "FurnitureIllustration"
	object.process_mode = Node.PROCESS_MODE_DISABLED
	panel.add_child(object)
	var extent := panel.size.max(panel.custom_minimum_size)
	var factor := minf(1.35,minf((extent.x-12)/bounds.size.x,(extent.y-12)/bounds.size.y))
	object.scale = Vector2.ONE*factor
	object.position = (extent*.5-bounds.get_center()*factor).round()

func refresh_inventory() -> void:
	var items: ItemList = views.get("inventory")
	if not Ui.current(items):return
	var selected_id := 0
	var current := items.get_selected_items()
	if not current.is_empty():selected_id = int(items.get_item_metadata(current[0]).id)
	var bar := items.get_v_scroll_bar()
	var position := bar.value
	list_icons.begin(items)
	if Ui.current(views.get("inventory_detail")):
		views.inventory_detail.text = "No tienes muebles." if inventory.is_empty() else "Selecciona un mueble"
		views.inventory_use.disabled = true
		set_furniture_preview(views.inventory_preview,{})
	var filter: LineEdit = views.get("inventory_search")
	var query := filter.text.strip_edges().to_lower() if Ui.current(filter) else ""
	for item in inventory.values():
		var title := item_name(item)
		if not query.is_empty() and not title.to_lower().contains(query):continue
		var index := items.add_item("" if game.native_room.enabled else title)
		items.set_item_tooltip(index,title)
		items.set_item_metadata(index,item)
		list_icons.enqueue(items,index,item)
		if int(item.id) == selected_id:
			items.select(index)
			if Ui.current(views.get("inventory_detail")):apply_inventory_selection(items,index)
	if items.item_count > 0 and items.get_selected_items().is_empty() and Ui.current(views.get("inventory_detail")):
		items.select(0);apply_inventory_selection(items,0)
	bar.set_deferred("value",position)
	if Ui.current(views.get("trade_inventory")):refresh_trade()

func begin_placement(item: Dictionary) -> void:
	catalog_placement_queue.clear()
	start_placement(item)

func start_placement(item: Dictionary) -> void:
	if game.native_room.enabled:
		if not game.native_room.active: notify("Entra a una sala para colocar tus muebles."); return
		if item.get("use_action","") == "paint":game.native_item_use.show(int(item.id),"paint");return
		if not item.get("graphic_available",true):notify("El gráfico de este objeto no está disponible. No se puede colocar.");return
		if not item.get("placeable",false): notify("Este tipo de mueble todavía no se puede colocar en las salas nativas."); return
		item = item.duplicate(); item["type"] = str(item.type).to_upper()
	if int(item.get("category",0)) in [2,3,4]: game.net.send(711,[int(item.id)]); return
	placement = item.duplicate()
	placement["rotation"] = 0
	if windows.has("inventory") and is_instance_valid(windows.inventory): windows.inventory.hide()
	game.status.text = "Elige una casilla para colocar · R gira · Esc cancela"

func place_on_wall(point: Vector2) -> void:
	if placement.is_empty():return
	var location: String = game.floor_layer.wall_location_at(point)
	if location.is_empty(): return
	if game.native_room.enabled:
		var token: int = game.native_room.generation
		var item := placement.duplicate(); placement.clear()
		var result: Dictionary = await game.native_room.transfer_wall("move" if item.get("move",false) else "place",int(item.id),location)
		if token == game.native_room.generation and placement.is_empty():
			if result.has("error") and not result.get("cancelled",false) and not result.get("committed",false) and game.native_room.active:placement = item
			elif not result.has("error"):advance_catalog_placement()
		return
	if placement.get("move",false): game.net.send(168,[int(placement.id),location])
	elif game.bank.furniture_library(str(game.wall_furniture_data.get(str(placement.get("sprite_id",0)),{}).get("classname",""))).begins_with("post_it"): game.net.send(2248,[int(placement.id),location])
	else: game.net.send(1258,[str(int(placement.id))+" "+location])
	placement.clear()

func place_at(tile: Vector2i) -> void:
	if placement.is_empty(): return
	if game.native_room.enabled and str(placement.get("type","")).to_upper() in ["P","B"]:
		var token: int = game.native_room.generation
		var pet := placement.duplicate(); placement.clear()
		var transferred: Dictionary = await game.companions.transfer_bot("place",int(pet.id),tile) if str(pet.type).to_upper() == "B" else await game.companions.transfer("place",int(pet.id),tile)
		if token == game.native_room.generation and transferred.has("error") and not transferred.get("cancelled",false) and not transferred.get("committed",false) and game.native_room.active and placement.is_empty():placement = pet
		return
	if game.native_room.enabled:
		var item := placement.duplicate(); placement.clear()
		var generation: int = game.native_room.generation
		var result: Dictionary = await game.native_room.transfer("move" if item.get("move",false) else "place",int(item.id),tile,int(item.get("rotation",0)))
		if generation == game.native_room.generation and placement.is_empty():
			if result.has("error") and not result.get("committed",false) and not result.get("cancelled",false) and game.native_room.active:placement = item
			elif not result.has("error"):advance_catalog_placement()
		return
	if placement.type in ["P","B"]:
		game.net.send(2647 if placement.type == "P" else 1592,[int(placement.id),tile.x,tile.y])
		placement.clear()
		return
	if placement.get("move",false):
		game.net.send(248,[int(placement.id),tile.x,tile.y,int(placement.rotation)])
		placement.clear()
		return
	if placement.type.to_upper() == "I":
		notify("Selecciona una pared para colocar este objeto.")
		return
	game.net.send(1258,["%d %d %d %d" % [placement.id,tile.x,tile.y,placement.rotation]])
	placement.clear()

func show_catalog() -> void:
	if game.native_room.enabled: show_native_catalog(); return
	if not online(): return
	var content := window("catalog","Tienda",Vector2i(740,595))
	var tabs := row(content)
	button(tabs,"Furnis",show_catalog)
	var columns := row(content)
	columns.size_flags_vertical = Control.SIZE_EXPAND_FILL
	views.catalog_pages = list(columns)
	views.offers = list(columns)
	views.catalog_pages.custom_minimum_size.x = 210
	views.catalog_pages.item_activated.connect(func(index):
		catalog_page = int(views.catalog_pages.get_item_metadata(index))
		game.net.send(412,[catalog_page,-1,"NORMAL"]))
	button(content,"Comprar selección",confirm_purchase)
	var voucher := input(content,"Código de cupón")
	button(content,"Canjear",func():game.net.send(339,[voucher.text]))
	game.net.send(1195,["NORMAL"])
	refresh_catalog()

func refresh_catalog_wallet() -> void:
	var wallet = views.get("catalog_wallet")
	if not Ui.current(wallet):return
	for index in 2:
		var amount: Label = wallet.get_node(["credits","diamond"][index])
		var digits := str(game.hud.balances[index])
		if digits.is_empty():
			amount.text = "—"
			continue
		var groups := PackedStringArray()
		while digits.length() > 3:
			groups.insert(0,digits.right(3))
			digits = digits.left(digits.length()-3)
		groups.insert(0,digits)
		amount.text = ",".join(groups)

func show_native_catalog() -> void:
	native_catalog_generation += 1; var token := native_catalog_generation
	native_offer_loading_page = -1
	var content := window("catalog","Tienda",Vector2i(630,400),true)
	var tabs := row(content)
	tab(tabs,"Catálogo",show_native_catalog,true)
	tab(tabs,"Mercadillo",game.marketplace_windows.show)
	tab(tabs,"Canjear código",func():game.voucher_windows.show())
	var message := note(content,"Cargando catálogo…")
	var columns := row(content); columns.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var categories := VBoxContainer.new();categories.custom_minimum_size.x = 166;columns.add_child(categories)
	var wallet := row(categories)
	wallet.alignment = BoxContainer.ALIGNMENT_CENTER
	wallet.custom_minimum_size.y = 30
	for currency in [["Créditos","credits"],["Diamantes","diamond"]]:
		var icon := TextureRect.new()
		icon.texture = load("res://assets/hud/classic/"+currency[1]+".png")
		icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		icon.custom_minimum_size = Vector2(16,20)
		icon.tooltip_text = currency[0]
		wallet.add_child(icon)
		var amount := Label.new()
		amount.name = currency[1]
		amount.tooltip_text = currency[0]
		wallet.add_child(amount)
	views.catalog_wallet = wallet
	refresh_catalog_wallet()
	var search := input(categories,"Buscar sección")
	var sections := list(categories)
	views.catalog_filter = search
	search.text_changed.connect(func(_query):refresh_catalog_sections())
	views.catalog_pages = sections
	var products := VBoxContainer.new()
	products.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	columns.add_child(products)
	var product_row := row(products);product_row.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var items := list(product_row)
	items.max_columns = 4
	items.fixed_column_width = 65
	items.fixed_icon_size = Vector2i(48,48)
	items.icon_mode = ItemList.ICON_MODE_TOP
	views.offers = items
	var open_section := func(index: int):
		var target := int(sections.get_item_metadata(index))
		if target != catalog_page:load_native_offers(target)
	sections.item_selected.connect(open_section)
	sections.item_activated.connect(open_section)
	var preview_panel := VBoxContainer.new();preview_panel.custom_minimum_size.x = 138;product_row.add_child(preview_panel)
	var preview := TextureRect.new();preview.custom_minimum_size = Vector2(138,100)
	preview.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	preview.expand_mode = TextureRect.EXPAND_IGNORE_SIZE;preview.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	preview_panel.add_child(preview)
	var summary := note(preview_panel,"Selecciona una sección")
	var actions := row(products)
	var buy := button(actions,"Comprar selección",confirm_purchase)
	buy.disabled = true
	views.catalog_detail = summary
	views.catalog_buy = buy
	items.item_selected.connect(func(index):
		var offer: Dictionary = items.get_item_metadata(index)
		set_furniture_preview(preview,offer.products[0] if not offer.products.is_empty() else {},items.get_item_icon(index))
		summary.text = "%s · %d créditos · %d puntos" % [str(offer.name),int(offer.credits),int(offer.points)]
		buy.disabled = false)
	items.item_activated.connect(func(_index):confirm_purchase())
	views.native_catalog_more = button(actions,"Ver más muebles",func():load_native_offers(catalog_page,true))
	views.native_catalog_more.disabled = true
	var more := items.get_v_scroll_bar()
	more.value_changed.connect(func(value):
		if Ui.current(items) and not views.native_catalog_more.disabled and value > 0 and value >= more.max_value-more.page-50:
			load_native_offers(catalog_page,true))
	if not game.native_economy.pending_purchase.is_empty():
		button(content,"Confirmar compra pendiente",func():
			var result: Dictionary = await game.native_economy.retry_pending()
			if Ui.current(message):message.text = str(result.get("error","Compra confirmada."));message.show())
	var result: Dictionary = await game.cms.native.request("economy.catalog.pages")
	if token != native_catalog_generation or not game.native_room.enabled or not Ui.current(content): return
	if result.has("error"):
		message.text = game.native_economy.message(str(result.error))
		button(content,"Reintentar catálogo",show_native_catalog)
		return
	catalog_pages = result.pages; offers.clear(); catalog_page = -1; native_offer_cursor = 0
	message.hide()
	refresh_catalog()

func load_native_offers(id: int, append := false) -> Dictionary:
	if id < 0: return {"error":"catalog_page_unavailable"}
	if native_offer_loading_page == id:return {"busy":true}
	native_offer_generation += 1; var token := native_offer_generation; var catalog_token := native_catalog_generation
	native_offer_loading_page = id
	var result: Dictionary = await game.cms.native.request("economy.catalog.offers",{"pageId":id,"after":native_offer_cursor if append and id == catalog_page else 0})
	if token != native_offer_generation or catalog_token != native_catalog_generation or not game.native_room.enabled or not Ui.current(views.get("offers")): return {"cancelled":true}
	native_offer_loading_page = -1
	if result.has("error"): notify(game.native_economy.message(str(result.error))); return result
	if not append or id != catalog_page: offers.clear()
	catalog_page = id; native_offer_cursor = int(result.next); offers.append_array(result.offers)
	if is_instance_valid(views.get("native_catalog_more")): views.native_catalog_more.disabled = not bool(result.more)
	refresh_catalog(); return result

func confirm_native_purchase(offer: Dictionary) -> void:
	var quick: bool = catalog_preference("skipConfirmation") and offer.get("supported",true) and not offer.get("requiresData",false) and not offer.get("requiresGroup",false) and not offer.get("multibuy",false) and not offer.has("limited") and not "room_bundle" in offer.get("factoryKinds",[])
	if quick:
		var page := catalog_page
		var params := {"pageId":page,"offerId":int(offer.id),"quantity":1,"request":Crypto.new().generate_random_bytes(16).hex_encode()}
		var result: Dictionary = await game.native_economy.purchase("catalog",params)
		if not result.get("cancelled",false):game.status.text = native_purchase_text(result)
		place_catalog_receipt(result)
		return
	var content := window("purchase","Comprar",Vector2i(460,320))
	note(content,str(offer.name))
	if offer.get("giftable",false):button(content,"Regalar",func():game.gifts.compose(catalog_page,offer))
	if not offer.get("supported",true):note(content,"Este artículo solo está disponible en las opciones indicadas.");return
	for product in offer.products:note(content,"%d × %s" % [int(product.get("amount",1)),item_name(product)])
	var stock := note(content,limited_offer_text(offer)); stock.visible = offer.has("limited"); stock.name = "LimitedStock"
	var group := OptionButton.new();group.name = "PurchaseGroup";group.visible = bool(offer.get("requiresGroup",false));content.add_child(group)
	if group.visible:note(content,"Selecciona el grupo del mueble.")
	var amount := SpinBox.new(); amount.min_value = 1; amount.max_value = 100 if offer.get("multibuy",false) else 1; amount.value = 1; content.add_child(amount)
	var canonical_data: Variant = offer.get("extraData")
	var extra := input(content,"Texto, placa o datos del artículo")
	extra.name = "PurchaseExtraData";extra.visible = canonical_data == null and bool(offer.get("requiresData",false)) and str(offer.get("dataKind","")) != "pet"
	var pet_fields := VBoxContainer.new();pet_fields.visible = str(offer.get("dataKind","")) == "pet";content.add_child(pet_fields)
	var pet_name := input(pet_fields,"Nombre de tu mascota");pet_name.name = "PurchasePetName"
	note(pet_fields,"Raza");var pet_race := SpinBox.new();pet_race.name = "PurchasePetRace";pet_race.min_value = 0;pet_race.max_value = 255;pet_fields.add_child(pet_race)
	note(pet_fields,"Color");var pet_color := ColorPickerButton.new();pet_color.name = "PurchasePetColor";pet_color.color = Color.WHITE;pet_color.edit_alpha = false;pet_fields.add_child(pet_color)
	var extra_value: Callable = func():return pet_name.text+"\n"+str(int(pet_race.value))+"\n"+pet_color.color.to_html(false).to_upper() if pet_fields.visible else extra.text
	var total := note(content,"Calculando precio…")
	var page := catalog_page; var serial := [0]
	var catalog_token := native_catalog_generation;var offers_token := native_offer_generation
	var catalog_view = windows.get("catalog");var session: int = game.cms.generation
	var submit := button(content,"Comprar",func():pass)
	var open_bundle := button(content,"Ir a mi nueva sala",func():pass);open_bundle.hide()
	var bundle_room := [0]
	open_bundle.pressed.connect(func():game.native_room.open(int(bundle_room[0])))
	var show_result: Callable = func(result: Dictionary):
		if not Ui.current(total):return
		total.text = native_purchase_text(result)
		var delivered: Array = result.get("purchase",{}).get("rooms",[])
		if not delivered.is_empty():
			bundle_room[0] = int(delivered[0].roomId);open_bundle.show()
	submit.pressed.connect(func():
		if not Ui.current(content):return
		if group.visible and group.item_count == 0:return
		submit.disabled = true
		var params := {"pageId":page,"offerId":int(offer.id),"quantity":int(amount.value),"request":Crypto.new().generate_random_bytes(16).hex_encode()}
		if canonical_data is String:params.extraData = canonical_data
		elif extra.visible or pet_fields.visible:params.extraData = extra_value.call()
		if group.visible:params.groupId = group.get_selected_id()
		var result: Dictionary = await game.native_economy.purchase("catalog",params)
		show_result.call(result)
		place_catalog_receipt(result)
		if Ui.current(submit): submit.disabled = int(result.get("purchase",{}).get("limited",{}).get("remaining",1)) == 0 or result.get("error") == game.native_economy.message("catalog_limited_sold_out")
		if Ui.current(stock) and result.get("purchase",{}).has("limited"):
			stock.text = limited_offer_text({"limited":result.purchase.limited})
		elif Ui.current(stock) and offer.has("limited") and result.get("error") == game.native_economy.message("catalog_limited_sold_out"):
			stock.text = limited_offer_text({"limited":{"total":int(offer.limited.total),"remaining":0}})
		if session == game.cms.generation and catalog_token == native_catalog_generation and offers_token == native_offer_generation and page == catalog_page and Ui.current(catalog_view) and windows.get("catalog") == catalog_view:
			if not result.has("error") or result.get("error") == game.native_economy.message("catalog_limited_sold_out"):load_native_offers(page))
	var refresh: Callable = func(_value = 0):
		serial[0] += 1; var token := int(serial[0]); submit.disabled = true
		if group.visible and group.item_count == 0:total.text = "No hay un grupo seleccionado para este mueble.";return
		var params := {"pageId":page,"offerId":int(offer.id),"quantity":int(amount.value)}
		if canonical_data is String:params.extraData = canonical_data
		elif extra.visible or pet_fields.visible:params.extraData = extra_value.call()
		if group.visible:params.groupId = group.get_selected_id()
		var result: Dictionary = await game.cms.native.request("economy.catalog.quote",params)
		if session != game.cms.generation or token != int(serial[0]) or not Ui.current(total): return
		if result.has("error"): total.text = game.native_economy.message(str(result.error)); return
		if result.has("limited"): stock.text = limited_offer_text(result); stock.visible = true
		var delivery := "Sala amueblada" if "room_bundle" in offer.get("factoryKinds",[]) else "%d artículos" % int(result.get("deliveryCount",result.quantity))
		total.text = "%s · %d créditos · %d puntos" % [delivery,int(result.credits),int(result.points)]; submit.disabled = false
	amount.value_changed.connect(refresh);group.item_selected.connect(refresh);extra.text_changed.connect(func(_text):refresh.call());refresh.call()
	pet_name.text_changed.connect(func(_text):refresh.call());pet_race.value_changed.connect(refresh);pet_color.color_changed.connect(func(_color):refresh.call())
	button(content,"Reintentar compra pendiente",func():
		var result: Dictionary = await game.native_economy.retry_pending()
		show_result.call(result))
	button(content,"Mis cosas",show_inventory)
	if group.visible:
		button(content,"Ver mis grupos",func():game.group_windows.show_list())
		var memberships: Dictionary = await game.cms.native.request("groups.list",{"mode":"mine"})
		if session != game.cms.generation or not Ui.current(group):return
		if memberships.has("error"):total.text = game.group_windows.error(str(memberships.error));return
		for entry in memberships.groups:group.add_item(str(entry.name),int(entry.id))
		refresh.call()

func place_catalog_receipt(result: Dictionary) -> void:
	if not catalog_preference("placeMultiple") or not placement.is_empty() or not game.native_room.active or game.room_rights <= 0:return
	var ids: Array = result.get("purchase",{}).get("items",[])
	if ids.is_empty():return
	var generation: int = game.native_room.generation
	var delivered: Dictionary = await game.cms.native.request("rooms.inventory",{"after":int(ids.min())-1})
	if delivered.has("error") or generation != game.native_room.generation or not placement.is_empty():return
	catalog_placement_queue.clear()
	for item in delivered.get("items",[]):
		if int(item.id) in ids and item.get("placeable",false) and item.get("graphic_available",true) and str(item.get("use_action","")).is_empty():
			catalog_placement_queue.append(item)
	if not catalog_placement_queue.is_empty() and Ui.current(windows.get("purchase")):windows.purchase.hide()
	if not catalog_placement_queue.is_empty() and Ui.current(windows.get("catalog")):windows.catalog.hide()
	advance_catalog_placement()

func advance_catalog_placement() -> void:
	if not catalog_placement_queue.is_empty():start_placement(catalog_placement_queue.pop_front())

func cancel_placement() -> void:
	placement.clear()
	catalog_placement_queue.clear()

func catalog_settings_key() -> String:
	if not catalog_preferences_loaded:
		catalog_preferences_loaded = true
		catalog_preferences.load("user://hotel-catalog-preferences.cfg")
	return "account_"+str(game.self_id)

func catalog_preference(key: String) -> bool:
	return bool(catalog_preferences.get_value(catalog_settings_key(),key,false))

func save_catalog_preference(key: String,value: bool) -> void:
	catalog_preferences.set_value(catalog_settings_key(),key,value)
	if catalog_preferences.save("user://hotel-catalog-preferences.cfg") != OK:
		game.status.text = "No se pudo guardar la preferencia del catálogo."

static func limited_offer_text(offer: Dictionary) -> String:
	if not offer.has("limited"): return ""
	var stock: Dictionary = offer.limited
	return "Edición limitada · %d de %d disponibles" % [int(stock.remaining),int(stock.total)] if int(stock.remaining) > 0 else "Edición limitada · Agotado (%d %s)" % [int(stock.total),"unidad" if int(stock.total) == 1 else "unidades"]

static func native_purchase_text(result: Dictionary) -> String:
	if result.has("error"): return str(result.error)
	var receipt: Dictionary = result.get("purchase",{})
	if not receipt.get("rooms",[]).is_empty():return "Compra completada. Ya puedes entrar a tu sala nueva."
	if receipt.has("limited"): return "Compra completada · Limitado #%d / %d. Está en Mis cosas." % [int(receipt.limited.number),int(receipt.limited.total)]
	return "Compra completada. Tus muebles están en Mis cosas."

func refresh_catalog_sections() -> void:
	var sections: ItemList = views.get("catalog_pages")
	if not Ui.current(sections):return
	var filter: LineEdit = views.get("catalog_filter")
	var query := filter.text.strip_edges().to_lower() if Ui.current(filter) else ""
	sections.clear()
	for page in catalog_pages:
		if not query.is_empty() and not str(page.name).to_lower().contains(query):continue
		var index := sections.add_item("  ".repeat(int(page.depth))+str(page.name))
		sections.set_item_metadata(index,int(page.id))
		if int(page.id) == catalog_page:sections.select(index)

func refresh_catalog() -> void:
	refresh_catalog_sections()
	if views.has("offers") and is_instance_valid(views.offers):
		list_icons.begin(views.offers)
		if Ui.current(views.get("catalog_detail")):
			views.catalog_detail.text = "Selecciona un artículo" if catalog_page >= 0 else "Selecciona una sección"
			views.catalog_buy.disabled = true
		for offer in offers:
			var product: Dictionary = offer.products[0] if not offer.products.is_empty() else {}
			var name: String = item_name(product) if product.has("sprite_id") else str(offer.name)
			var price := "%s · %d créditos · %d puntos%s" % [name,offer.credits,offer.points," · "+limited_offer_text(offer) if offer.has("limited") else ""]
			var index: int = views.offers.add_item(name if game.native_room.enabled else price)
			views.offers.set_item_metadata(index,offer)
			views.offers.set_item_tooltip(index,price)
			list_icons.enqueue(views.offers,index,product)

func flatten_catalog(node: Dictionary, depth := 0) -> void:
	if node.get("visible",false) and int(node.get("id",-1)) >= 0:
		catalog_pages.append({"id":node.id,"name":node.name,"depth":depth})
	for child in node.get("children",[]): flatten_catalog(child,depth+1)

func confirm_purchase() -> void:
	var selected = views.offers.get_selected_items()
	if selected.is_empty(): return
	var offer: Dictionary = views.offers.get_item_metadata(selected[0])
	if game.native_room.enabled: confirm_native_purchase(offer); return
	var content := window("purchase","Comprar",Vector2i(440,230))
	note(content,"%s\n%d créditos · %d puntos" % [offer.name,offer.credits,offer.points])
	var amount := SpinBox.new()
	amount.min_value = 1; amount.max_value = 100; amount.value = 1
	content.add_child(amount)
	var page := catalog_page
	button(content,"Comprar",func():
		game.net.send(3492,[page,int(offer.id),"",int(amount.value)])
		windows.purchase.queue_free())
	if offer.get("giftable",false): button(content,"Regalar",func():game.gifts.compose(page,offer); windows.purchase.hide())

func update_shop_color(view: Dictionary,value: Color) -> void:
	view.color.color = value;view.hex.text = "#"+value.to_html(false).to_upper()
	if view.selected.is_empty() or not view.selected.get("colorable",false) or not Ui.current(view.art):return
	var color_key := "1790000000"
	var palette := str(int(view.selected.paletteId))
	if not game.metadata.palettes.has(palette):return
	game.metadata.palettes[palette][color_key] = value.to_html(false)
	var fields := str(view.selected.figure).split("-")
	var figure := fields[0]+"-"+fields[1]+("-"+color_key).repeat(maxi(1,fields.size()-2))
	game.equipment.repaint_thumbnail(view.art,figure)

func show_player(avatar) -> void:
	var id: int = avatar.user_id
	var name: String = avatar.actor_name
	var content := window("player",name,Vector2i(380,330))
	if game.native_room.enabled:
		button(content,"Añadir amigo",func():game.native_social.action("request",{"name":name}))
		if is_instance_valid(game.local_avatar) and game.local_avatar.hand_item > 0:
			button(content,"Dar objeto en mano",func():game.native_room.hand_action("give",id))
		button(content,"Mensaje",func():show_conversation(id))
		button(content,"Seguir",func():game.native_social.follow(id))
		button(content,"Comerciar",func():game.native_trade.action("start",{"userId":id}))
		button(content,"Reportar jugador",func():game.moderation_windows.show_report({"kind":"user","userId":id}))
		button(content,"Ver perfil",func():game.profile_windows.show_profile(id))
		button(content,"Solicitar revisión de conversación",func():game.help_windows.request_review(id))
		return
	button(content,"Añadir amigo",func():game.net.send(3157,[name]))
	button(content,"Mensaje",func():show_conversation(id))
	button(content,"Susurrar",func():game.chat.text = ":whisper "+name+" "; game.chat.grab_focus())
	button(content,"Comerciar",func():
		for index in game.units:
			if game.units[index].unit_type == 1 and game.units[index].user_id == id: game.net.send(1481,[int(index)]); break)
	button(content,"Saludar",func():game.net.send(2456,[1]))

func show_furniture(object) -> void:
	var id: int = object.item_id
	var content := window("furniture",item_name({"sprite_id":object.sprite_id,"type":"I" if object.get("is_wall") == true else "S"}),Vector2i(360,260))
	if game.native_room.enabled:
		if str(object.library) == "ecotron_box":button(content,"Abrir caja reciclada",func():game.recycler_windows.show_boxes())
		else:button(content,"Usar",func():game.native_room.use_item(id))
		if object.backend_interaction == "external_image":
			button(content,"Ver foto",game.camera_windows.show_item.bind(id))
			button(content,"Reportar foto",func():game.moderation_windows.show_report({"kind":"photo","itemId":id}))
		if object.get("is_wall") == true:
			button(content,"Mover",func():placement = {"id":id,"type":"I","move":true}; windows.furniture.hide())
			button(content,"Recoger",func():game.native_room.transfer("pickup",id); windows.furniture.hide())
			return
		button(content,"Girar",func():
			if game.objects.has(id): game.native_room.transfer("move",id,Vector2i(game.objects[id].grid.x,game.objects[id].grid.y),(game.objects[id].direction+2)%8))
		button(content,"Mover",func():
			if game.objects.has(id): placement = {"id":id,"type":"S","rotation":game.objects[id].direction,"move":true}; windows.furniture.hide())
		button(content,"Recoger",func():game.native_room.transfer("pickup",id); windows.furniture.hide())
		return
	if object.library.begins_with("wf_"): button(content,"Configurar Wired",func():game.net.send(99,[id,0]); windows.furniture.queue_free())
	if object.get("is_wall") == true:
		button(content,"Usar",func():use_furniture(id))
		button(content,"Mover",func():placement = {"id":id,"type":"I","move":true}; windows.furniture.hide())
		button(content,"Recoger",func():game.net.send(3456,[2,id]))
		return
	button(content,"Usar",func():use_furniture(id))
	button(content,"Girar",func():
		if not game.objects.has(id): return
		var item = game.objects[id]
		game.net.send(248,[id,int(item.grid.x),int(item.grid.y),(item.direction+2)%8]))
	button(content,"Mover",func():
		if not game.objects.has(id): return
		placement = {"id":id,"type":"S","rotation":game.objects[id].direction,"move":true}; windows.furniture.hide())
	button(content,"Recoger",func():game.net.send(3456,[1,id]))

func use_furniture(id: int) -> void:
	if game.native_room.enabled: game.native_room.use_item(id); return
	if not game.objects.has(id): return
	var object = game.objects[id]
	if str(object.data.get("visualizationType","")) == "furniture_mannequin": show_mannequin(id)
	elif str(object.data.get("logicType","")) == "furniture_present": game.gifts.show(id)
	elif str(object.data.get("logicType","")) == "furniture_stickie": game.stickies.open(id)
	else: game.net.send(210 if object.get("is_wall") == true else 99,[id,0])

func show_mannequin(id: int) -> void:
	if not game.objects.has(id): return
	var content := window("mannequin","Maniquí",Vector2i(370,310))
	views.mannequin_id = id
	var image := TextureRect.new(); image.custom_minimum_size = Vector2(96,150)
	image.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	image.expand_mode = TextureRect.EXPAND_IGNORE_SIZE; image.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	content.add_child(image); views.mannequin_image = image
	var name := LineEdit.new(); name.max_length = 64; content.add_child(name); views.mannequin_name = name
	var controls: bool = game.room_rights > 0 or game.objects[id].owner_id == game.self_id
	name.editable = controls
	name.add_theme_color_override("font_uneditable_color",Color("202d34"))
	if controls:
		button(content,"Guardar nombre",func():
			if game.objects.has(id) and is_instance_valid(name): game.net.send(2850,[id,name.text]))
		button(content,"Guardar mi ropa",func():
			if game.objects.has(id): game.net.send(2209,[id]))
	button(content,"Ponerme este conjunto",func():
		if game.objects.has(id): game.net.send(99,[id,0]))
	refresh_mannequin(id)

func refresh_mannequin(id: int) -> void:
	if int(views.get("mannequin_id",-1)) != id or not windows.has("mannequin") or not is_instance_valid(windows.mannequin): return
	if not game.objects.has(id): windows.mannequin.hide(); return
	var object = game.objects[id]
	var values: Dictionary = object.object_data.get("values",{})
	var sprite: Dictionary = preload("res://scripts/mannequin.gd").sprite(game.bank,str(values.get("FIGURE","")),2)
	if sprite.is_empty(): sprite = game.bank.sprite("furniture",object.library,object.library+"_64_b_2_0")
	if is_instance_valid(views.get("mannequin_image")): views.mannequin_image.texture = sprite.get("texture")
	if is_instance_valid(views.get("mannequin_name")) and not views.mannequin_name.has_focus(): views.mannequin_name.text = str(values.get("OUTFIT_NAME","Mi conjunto"))

func show_trade() -> void:
	var content := window("trade","Intercambio",Vector2i(760,520))
	views.trade_state = note(content,"Añade tus objetos y revisa ambas ofertas antes de aceptar.")
	var columns := row(content)
	columns.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var names := ["Tu inventario","Tu oferta","Oferta de otro jugador"]
	for actor in game.units.values():
		if int(actor.user_id) == int(trade.get("other",0)): names[2] = "Oferta de "+str(actor.actor_name); break
	for index in range(3):
		var column := VBoxContainer.new(); column.size_flags_horizontal = Control.SIZE_EXPAND_FILL; columns.add_child(column)
		note(column,names[index]); views[["trade_inventory","trade_mine","trade_other"][index]] = list(column)
	views.trade_inventory.item_activated.connect(func(index):
		if game.native_room.enabled: game.native_trade.action("offer",{"itemId":int(views.trade_inventory.get_item_metadata(index))})
		else: game.net.send(3107,[int(views.trade_inventory.get_item_metadata(index))]))
	views.trade_mine.item_activated.connect(func(index):
		if game.native_room.enabled: game.native_trade.action("remove",{"itemId":int(views.trade_mine.get_item_metadata(index))})
		else: game.net.send(3845,[int(views.trade_mine.get_item_metadata(index))]))
	var actions := row(content)
	views.trade_accept = button(actions,"Aceptar oferta",func():
		if game.native_room.enabled: game.native_trade.action("accept")
		else: game.net.send(3863,[]))
	views.trade_unaccept = button(actions,"Retirar aceptación",func():
		if game.native_room.enabled: game.native_trade.action("unaccept")
		else: game.net.send(1444,[]))
	views.trade_confirm = button(actions,"Confirmar intercambio",func():
		if trade.get("confirmation",false):
			if game.native_room.enabled: game.native_trade.action("confirm")
			else: game.net.send(2760,[]))
	button(actions,"Cancelar",func():
		if game.native_room.enabled: game.native_trade.action("cancel")
		else: game.net.send(2341,[]))
	if game.native_room.enabled: game.native_room.load_inventory()
	else: game.net.send(3150,[])
	refresh_trade()

func refresh_trade() -> void:
	if not views.has("trade_inventory") or not is_instance_valid(views.trade_inventory): return
	views.trade_inventory.clear(); views.trade_mine.clear(); views.trade_other.clear()
	for item in inventory.values():
		if not item.get("tradable",false): continue
		views.trade_inventory.add_item(item_name(item),item_icon(item))
		views.trade_inventory.set_item_metadata(views.trade_inventory.item_count-1,item.id)
	for id in trade.get("items",{}):
		var target: ItemList = views.trade_mine if int(id) == game.self_id else views.trade_other
		for item in trade.items[id]:
			target.add_item(item_name(item),item_icon(item))
			target.set_item_metadata(target.item_count-1,item.id)
	var accepted := bool(trade.get("accepted",{}).get(game.self_id,false))
	var confirmed := bool(trade.get("confirmed",{}).get(game.self_id,false))
	views.trade_accept.disabled = accepted
	views.trade_unaccept.disabled = not accepted or confirmed
	views.trade_confirm.disabled = not trade.get("confirmation",false) or confirmed
	views.trade_state.text = "Esperando la confirmación de la otra persona." if confirmed else ("Revisa los objetos y confirma para finalizar." if trade.get("confirmation",false) else "Tu aceptación: %s · Otra persona: %s" % ["Sí" if accepted else "No","Sí" if trade.get("accepted",{}).get(trade.get("other",-1),false) else "No"])

func show_chat_history() -> void:
	var content := window("chat","Historial del chat",Vector2i(480,420))
	var text := TextEdit.new()
	text.editable = false
	text.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	text.size_flags_vertical = Control.SIZE_EXPAND_FILL
	content.add_child(text)
	views.chat_history = text
	refresh_chat_history()

func refresh_chat_history() -> void:
	if not Ui.current(views.get("chat_history")):return
	var text: TextEdit = views.chat_history
	var at_end := text.get_last_full_visible_line() >= text.get_line_count()-1
	var line := text.get_first_visible_line()
	text.text = "\n".join(game.chat_history)
	if at_end:text.set_caret_line(text.get_line_count()-1)
	else:text.set_line_as_first_visible(line)

func map_icon(parent: Control,id: String,icon_name: String,description: String,trigger: Callable) -> void:
	var control := Button.new()
	control.name = id
	control.icon = game.hud.textures.get("icon-"+icon_name)
	control.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
	control.add_theme_constant_override("icon_max_width",19)
	control.tooltip_text = description
	control.custom_minimum_size = Vector2(38,36)
	control.pressed.connect(trigger)
	parent.add_child(control)

func toggle_window(key: String) -> bool:
	var current = windows.get(key)
	if not Ui.current(current) or not current.visible:return false
	current.close_requested.emit()
	return true

func show_emojis() -> void:
	if toggle_window("emojis"):return
	var data: Dictionary = preload("res://scripts/nitro_assets.gd").json_file("res://data/room_emojis.json")
	var content := window("emojis","Emoticonos",Vector2i(370,320))
	place_chat_picker(content,1)
	content.get_window().size_changed.connect(func():place_chat_picker(content,1))
	var option := OptionButton.new()
	var titles := {"smileys-emotion":"Caras y emociones","people-body":"Personas y cuerpo","animals-nature":"Animales y naturaleza","food-drink":"Comida y bebida","travel-places":"Viajes y lugares","activities":"Actividades","objects":"Objetos","symbols":"Símbolos","flags":"Banderas"}
	for key in data:
		option.add_item(str(titles.get(key,str(key).capitalize())))
		option.set_item_metadata(option.item_count-1,key)
	content.add_child(option)
	var search := input(content,"Buscar emoticono")
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	content.add_child(scroll)
	var grid := GridContainer.new();grid.columns = clampi((content.get_window().size.x-40)/44,4,7)
	grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL;scroll.add_child(grid)
	var font := SystemFont.new()
	font.font_names = PackedStringArray(["Segoe UI Emoji","Noto Color Emoji"])
	var picker := {"items":[],"offset":0}
	var append := func():
		var stop := mini(int(picker.offset)+70,picker.items.size())
		for index in range(picker.offset,stop):
			var entry: Array = picker.items[index]
			var cell := button(grid,str(entry[0]),insert_emoji.bind(str(entry[0]),content.get_window()))
			cell.tooltip_text = str(entry[2]).replace("-"," ")
			cell.add_theme_font_override("font",font);cell.add_theme_font_size_override("font_size",20)
			cell.custom_minimum_size = Vector2(34,33);cell.clip_text = true;cell.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		picker.offset = stop
	var refresh := func():
		for child in grid.get_children():grid.remove_child(child);child.queue_free()
		var query := search.text.strip_edges().to_lower()
		var selected = option.get_selected_metadata() if option.selected >= 0 else ""
		picker.items = data.get(selected,[]).duplicate() if query.is_empty() else []
		if not query.is_empty():
			for rows in data.values():
				for entry in rows:
					if query in str(entry[1]).to_lower() or query in str(entry[2]).to_lower() or query == entry[0]:picker.items.append(entry)
		picker.offset = 0
		append.call()
		scroll.scroll_vertical = 0
	var bar := scroll.get_v_scroll_bar()
	bar.value_changed.connect(func(value):
		if value >= bar.max_value-bar.page-95:append.call())
	option.item_selected.connect(func(_index):refresh.call())
	search.text_changed.connect(func(_text):refresh.call())
	if option.item_count > 0:option.select(0)
	refresh.call()

func insert_emoji(symbol: String,picker: Window) -> void:
	var field: LineEdit = game.hud.chat
	var start := field.get_selection_from_column() if field.has_selection() else field.caret_column
	var end := field.get_selection_to_column() if field.has_selection() else field.caret_column
	var result := field.text.substr(0,start)+symbol+field.text.substr(end)
	if field.max_length > 0 and result.length() > field.max_length:return
	field.text = result
	field.text_changed.emit(result)
	picker.close_requested.emit()
	field.grab_focus()
	field.caret_column = start+symbol.length()

func place_chat_picker(content: Control,side: int) -> void:
	var picker := content.get_window()
	var chat: Rect2 = game.hud.boxes.chat
	var right := chat.end.x-int(picker.size.x) if side > 0 else chat.position.x
	var limit: Vector2i = (Vector2i(game.get_viewport_rect().size)-picker.size-Vector2i(6,6)).max(Vector2i(6,6))
	picker.position = Vector2i(right,chat.position.y-picker.size.y-3).clamp(Vector2i(6,6),limit)

func show_own_avatar_menu(avatar,section := "main") -> void:
	if not is_instance_valid(avatar):return
	var content := window("own_avatar",game.hud.player_name,Vector2i(182,244),true)
	match section:
		"signs":
			var grid := GridContainer.new();grid.columns = 3;content.add_child(grid)
			for sign_entry in [[1,"1"],[2,"2"],[3,"3"],[4,"4"],[5,"5"],[6,"6"],[7,"7"],[8,"8"],[9,"9"],[10,"10"],[11,"♥"],[12,"☠"],[0,"0"],[13,"!"],[15,"☺"],[14,"●"],[17,"■"],[16,"■"]]:
				button(grid,sign_entry[1],func():
					if game.native_room.enabled:game.native_room.avatar_action("sign",sign_entry[0])
					else:game.net.send(1975,[sign_entry[0]])
					toggle_window("own_avatar"))
			button(content,"Volver",show_own_avatar_menu.bind(avatar))
		"reactions":
			for reaction in [["Saludar",1],["Reír",3],["Beso",2],["Saltar",6],["Aprobación",7]]:
				button(content,reaction[0],func():
					if game.native_room.enabled:game.native_room.avatar_action("action",reaction[1])
					else:game.net.send(2456,[reaction[1]])
					toggle_window("own_avatar"))
			button(content,"Volver",show_own_avatar_menu.bind(avatar))
		_:
			button(content,"Reacciones",show_own_avatar_menu.bind(avatar,"reactions"))
			button(content,"Señales",show_own_avatar_menu.bind(avatar,"signs"))
			button(content,"Levantarse" if avatar.posture in ["sit","lay"] else "Sentarse",func():
				var sitting: bool = avatar.posture in ["sit","lay"]
				if game.native_room.enabled:game.native_room.set_posture("stand" if sitting else "sit")
				else:game.net.send(2235,[0 if sitting else 1])
				toggle_window("own_avatar"))
			button(content,"Dejar de bailar" if avatar.dance > 0 else "Bailar",func():
				var dance := 0 if avatar.dance > 0 else 1
				if game.native_room.enabled:game.native_room.avatar_action("dance",dance)
				else:game.net.send(2080,[dance])
				toggle_window("own_avatar"))
			button(content,"Ajustes",func():toggle_window("own_avatar");show_settings())
			if game.native_room.enabled:
				var achievements := button(content,"Mis logros",show_achievements)
				achievements.icon = hotel_art("achievements.png")
				button(content,"Opciones del hotel",show_hotel_extras)
	var panel := content.get_window()
	var point: Vector2 = avatar.get_global_transform_with_canvas().origin
	var viewport := Vector2i(game.get_viewport_rect().size)
	panel.position = Vector2i(point.x-panel.size.x*.5,point.y-panel.size.y-75).clamp(Vector2i(8,8),(viewport-panel.size-Vector2i(8,8)).max(Vector2i(8,8)))

func show_actions() -> void:
	var content := window("actions","Mi personaje",Vector2i(380,520))
	if game.native_room.enabled and is_instance_valid(game.local_avatar) and game.local_avatar.hand_item > 0:
		button(content,"Soltar objeto en mano",func():game.native_room.hand_action("drop"))
	if game.native_room.enabled: button(content,"Mostrar señal",show_signs)
	button(content,"Juegos",game.minigames.show_launcher)
	for entry in [["Saludar",2456,1],["Reír",2456,3],["Beso",2456,2],["Saltar",2456,6],["Mostrar aprobación",2456,7],["Bailar",2080,1],["Dejar de bailar",2080,0]]:
		button(content,entry[0],func():
			if game.native_room.enabled: game.native_room.avatar_action("dance" if entry[1] == 2080 else "action",entry[2])
			else: game.net.send(entry[1],[entry[2]]))
	if game.native_room.enabled:
		button(content,"Sentarse",func():game.native_room.set_posture("sit"))
		button(content,"Levantarse",func():game.native_room.set_posture("stand"))
	else:
		for entry in [["Sentarse",1],["Levantarse",0]]:
			button(content,entry[0],func():game.net.send(2235,[entry[1]]))

func show_signs() -> void:
	var content := window("signs","Señales",Vector2i(300,420))
	var grid := GridContainer.new(); grid.columns = 3; content.add_child(grid)
	for entry in [[1,"1"],[2,"2"],[3,"3"],[4,"4"],[5,"5"],[6,"6"],[7,"7"],[8,"8"],[9,"9"],[0,"0"],[13,"!"],[15,"Sonrisa"],[14,"Balón"],[17,"Amarilla"],[16,"Roja"]]:
		button(grid,str(entry[1]),func():game.native_room.avatar_action("sign",int(entry[0])))

func show_settings() -> void:
	if game.native_room.enabled:
		await show_native_room_preferences()
		return
	var content := window("settings","Opciones",Vector2i(470,385))
	var tabs := TabContainer.new();tabs.size_flags_vertical = Control.SIZE_EXPAND_FILL;content.add_child(tabs)
	var personal := settings_page(tabs,"Preferencias")
	var hotel := settings_page(tabs,"Hotel")
	var account := settings_page(tabs,"Cuenta")
	if game.native_room.enabled:
		button(hotel,"Recepción y actividades",func():game.activity_windows.show_reception())
		button(hotel,"Vista del hotel",func():preload("res://scripts/p10_windows.gd").hotel(game.native_room))
		button(hotel,"Oferta especial",func():preload("res://scripts/p10_windows.gd").offer(game.native_room))
		button(hotel,"Solicitudes de entrada",func():game.activity_windows.show_doorbell_queue())
		button(hotel,"Cámara",game.camera_windows.open)
		button(account,"Mi perfil",func():game.profile_windows.show_profile(int(game.self_id)))
		button(personal,"Preferencias del personaje",func():game.profile_windows.show_preferences())
		button(account,"Confirmar banco pendiente",game.native_chat.resolve_bank_pending)
	button(hotel,"Tienda",show_catalog)
	button(hotel,"Mis cosas",show_inventory)
	button(hotel,"Juegos",game.minigames.show_launcher)
	button(hotel,"Ayuda",show_help)
	button(personal,"Sonido",func():game.audio.show_settings(game))
	button(personal,"Escala original",func():game.camera.zoom = Vector2(.85,.85))
	var follow := CheckButton.new()
	follow.text = "Seguir al avatar con la cámara"
	follow.button_pressed = game.follow_camera
	follow.toggled.connect(func(enabled: bool):game.set_camera_follow(enabled))
	personal.add_child(follow)
	button(account,"Conexión",game.show_connect)
	if not game.cms.native_login_url.is_empty():
		button(account,"Mi cuenta",func():
			if game.account_windows == null:
				game.account_windows = preload("res://scripts/account_windows.gd").new();game.account_windows.game = game;game.add_child(game.account_windows)
			game.account_windows.show_account())
	if game.net.online: button(hotel,"Ajustes de la sala",func():game.net.send(3129,[game.current_room]))

func show_native_room_preferences() -> void:
	var body := window("settings","Ajustes",Vector2i(343,555 if owns_current_room() else 511),true)
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	body.add_child(scroll)
	var content := VBoxContainer.new()
	content.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(content)
	var feedback := note(content,"Cargando ajustes…")
	var result: Dictionary = await game.cms.native.request("profile.preferences")
	if not Ui.current(content):return
	if result.has("error"):
		feedback.text = "No se pudieron cargar los ajustes."
		return
	feedback.hide()
	var values: Dictionary = result.preferences
	var pending := {}
	var timer := Timer.new();timer.one_shot = true;timer.wait_time = .2;content.add_child(timer)
	var state := {"saving":false}
	var session: int = game.cms.generation
	var commit := func():
		if pending.is_empty():return
		if state.saving:
			if Ui.current(timer):timer.start()
			return
		var batch := pending.duplicate();pending.clear()
		state.saving = true
		var saved: Dictionary = await game.cms.native.request("profile.preferences.save",{"preferences":batch})
		state.saving = false
		if session != game.cms.generation:return
		if saved.get("success",false):
			if batch.has("system"):values.volume_system = str(batch.system)
			if batch.has("furniture"):values.volume_furni = str(batch.furniture)
			if batch.has("music"):values.volume_trax = str(batch.music)
			game.audio.apply_account_preferences(values)
		if not Ui.current(content):return
		feedback.visible = saved.has("error")
		feedback.text = "No se pudo guardar el cambio."
		if not pending.is_empty():timer.start()
	timer.timeout.connect(commit)
	content.get_window().close_requested.connect(commit)
	for entry in [["oldChat","old_chat","Preferir chat clásico"],["blockRoomInvites","block_roominvites","Ignorar invitaciones a salas"],["blockCameraFollow","block_camera_follow","Desactivar seguimiento de cámara"]]:
		var control := CheckBox.new();control.text = entry[2]
		var camera_option: bool = entry[0] == "blockCameraFollow"
		control.button_pressed = not game.follow_camera if camera_option else str(values.get(entry[1],"0")) == "1"
		style_hotel_checkbox(control)
		content.add_child(control)
		control.toggled.connect(func(enabled):
			if camera_option:game.set_camera_follow(not enabled)
			pending[entry[0]] = enabled
			timer.start())
	for entry in [["placeMultiple","Colocar varios objetos"],["skipConfirmation","Saltar confirmación de compra"]]:
		var control := CheckBox.new()
		control.text = entry[1]
		control.set_pressed_no_signal(catalog_preference(entry[0]))
		style_hotel_checkbox(control)
		content.add_child(control)
		control.toggled.connect(func(enabled):save_catalog_preference(entry[0],enabled))
	content.add_child(HSeparator.new())
	note(content,"Volumen")
	for entry in [["system","volume_system","Interfaz"],["furniture","volume_furni","Muebles"],["music","volume_trax","Música"]]:
		note(content,entry[2])
		var track := row(content)
		var quieter := volume_icon(track,"volume-low.png")
		quieter.tooltip_text = "Volumen bajo"
		var slider := HSlider.new()
		slider.max_value = 100
		slider.step = 1
		slider.value = float(values.get(entry[1],100))
		slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		slider.custom_minimum_size.y = 17
		track.add_child(slider)
		var louder := volume_icon(track,"volume-high.png")
		louder.tooltip_text = "Volumen alto"
		slider.value_changed.connect(func(value):
			pending[entry[0]] = int(value)
			quieter.modulate.a = .6 if value >= 50 else 1.0
			louder.modulate.a = 1.0 if value >= 50 else .6
			timer.start())
	if owns_current_room():await room_owner_tools(content)

func owns_current_room() -> bool:
	return game.native_room.active and int(game.room.get("ownerId",0)) == int(game.self_id)

func room_owner_tools(content: VBoxContainer) -> void:
	var id: int = game.current_room
	var generation: int = game.native_room.generation
	content.add_child(HSeparator.new())
	note(content,"Tu sala")
	var portrait := TextureRect.new()
	portrait.custom_minimum_size = Vector2(84,72)
	portrait.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	portrait.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	portrait.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	portrait.texture = hotel_art("thumbnail_placeholder.png")
	content.add_child(portrait)
	var status := Label.new()
	status.hide()
	button(content,"Capturar miniatura",func():
		if not owns_current_room() or game.native_room.generation != generation:return
		status.show()
		await game.camera_windows.capture_view("thumbnail",content,status)
		if Ui.current(content) and game.native_room.generation == generation:await update_room_thumbnail(portrait,id,generation))
	button(content,"Ajustes de la sala",func():
		if owns_current_room() and game.native_room.generation == generation:game.native_room.edit(id))
	button(content,"Abrir el editor de planos",func():
		if owns_current_room() and game.native_room.generation == generation:show_floor_editor(id,generation))
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	content.add_child(status)
	await update_room_thumbnail(portrait,id,generation)

func update_room_thumbnail(portrait: TextureRect, id: int, generation: int) -> void:
	var result: Dictionary = await game.cms.native.request("camera.thumbnail")
	if not Ui.current(portrait) or game.native_room.generation != generation:return
	var image: Texture2D = game.camera_windows.photo_texture(result)
	if image == null:image = game.camera_windows.original_texture("thumbnail/%d.png" % id)
	if image != null:portrait.texture = image

func show_floor_editor(id: int, generation: int) -> void:
	var content := window("room_floor","Editor de planos",Vector2i(570,510),true)
	var status := note(content,"Cargando plano…")
	var result: Dictionary = await game.cms.native.request("rooms.floor.read",{"roomId":id})
	if not Ui.current(content) or game.native_room.generation != generation:return
	if result.has("error"):
		status.text = FloorEditor.error_message(str(result.error))
		return
	Ui.retire(status)
	var editor := FloorEditor.new()
	editor.populate(content,game,result)

static func style_hotel_checkbox(control: CheckBox) -> void:
	var background := StyleBoxEmpty.new()
	for state in ["normal","pressed","hover","hover_pressed","disabled","focus"]:
		control.add_theme_stylebox_override(state,background)
	control.custom_minimum_size.y = 19

static func volume_icon(parent: Node,file: String) -> TextureRect:
	var icon := TextureRect.new()
	icon.texture = hotel_art(file)
	icon.custom_minimum_size = Vector2(14,14)
	icon.stretch_mode = TextureRect.STRETCH_KEEP_CENTERED
	parent.add_child(icon)
	return icon

func show_hotel_extras() -> void:
	var content := window("hotel_extras","Opciones del hotel",Vector2i(284,278),true)
	button(content,"Ayuda",show_help)
	button(content,"Preferencias de amigos",show_friend_preferences)
	button(content,"Ciudadanía y talentos",func():game.profile_windows.show_talents())
	button(content,"Salas en venta",show_room_sales.bind(0))
	button(content,"Mi cuenta",func():
		if game.account_windows == null:
			game.account_windows = preload("res://scripts/account_windows.gd").new()
			game.account_windows.game = game
			game.add_child(game.account_windows)
		game.account_windows.show_account())

func settings_page(tabs: TabContainer,caption: String) -> VBoxContainer:
	var scroll := ScrollContainer.new();scroll.name = caption;scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED;tabs.add_child(scroll)
	var column := VBoxContainer.new();column.size_flags_horizontal = Control.SIZE_EXPAND_FILL;scroll.add_child(column)
	return column

func show_room_editor(data: Dictionary) -> void:
	game.native_room.editor_generation += 1
	var content := window("room_settings","Ajustes de la sala",Vector2i(400,410))
	var tabs := TabContainer.new()
	tabs.size_flags_vertical = Control.SIZE_EXPAND_FILL
	content.add_child(tabs)
	var general := tab_page(tabs,"General")
	var access := tab_page(tabs,"Acceso")
	var options := tab_page(tabs,"Opciones")
	note(general,"Nombre")
	var name_field := input(general,"Nombre",data.name)
	name_field.max_length = 60 if game.native_room.enabled else 25
	note(general,"Descripción")
	var description := input(general,"Descripción",data.description)
	description.max_length = 255 if game.native_room.enabled else 128
	note(access,"Acceso a la sala")
	var door := OptionButton.new()
	door.name = "RoomAccessMode"
	for mode in ["Abierta","Timbre","Contraseña","Invisible"]: door.add_item(mode)
	door.select(clampi(int(data.door),0,3))
	access.add_child(door)
	var password := input(access,"Nueva contraseña")
	password.secret = true; password.secret_character = "*"
	note(access,"Máximo de visitantes")
	var capacity := SpinBox.new()
	capacity.name = "RoomCapacity";capacity.tooltip_text = "Máximo de visitantes"
	# Original commands can set a limit outside the category editor's range.
	# Opening the form must preserve that saved value instead of clamping it.
	capacity.min_value = mini(10,int(data.capacity));capacity.max_value = maxi(int(data.capacity_limit),int(data.capacity));capacity.value = data.capacity
	access.add_child(capacity)
	note(general,"Categoría")
	var category := OptionButton.new()
	for item in categories:
		category.add_item(item.name,int(item.id))
		if int(item.id) == int(data.category): category.select(category.item_count-1)
	general.add_child(category)
	var toggles := {}
	for item in [["pets","Permitir mascotas"],["food","Las mascotas pueden comer"],["walkthrough","Caminar a través de avatares"],["hide_walls","Ocultar paredes"]]:
		var toggle := CheckBox.new()
		toggle.text = item[1]
		toggle.button_pressed = data[item[0]]
		options.add_child(toggle)
		toggles[item[0]] = toggle
	var actions := row(content)
	button(actions,"Guardar",func():
		var updated := data.duplicate(true)
		updated.name = name_field.text
		updated.description = description.text
		updated.door = door.selected
		updated.capacity = int(capacity.value)
		updated.category = category.get_selected_id()
		for key in toggles: updated[key] = toggles[key].button_pressed
		save_room_options(updated,password.text))
	button(actions,"Eliminar sala",func():
		var confirmation := ConfirmationDialog.new()
		confirmation.title = "Eliminar sala"
		confirmation.dialog_text = "¿Eliminar esta sala? Esta acción no se puede deshacer."
		confirmation.ok_button_text = "Eliminar"
		confirmation.confirmed.connect(func():
			if game.native_room.enabled: game.native_room.delete(int(data.id))
			else: game.net.send(532,[int(data.id)]))
		content.add_child(confirmation)
		confirmation.popup_centered())

func save_room_options(data: Dictionary, password := "") -> void:
	if game.native_room.enabled: game.native_room.save_options(data,password); return
	var fields: Array = [int(data.id),str(data.name),str(data.description),int(data.door),password,int(data.capacity),int(data.category),data.tags.size()]
	fields.append_array(data.tags)
	fields.append_array([int(data.trade),bool(data.pets),bool(data.food),bool(data.walkthrough),bool(data.hide_walls),int(data.wall_thickness),int(data.floor_thickness)])
	fields.append_array(data.moderation)
	fields.append_array(data.chat)
	game.net.send(1969,fields)

func show_appearance() -> void:
	var content: VBoxContainer = game.equipment.panel("Apariencia","appearance")
	var message := note(content,"Cargando rasgos…")
	var data: Dictionary = await game.cms.native.request("economy.equipment.appearance-options")
	if not Ui.current(content):return
	var state: Dictionary = await game.cms.native.request("economy.equipment.state")
	if not Ui.current(content):return
	if not Ui.current(content):return
	if data.has("error") or state.has("error"):
		message.text = str(data.get("error",state.get("error","No se pudo cargar la apariencia.")));return
	message.hide()
	var form := VBoxContainer.new()
	form.size_flags_vertical = Control.SIZE_EXPAND_FILL
	content.add_child(form)
	var current := {}
	for component in str(state.get("baseFigure",state.get("figure",""))).split(".",false):
		var bits := component.split("-")
		if bits.size() >= 2:current[bits[0]] = bits
	var by_type := {"hr":[],"hd":[]}
	for entry in data.get("entries",[]):
		if by_type.has(entry.type):by_type[entry.type].append(entry)
	var palettes := {}
	for palette in data.get("palettes",[]):palettes[int(palette.id)] = palette.colors
	var chosen := {}
	for kind in by_type:
		var segment: Array = Array(current.get(kind,PackedStringArray()))
		var entries: Array = by_type[kind]
		if entries.is_empty():
			message.text = "No se pudieron cargar todos los rasgos.";message.show();return
		var wanted := int(segment[1]) if segment.size() > 1 else 0
		var match_index := entries.find_custom(func(entry):return int(entry.id) == wanted or int(str(entry.figure).get_slice("-",1)) == wanted)
		chosen[kind] = {"entry":entries[maxi(0,match_index)],"color":int(segment[2]) if segment.size() > 2 else -1}
	var view := {"form":form,"message":message,"by_type":by_type,"palettes":palettes,"chosen":chosen,"tab":"hr","saving":false}
	build_appearance(view)

func trait_colors(view: Dictionary,kind: String) -> Array:
	return view.palettes.get(int(view.chosen[kind].entry.get("paletteId",0)),[])

func appearance_figure(view: Dictionary,variant := {}) -> String:
	var parts := PackedStringArray()
	for kind in ["hr","hd"]:
		var selected: Dictionary = view.chosen[kind]
		var entry: Dictionary = variant if str(variant.get("type","")) == kind else selected.entry
		var bits := str(entry.figure).split("-")
		var piece := bits[0]+"-"+bits[1]
		var colors: Array = view.palettes.get(int(entry.get("paletteId",0)),[])
		if entry.get("colorable",false) and not colors.is_empty():
			var valid := colors.any(func(value):return int(value.id) == int(selected.color))
			var color_id: int = int(selected.color) if valid else int(colors[0].id)
			piece += ("-"+str(color_id)).repeat(maxi(1,bits.size()-2))
		parts.append(piece)
	return ".".join(parts)

func build_appearance(view: Dictionary,position := 0) -> void:
	var form: VBoxContainer = view.form
	for child in form.get_children():form.remove_child(child);child.queue_free()
	var preview := row(form)
	var sample := CenterContainer.new();sample.custom_minimum_size = Vector2(127,145);preview.add_child(sample)
	var art: Control = game.equipment.thumbnail(appearance_figure(view),sample,Vector2i(116,140),false,1.8)
	art.custom_minimum_size = Vector2(116,140)
	var summary := VBoxContainer.new();summary.size_flags_horizontal = Control.SIZE_EXPAND_FILL;preview.add_child(summary)
	note(summary,"Tu apariencia")
	note(summary,"Cambia cabello, rostro y piel.")
	for kind in ["hr","hd"]:
		var data: Dictionary = view.chosen[kind]
		var colors := trait_colors(view,kind)
		var label := "Color del cabello" if kind == "hr" else "Color de piel"
		note(summary,label)
		var color_row := row(summary)
		var picker := OptionButton.new();picker.tooltip_text = label;color_row.add_child(picker)
		if not colors.is_empty() and not colors.any(func(value):return int(value.id) == int(data.color)):data.color = int(colors[0].id)
		var swatch := ColorRect.new();swatch.custom_minimum_size = Vector2(20,16);swatch.mouse_filter = Control.MOUSE_FILTER_IGNORE
		color_row.add_child(swatch)
		for color in colors:
			var value := str(color.get("hexCode",color.get("hex","FFFFFF")))
			picker.add_item("#"+value,int(color.id))
			if int(color.id) == int(data.color):
				picker.select(picker.item_count-1);swatch.color = Color.html(value)
		picker.disabled = colors.is_empty() or not data.entry.get("colorable",false)
		picker.item_selected.connect(func(_index):data.color = picker.get_selected_id();build_appearance(view))
	var tabs := row(form)
	for kind in ["hr","hd"]:
		game.equipment.mode_tab(tabs,"Cabello" if kind == "hr" else "Rostro",func():view.tab = kind;build_appearance(view),view.tab == kind)
	var scroll: ScrollContainer = game.equipment.grid_scroll(form,160)
	var grid := GridContainer.new();grid.columns = 6 if form.get_window().size.x >= 390 else 5
	grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL;scroll.add_child(grid)
	var entries: Array = view.by_type[view.tab]
	var next := [0]
	var load_cells := func():
		var stop := mini(next[0]+36,entries.size())
		for index in range(next[0],stop):
			var entry: Dictionary = entries[index]
			var card := Button.new();card.custom_minimum_size = Vector2(48,44);card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			card.tooltip_text = str(entry.name);card.toggle_mode = true
			game.equipment.style_cell(card);grid.add_child(card)
			card.set_pressed_no_signal(int(entry.id) == int(view.chosen[view.tab].entry.id))
			var image: Control = game.equipment.thumbnail(appearance_figure(view,entry),card,Vector2i(42,38),true)
			image.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
			image.offset_left = -21;image.offset_right = 21
			image.offset_top = -19;image.offset_bottom = 19
			card.pressed.connect(func():
				view.chosen[view.tab].entry = entry;build_appearance(view,scroll.scroll_vertical))
		next[0] = stop
	var bar := scroll.get_v_scroll_bar()
	bar.value_changed.connect(func(value):
		if value >= bar.max_value-bar.page-100.0:load_cells.call())
	for batch in range(maxi(1,ceili(float(position)/220.0))):load_cells.call()
	scroll.set_deferred("scroll_vertical",position)
	var actions := row(form)
	var save := button(actions,"Guardar apariencia",func():save_appearance(view))
	save.size_flags_horizontal = Control.SIZE_EXPAND_FILL

func save_appearance(view: Dictionary) -> void:
	if view.saving:return
	view.saving = true
	var traits := {"hair":int(view.chosen.hr.entry.id),"hairColor":int(view.chosen.hr.color),
		"face":int(view.chosen.hd.entry.id),"skinColor":int(view.chosen.hd.color)}
	var result: Dictionary = await game.cms.native.request("economy.equipment.appearance",{"traits":traits})
	if not Ui.current(view.form):return
	view.saving = false
	if result.has("error"):view.message.text = str(result.error);view.message.show();return
	if is_instance_valid(game.local_avatar):game.apply_figure(game.local_avatar,str(result.figure))

func show_help() -> void:
	var content := window("help","Ayuda",Vector2i(460,315))
	if game.native_room.enabled and not game.cms.native_login_url.is_empty():
		var actions := flowing_controls(content)
		button(actions,"Pedir ayuda",func():game.moderation_windows.show_report())
		button(actions,"Ayuda de un guía",func():game.help_windows.show_help())
		button(actions,"Herramientas del equipo",func():game.moderation_windows.show_tickets())
	note(content,"Clic: seleccionar personaje u objeto.\nClic izquierdo: caminar.\nDoble clic: usar furni. Rueda: zoom.\nArrastre central: cámara. Espacio: seguir avatar.\nEnter: chat. R: girar objeto.\nEsc: cancelar colocación.")

func show_achievements() -> void:
	game.profile_windows.show_achievements()

func on_packet(header: int, r) -> void:
	match header:
		1498:
			room_options = r.room_settings()
			if r.valid: show_room_editor(room_options)
		948:
			if windows.has("room_settings") and is_instance_valid(windows.room_settings): windows.room_settings.queue_free()
		1555,2897: notify("No se pudieron guardar los ajustes de la sala. Revisa tus permisos y los campos.")
		1562:
			categories.clear()
			for n in range(r.count(1000)):
				var data := {"id":r.i(),"name":r.s(),"visible":r.boolean(),"automatic":r.boolean()}
				r.s(); r.s()
				var staff_only: bool = r.boolean()
				if data.visible and not staff_only: categories.append(data)
		3475: game.hud.balances[0] = str(int(r.s().to_float())); refresh_catalog_wallet()
		2018:
			for n in range(r.count(100)):
				var currency: int = r.i()
				var amount: int = r.i()
				if currency == 5: game.hud.balances[1] = str(amount)
			refresh_catalog_wallet()
		3130:
			r.i()
			if r.i() == 0: friends.clear()
			for n in range(r.count()):
				var data: Dictionary = r.friend()
				if r.valid: friends[int(data.id)] = data
			refresh_friends()
		2800:
			for n in range(r.count(500)): r.i(); r.s()
			for n in range(r.count()):
				var type: int = r.i()
				if type == -1: friends.erase(r.i())
				else:
					var data: Dictionary = r.friend()
					if r.valid: friends[int(data.id)] = data
			refresh_friends()
		280:
			r.i(); requests.clear()
			for n in range(r.count()):
				var data := {"id":r.i(),"name":r.s(),"figure":r.s(),"request":true}
				requests[int(data.id)] = data
			refresh_friends()
		2219:
			var data := {"id":r.i(),"name":r.s(),"figure":r.s(),"request":true}
			requests[int(data.id)] = data
			refresh_friends()
		1587:
			var id: int = r.i()
			append_message(id,str(friends.get(id,{}).get("name",id))+": "+r.s())
			if not windows.has("im_"+str(id)) or not is_instance_valid(windows["im_"+str(id)]): show_conversation(id)
		994:
			r.i()
			# This server uses fragment -1 for an empty inventory.
			if r.i() <= 0: inventory.clear()
			for n in range(r.count()):
				var item: Dictionary = r.inventory_item()
				if r.valid: inventory[int(item.id)] = item
			refresh_inventory()
		104:
			var item: Dictionary = r.inventory_item()
			if r.valid: inventory[int(item.id)] = item
			refresh_inventory()
		159: inventory.erase(absi(r.i())); refresh_inventory()
		3151: game.net.send(3150,[])
		2690:
			r.s(); r.s(); navigator.clear()
			for n in range(r.count(1000)):
				r.s(); r.s(); r.i(); r.boolean(); r.i()
				for m in range(r.count()): navigator.append(r.room_data())
			if views.has("rooms") and is_instance_valid(views.rooms):
				views.rooms.clear()
				for data in navigator:
					views.rooms.add_item("%s · %d/%d · %s" % [data.name,data.users,data.capacity,data.owner])
					views.rooms.set_item_metadata(views.rooms.item_count-1,data)
		1304:
			var id: int = r.i()
			if windows.has("create_room") and is_instance_valid(windows.create_room): windows.create_room.queue_free()
			game.enter_room(id)
		1032:
			catalog_pages.clear()
			flatten_catalog(r.catalog_node())
			refresh_catalog()
		804:
			catalog_page = r.i(); r.s(); r.s()
			for n in range(r.count(500)): r.s()
			for n in range(r.count(500)): r.s()
			offers.clear()
			for n in range(r.count(5000)): offers.append(r.catalog_offer())
			refresh_catalog()
		869: game.net.send(3150,[]); notify("Compra completada. El objeto está en Mis cosas.")
		1404,3770: notify("El servidor no permitió la compra. Código: "+str(r.i()))
		2505:
			var id: int = r.i()
			r.i()
			var other: int = r.i()
			r.i()
			trade = {"other":other if id == game.self_id else id,"accepted":{},"items":{}}
			show_trade()
		2024:
			var items := {}
			for n in range(2):
				var id: int = r.i()
				items[id] = []
				for m in range(r.count()): items[id].append(r.inventory_item(true))
				r.i(); r.i()
			trade["items"] = items
			trade["accepted"] = {}
			trade["confirmation"] = false
			refresh_trade()
		2568:
			var id: int = r.i()
			if not trade.has("accepted"): trade["accepted"] = {}
			trade.accepted[id] = r.i() == 1
			refresh_trade()
		2720: trade["confirmation"] = true; refresh_trade()
		1001,1373:
			trade.clear()
			if windows.has("trade") and is_instance_valid(windows.trade): windows.trade.queue_free()
			game.net.send(3150,[])
			if header == 1001: notify("Intercambio completado.")
		3128:
			if not trade.is_empty(): notify("El intercambio ya no está abierto.")
		217,1254,3058,2873: notify("El intercambio no está disponible para esta selección.")
		3359,892,3048: notify("El servidor no permitió la acción de amigos o mensajes.")

func show_reward_track() -> void:
	var content := window("reward_track","Ruta de recompensas",Vector2i(460,510),true)
	var feedback := note(content,"Cargando progreso…")
	var result: Dictionary = await game.cms.native.request("reward_track.state")
	if not Ui.current(content):return
	if result.has("error"):
		feedback.text = "No se pudo consultar el progreso."
		button(content,"Actualizar",show_reward_track)
		return
	feedback.text = "Introducción · %d puntos" % int(result.points)
	var prize_list := VBoxContainer.new()
	content.add_child(prize_list)
	for prize in result.prizes:
		var name := "Placa prémium" if prize.premium else "Placa de introducción"
		var caption := name+" · Recogida" if prize.claimed else "%s · %d puntos" % [name,int(prize.points)]
		var action := button(prize_list,caption,claim_reward.bind(str(prize.id),feedback))
		action.disabled = prize.claimed or int(result.points) < int(prize.points) or prize.premium and not result.premium
	if not result.premium:
		var price := "%d créditos" % int(result.credits)
		if int(result.diamonds) > 0:price += " + %d diamantes" % int(result.diamonds)
		button(content,"Desbloquear prémium · "+price,confirm_reward_premium.bind(price))
	button(content,"Actualizar",show_reward_track)
	var filter := OptionButton.new()
	for label in ["Todas las tareas","En progreso","Completadas"]:filter.add_item(label)
	content.add_child(filter)
	var tasks := list(content)
	var refresh := func(selected: int):
		tasks.clear()
		for task in result.tasks:
			var completed := int(task.progress) >= int(task.target)
			if selected == 1 and completed or selected == 2 and not completed:continue
			tasks.add_item("%s  ·  %d / %d  ·  %d pts" % [task.name,int(task.progress),int(task.target),int(task.points)])
	filter.item_selected.connect(refresh)
	refresh.call(0)
	button(content,"Ver logros",show_achievements)

func claim_reward(prize: String,feedback: Label) -> void:
	var reply: Dictionary = await game.cms.native.request("reward_track.claim",{"prizeId":prize})
	if not Ui.current(feedback):return
	if reply.has("error"):
		feedback.text = "No se confirmó la recompensa. Actualiza para comprobar el estado."
		return
	show_reward_track()

func confirm_reward_premium(price: String) -> void:
	var content := window("reward_premium","Desbloquear prémium",Vector2i(355,163),true)
	note(content,"Precio: "+price)
	var feedback := note(content,"")
	var confirm := button(content,"Confirmar compra",func():purchase_reward_premium(feedback))
	feedback.set_meta("confirm",confirm)

func purchase_reward_premium(feedback: Label) -> void:
	var confirm: Button = feedback.get_meta("confirm")
	confirm.disabled = true
	var result: Dictionary = await game.cms.native.request("reward_track.buy_premium")
	if not Ui.current(feedback):return
	if result.has("error"):
		feedback.text = "Saldo insuficiente." if result.error == "insufficient_funds" else "No se confirmó la compra."
		confirm.disabled = false
		return
	Ui.retire(feedback.get_window())
	show_reward_track()
