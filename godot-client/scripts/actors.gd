extends Node
const Assets = preload("res://scripts/nitro_assets.gd")
const PackageJournal = preload("res://scripts/pet_package_journal.gd")
var game
var pets: Dictionary = {}
var bots: Dictionary = {}
var pet_details: Dictionary = {}
var bot_settings: Dictionary = {}
var training: Dictionary = {}
var selected_kind := ""
var inventory_list: ItemList
var commands: Dictionary = Assets.json_file("res://data/pet_commands.json")
var current_pet := 0
var inventory_generation := 0
var inspection_generation := 0
var inventory_more: Button
var inventory_next := 0
var inventory_loading := false
var inventory_place: Button
var inventory_preview: Control
var inventory_label: Label
var inventory_has_more := false
var inventory_embedded := false
var inventory_pet_types: Array = []
var respect_pending := false
var respect_pet_id := 0
var command_pending := false
var bot_inspection_generation := 0
var bot_setting_generation := 0
var current_bot := 0
var awarded: Dictionary = {}
var pet_item_target := 0
var pet_item_species := 16
var pet_item_pending := false
var breed_parent := 0
var breed_pending := false
var compost_pending := false
var saddle_pending := false
var package_pending := false
var package_generation := 0
var riding_pending := false
var riding_pet_id := 0
var public_riding_pending := false
var pending_serial := 0
var pending_requests: Dictionary = {}

func begin_pending(kind: String) -> int:
	pending_serial += 1
	pending_requests[kind] = pending_serial
	return pending_serial

func finish_pending(kind: String, serial: int, keep_pending := false) -> bool:
	# A failed admission can change room generation without clearing this room.
	# Release only this response's control, even when its room result is stale.
	if int(pending_requests.get(kind,-1)) != serial:return false
	if not keep_pending:
		pending_requests.erase(kind);set(kind,false)
		if kind == "respect_pending":respect_pet_id = 0
		if kind == "riding_pending":riding_pet_id = 0
		refresh_pending_control(kind)
	return true

func refresh_pending_control(kind: String) -> void:
	var window = game.services.windows.get("pet")
	if not preload("res://scripts/ui_lifecycle.gd").current(window):return
	var captions := {"respect_pending":["Acariciar"],"saddle_pending":["Quitar silla"],"riding_pending":["Montar caballo","Bajar del caballo"],"public_riding_pending":["Solo puedo montar yo","Permitir montar a otros"],"compost_pending":["Convertir en compost"]}
	var pending: Array = [window]
	while not pending.is_empty():
		var node = pending.pop_back()
		if node is Button and node.text in captions.get(kind,[]):node.disabled = bool(get(kind))
		pending.append_array(node.get_children())

func reset() -> void:
	pending_requests.clear()
	riding_pending = false;riding_pet_id = 0;public_riding_pending = false
	package_pending = false; package_generation += 1
	if is_instance_valid(game.services.windows.get("pet_package")): game.services.windows.pet_package.queue_free()
	respect_pet_id = 0
	pet_item_target = 0; pet_item_pending = false
	breed_parent = 0; breed_pending = false
	compost_pending = false
	saddle_pending = false; pet_item_species = 16
	respect_pending = false; command_pending = false; awarded.clear()
	bot_inspection_generation += 1; bot_setting_generation += 1; current_bot = 0
	inventory_generation += 1; inspection_generation += 1; inventory_loading = false; inventory_next = 0
	pets.clear(); bots.clear(); pet_details.clear(); bot_settings.clear(); training.clear(); selected_kind = ""; current_pet = 0
	for key in ["companions","pet","pet_training","inhabitant","bot","bot_setting"]:
		if is_instance_valid(game.services.windows.get(key)): game.services.windows[key].queue_free()

func room_changed() -> void:
	pending_requests.clear()
	riding_pending = false;riding_pet_id = 0;public_riding_pending = false
	package_pending = false; package_generation += 1
	if is_instance_valid(game.services.windows.get("pet_package")): game.services.windows.pet_package.queue_free()
	respect_pet_id = 0
	pet_item_target = 0; pet_item_pending = false
	breed_parent = 0; breed_pending = false
	compost_pending = false
	saddle_pending = false; pet_item_species = 16
	respect_pending = false; command_pending = false
	bot_inspection_generation += 1; bot_setting_generation += 1; current_bot = 0
	inspection_generation += 1; current_pet = 0; pet_details.clear(); training.clear()
	for pet in pets.values(): pet.placeable = false
	for bot in bots.values(): bot.placeable = false
	if is_instance_valid(inventory_place) and game.native_room.enabled: inventory_place.disabled = true
	for key in ["pet","pet_training","inhabitant","bot","bot_setting"]:
		if is_instance_valid(game.services.windows.get(key)): game.services.windows[key].queue_free()

func handle(header: int, reader) -> bool:
	match header:
		3522:
			reader.i()
			if reader.i() <= 0: pets.clear()
			for n in range(reader.count(5000)):
				var pet: Dictionary = reader.pet()
				if reader.valid: pets[int(pet.id)] = pet
			refresh_inventory(); return true
		3086:
			bots.clear()
			for n in range(reader.count(5000)):
				var bot: Dictionary = reader.bot()
				if reader.valid: bots[int(bot.id)] = bot
			refresh_inventory(); return true
		2101,1352:
			var item: Dictionary = reader.pet() if header == 2101 else reader.bot()
			if reader.valid: (pets if header == 2101 else bots)[int(item.id)] = item
			refresh_inventory(); return true
		3253,233:
			(pets if header == 3253 else bots).erase(reader.i())
			refresh_inventory(); return true
		2901:
			var info: Dictionary = reader.pet_info()
			if reader.valid:
				pet_details[int(info.id)] = info
				if current_pet == int(info.id): show_pet(info)
			return true
		1924:
			var index: int = reader.i(); var id: int = reader.i(); var figure: Dictionary = reader.pet_figure()
			var saddle: bool = reader.boolean(); var riding: bool = reader.boolean()
			if reader.valid and game.units.has(index):
				var actor = game.units[index]
				if actor.unit_type == 2:
					actor.set_figure(figure.figure)
					var details: Dictionary = actor.get_meta("unit",{}); details.saddle = saddle; details.riding = riding; actor.set_meta("unit",details)
			if pet_details.has(id): pet_details[id].rider = riding; pet_details[id].saddle = saddle
			return true
		1164:
			var id: int = reader.i(); var all: Array = []; var enabled: Array = []
			for n in range(reader.count(1000)): all.append(reader.i())
			for n in range(reader.count(1000)): enabled.append(reader.i())
			if reader.valid: training[id] = {"all":all,"enabled":enabled}; show_training(id)
			return true
		1618:
			var id: int = absi(reader.i()); var skill: int = reader.i(); var data: String = reader.s()
			if not bot_settings.has(id): bot_settings[id] = {}
			bot_settings[id][skill] = data
			show_bot_setting(id,skill,data)
			return true
		2913,639:
			game.services.notify("El servidor no permitió colocar o cambiar este personaje (código %d)." % reader.i())
			return true
	return false

func show_inventory(kind: String) -> void:
	if kind not in ["pet","bot"]: return
	if not game.native_room.enabled and not game.services.online(): return
	inventory_generation += 1; inventory_loading = false; inventory_next = 0
	selected_kind = kind
	inventory_embedded = false
	var content = game.services.window("companions","Mis cosas",Vector2i(523,337))
	var tabs = game.services.row(content)
	game.services.tab(tabs,"Furnis",game.services.show_inventory)
	game.services.tab(tabs,"Ropa y equipo",game.show_wardrobe)
	game.services.tab(tabs,"Mascotas",func():show_inventory("pet"),kind == "pet")
	game.services.tab(tabs,"Bots",func():show_inventory("bot"),kind == "bot")
	if game.native_room.enabled:game.services.tab(tabs,"Efectos",func():game.effect_windows.show())
	inventory_list = game.services.list(content)
	inventory_list.item_activated.connect(func(index):begin_placement(int(inventory_list.get_item_metadata(index))))
	inventory_place = game.services.button(content,"Colocar selección",func():
		var selected := inventory_list.get_selected_items()
		if not selected.is_empty(): begin_placement(int(inventory_list.get_item_metadata(selected[0]))))
	refresh_inventory()
	if game.native_room.enabled:
		inventory_place.disabled = true
		inventory_list.item_selected.connect(func(index):
			var item: Dictionary = (pets if selected_kind == "pet" else bots).get(int(inventory_list.get_item_metadata(index)),{})
			inventory_place.disabled = not item.get("placeable",false))
		var controls = game.services.row(content)
		game.services.button(controls,"Actualizar",func():load_native_inventory())
		if kind=="pet" and not PackageJournal.load_request(int(game.self_id)).is_empty():
			game.services.button(controls,"Comprobar paquete pendiente",func():recover_pet_package())
		inventory_more = game.services.button(controls,"Cargar más",func():load_native_inventory(inventory_next,true))
		inventory_more.disabled = true
		load_native_inventory(); return
	game.net.send(3095 if kind == "pet" else 3848,[])

func embed_inventory(kind: String,content: VBoxContainer) -> void:
	inventory_generation += 1;inventory_loading = false;inventory_has_more = false;inventory_next = 0
	selected_kind = kind;inventory_embedded = true
	var columns: HBoxContainer = game.services.row(content)
	columns.size_flags_vertical = Control.SIZE_EXPAND_FILL
	inventory_list = game.services.list(columns)
	inventory_list.max_columns = 4;inventory_list.fixed_column_width = 57
	inventory_list.fixed_icon_size = Vector2i(34,34);inventory_list.icon_mode = ItemList.ICON_MODE_TOP
	var details := VBoxContainer.new();details.custom_minimum_size.x = 185;columns.add_child(details)
	inventory_preview = Control.new();inventory_preview.custom_minimum_size = Vector2(150,128);details.add_child(inventory_preview)
	inventory_preview.clip_contents = true
	inventory_label = game.services.note(details,"Elige un bot" if kind == "bot" else "Elige una mascota")
	inventory_place = game.services.button(details,"Colocar en sala",func():
		var row := inventory_list.get_selected_items()
		if not row.is_empty():begin_placement(int(inventory_list.get_item_metadata(row[0]))))
	inventory_place.disabled = true
	inventory_list.item_selected.connect(func(row):preview_inventory_actor(int(inventory_list.get_item_metadata(row))))
	inventory_list.item_activated.connect(func(row):begin_placement(int(inventory_list.get_item_metadata(row))))
	var bar := inventory_list.get_v_scroll_bar()
	bar.value_changed.connect(func(value):
		if inventory_embedded and inventory_has_more and value > 0 and value >= bar.max_value-bar.page-40:load_native_inventory(inventory_next,true))
	refresh_inventory()
	load_native_inventory()

func preview_inventory_actor(id: int) -> void:
	if not preload("res://scripts/ui_lifecycle.gd").current(inventory_preview):return
	for child in inventory_preview.get_children():inventory_preview.remove_child(child);child.queue_free()
	var item: Dictionary = (pets if selected_kind == "pet" else bots).get(id,{})
	inventory_label.text = str(item.get("name",""))
	inventory_place.disabled = not item.get("placeable",false)
	var figure := str(item.get("figure",item.get("look","")))
	if figure.is_empty():return
	if selected_kind == "pet":
		var actor = preload("res://scripts/pet.gd").new()
		actor.configure(game.bank,{})
		actor.direction = 2
		actor.position = Vector2(92,105)
		actor.scale = Vector2.ONE*1.4
		inventory_preview.add_child(actor);actor.set_process(false)
		actor.set_figure(figure)
	else:
		var art: TextureRect = game.equipment.thumbnail(figure,inventory_preview,Vector2i(122,122),false,1.25)
		art.position = Vector2(31,1)

func load_native_inventory(after := 0, append := false) -> Dictionary:
	if inventory_loading or not game.native_room.enabled: return {"cancelled":true}
	inventory_loading = true; inventory_generation += 1; var token := inventory_generation
	var kind := selected_kind; var target := inventory_list
	var result: Dictionary = await game.cms.native.request("rooms.pets.inventory" if kind == "pet" else "rooms.bots.inventory",{"after":after})
	if token != inventory_generation or not game.native_room.enabled or kind != selected_kind: return {"cancelled":true}
	inventory_loading = false
	if result.has("error"):
		game.status.text = "No se pudo cargar el inventario."; return result
	var items: Dictionary = pets if kind == "pet" else bots
	if not append: items.clear()
	for item in result.get("items",[]): items[int(item.id)] = item
	inventory_next = int(result.get("next",0))
	inventory_has_more = bool(result.get("more",false))
	if is_instance_valid(target) and inventory_list == target:
		refresh_inventory()
		if not inventory_embedded and is_instance_valid(inventory_more): inventory_more.disabled = not inventory_has_more
	return result

func refresh_inventory() -> void:
	if not is_instance_valid(inventory_list): return
	if is_instance_valid(inventory_place) and game.native_room.enabled: inventory_place.disabled = true
	var bar := inventory_list.get_v_scroll_bar()
	var position := bar.value
	inventory_list.clear()
	for item in (pets if selected_kind == "pet" else bots).values():
		var detail := ""
		if selected_kind == "pet": detail = " · Etapa %d / 7" % int(item.get("growth_stage",0)) if int(item.get("species",0)) == 16 else " · Nivel %d" % int(item.get("level",1))
		var icon: Texture2D = companion_icon(item) if inventory_embedded else null
		inventory_list.add_item(str(item.name) if inventory_embedded else str(item.name)+detail,icon)
		inventory_list.set_item_metadata(inventory_list.item_count-1,int(item.id))
		inventory_list.set_item_tooltip(inventory_list.item_count-1,str(item.name)+detail)
	bar.set_deferred("value",position)

func companion_icon(item: Dictionary) -> Texture2D:
	if selected_kind == "bot":return game.equipment.glyph("appearance")
	if inventory_pet_types.is_empty():inventory_pet_types = Assets.json_file("res://data/pet_types.json")
	var species := int(item.get("species",-1))
	if species < 0 or species >= inventory_pet_types.size():return null
	var library := str(inventory_pet_types[species])
	var sprite: Dictionary = game.bank.sprite("pet",library,"%s_64_a_2_0" % library)
	return sprite.get("texture",null)

func begin_placement(id: int) -> void:
	if game.native_room.enabled:
		if not game.native_room.active: return
		if selected_kind == "pet" and (not game.native_room.pet_transfers or not pets.get(id,{}).get("placeable",false)): return
		if selected_kind == "bot" and (not game.native_room.bot_transfers or not bots.get(id,{}).get("placeable",false)): return
	game.services.placement = {"type":"P" if selected_kind == "pet" else "B","id":id,"rotation":0}
	if is_instance_valid(inventory_list):inventory_list.get_window().hide()
	game.status.text = "Elige una casilla para colocar · Esc cancela"

func receive(topic: String, payload: Dictionary) -> void:
	if topic == "companions.bot_inventory" and game.native_room.enabled and int(payload.get("userId",0)) == game.self_id:
		bot_inventory_event(payload);return
	if topic == "companions.respect_refilled" and game.native_room.enabled and int(payload.get("userId",0)) == game.self_id:
		for info in pet_details.values():
			if info.get("respect_unlimited",false):continue
			info.respect_remaining = int(payload.petRemaining);info.can_respect = info.get("respect_supported",false) and int(payload.petRemaining) > 0
		if current_pet > 0 and pet_details.has(current_pet):show_pet(pet_details[current_pet])
		return
	if topic == "companions.award" and game.native_room.enabled and int(payload.get("userId",0)) == game.self_id:
		awarded[str(payload.name)] = payload.duplicate(true)
		if payload.get("unlocked",false):
			if game.services.room_texts.is_empty(): game.services.room_texts = Assets.json_file(game.bank.root.path_join("gamedata/ExternalTexts.json"))
			game.services.notify("Logro obtenido: "+str(game.services.room_texts.get("badge_name_"+str(payload.badge),"Cuidado de mascotas")))
		return
	if topic != "companions.inventory" or not game.native_room.enabled or int(payload.get("userId",0)) != game.self_id: return
	if selected_kind == "pet": inventory_generation += 1; inventory_loading = false
	var item: Dictionary = payload.get("pet",{}); var id := int(item.get("id",0))
	if id <= 0: return
	if payload.get("removed",false): pets.erase(id)
	else:
		item = item.duplicate(true); item.placeable = item.get("placeable",false) and game.native_room.pet_transfers and game.native_room.active
		pets[id] = item
	refresh_inventory()

func respect(id: int) -> Dictionary:
	if respect_pending or not game.native_room.active or not pet_details.get(id,{}).get("can_respect",false): return {"cancelled":true}
	var token: int = game.native_room.generation
	respect_pending = true
	var operation := begin_pending("respect_pending")
	respect_pet_id = id
	if current_pet == id: show_pet(pet_details[id])
	var result: Dictionary = await game.cms.native.request("rooms.pets.respect",{"petId":id})
	if not finish_pending("respect_pending",operation,result.get("pending",false) and token == game.native_room.generation and game.native_room.active):return {"cancelled":true}
	if token != game.native_room.generation or not game.native_room.active: return {"cancelled":true}
	if not result.get("pending",false):
		respect_pending = false; respect_pet_id = 0
		if result.get("error") == "pet_respect_exhausted":
			for info in pet_details.values():
				if not info.get("respect_unlimited",false): info.can_respect = false; info.respect_remaining = 0
		if result.has("error"): game.status.text = "No se pudo acariciar a la mascota."
		if current_pet > 0 and pet_details.has(current_pet): show_pet(pet_details[current_pet])
	return result

func care_event(topic: String, payload: Dictionary) -> void:
	if topic == "rooms.pet_care":
		var id := int(payload.petId)
		if pet_details.has(id):
			pet_details[id].merge(payload.stats,true)
			var info: Dictionary = pet_details[id]
			if int(info.get("species",0)) == 15:
				info.physical_saddle = bool(payload.stats.get("physical_saddle",payload.stats.get("saddle",info.get("physical_saddle",info.get("saddle",false)))))
				var rider := int(info.get("rider_id",0));var owned: bool = int(info.owner_id) == game.self_id
				info.rider = rider == game.self_id
				info.saddle = info.physical_saddle and (rider == 0 or owned)
				info.can_ride = info.get("riding_supported",false) and (rider == game.self_id or (info.physical_saddle and rider == 0 and (owned or int(info.get("public_riding",0)) == 1)))
				info.can_remove_saddle = info.get("horse_item_supported",false) and info.physical_saddle and owned
			if int(info.get("species",0)) == 16:
				info.can_breed = info.get("breeding_supported",false) and info.get("breedable",false) and int(info.level) == 7 and not info.get("dead",false) and (int(info.owner_id) == game.self_id or info.get("public_breeding",false))
				info.can_compost = info.get("compost_supported",false) and info.get("dead",false) and int(info.owner_id) == game.self_id
		if payload.get("levelUp",false): training.erase(id)
	elif topic == "rooms.pet_respect_balance":
		respect_pending = false; respect_pet_id = 0
		for info in pet_details.values():
			if info.get("respect_unlimited",false): continue
			info.respect_remaining = int(payload.remaining); info.can_respect = info.get("respect_supported",false) and int(payload.remaining) > 0
	elif topic == "rooms.pet_care_failed":
		respect_pending = false; respect_pet_id = 0; game.status.text = "No se pudo acariciar a la mascota."
		if payload.get("error") == "pet_respect_exhausted":
			for info in pet_details.values():
				if not info.get("respect_unlimited",false): info.respect_remaining = 0; info.can_respect = false
	if current_pet > 0 and pet_details.has(current_pet): show_pet(pet_details[current_pet])

func transfer(method: String, id: int, at := Vector2i.ZERO) -> Dictionary:
	var token: int = game.native_room.generation
	if not game.native_room.active: return {"error":"room_session_required"}
	var params := {"petId":id}
	if method == "place": params.x = at.x; params.y = at.y
	var result: Dictionary = await game.cms.native.request("rooms.pets."+method,params)
	if token != game.native_room.generation or not game.native_room.active: return {"cancelled":true}
	if result.has("error"): game.status.text = {"pet_room_permission_required":"Esta sala no permite colocar mascotas.","pet_room_full":"La sala ya tiene el máximo de mascotas.","pet_inventory_full":"El inventario de mascotas está lleno.","pet_tile_invalid":"Elige una casilla donde se pueda colocar la mascota.","pet_owner_required":"No puedes recoger esta mascota.","pet_managed_by_mount":"Baja del caballo antes de colocarlo."}.get(str(result.error),"No se pudo mover la mascota.")
	return result

func begin_pet_item(id: int, species := 16) -> Dictionary:
	if not game.native_room.active or pet_item_pending or breed_pending: return {"cancelled":true}
	breed_parent = 0
	pet_item_species = species
	pet_item_target = 0 if pet_item_target == id else id
	game.status.text = pet_item_prompt() if pet_item_target > 0 else "Selección cancelada."
	return {"backend":"godot","selectPet":pet_item_target > 0}

func show_pet_package(result: Dictionary) -> void:
	if not game.native_room.active or package_pending: return
	package_generation += 1
	var token := package_generation; var room_token: int = game.native_room.generation
	var content = game.services.window("pet_package","Nombre de la mascota",Vector2i(400,220))
	var target = game.services.windows.pet_package
	if not PackageJournal.load_request(int(game.self_id)).is_empty():
		game.services.note(content,"Comprueba el paquete anterior antes de abrir otro.")
		game.services.button(content,"Comprobar paquete pendiente",func():recover_pet_package())
		target.close_requested.connect(func():package_generation += 1)
		return
	game.services.note(content,"Elige un nombre con letras y números (máximo 15).")
	var name_field = game.services.input(content,"Nombre"); name_field.max_length = 15
	var submit = game.services.button(content,"Abrir paquete",func():name_pet_package(int(result.itemId),name_field.text,token,room_token,target))
	target.set_meta("package_submit",submit)
	submit.disabled = not result.get("canName",false)
	name_field.text_submitted.connect(func(_text):
		if not submit.disabled: submit.pressed.emit())
	target.close_requested.connect(func():package_generation += 1)

func name_pet_package(item: int, pet_name: String, token: int, room_token: int, target) -> Dictionary:
	if package_pending or not game.native_room.active or token != package_generation or room_token != game.native_room.generation: return {"cancelled":true}
	var uid := int(game.self_id);var request := PackageJournal.remember(uid,item,pet_name)
	if request.has("error"):
		if request.error=="pet_package_recovery_required":return await recover_pet_package()
		game.status.text = "No se pudo guardar la solicitud del paquete."
		return request
	package_pending = true
	var operation := begin_pending("package_pending")
	var submit = target.get_meta("package_submit") if is_instance_valid(target) else null
	if is_instance_valid(submit): submit.disabled = true
	var result: Dictionary = await game.cms.native.request("rooms.pets.package_name",request.duplicate(true))
	if result.get("consumed",false) or str(result.get("error","")) in ["invalid_pet_package_name","pet_package_owner_required","pet_package_breeds_missing","pet_birth_item_required"]:
		PackageJournal.clear(uid,str(request.request))
	if not finish_pending("package_pending",operation):return {"cancelled":true}
	if token == package_generation and preload("res://scripts/ui_lifecycle.gd").current(submit):submit.disabled = false
	if room_token != game.native_room.generation or not game.native_room.active: return {"cancelled":true}
	package_pending = false
	if token != package_generation: return {"cancelled":true}
	if is_instance_valid(submit): submit.disabled = false
	if result.has("error"):
		if result.error=="invalid_pet_package_name":game.status.text = "Usa hasta 15 letras o números para el nombre."
		elif not PackageJournal.load_request(uid).is_empty():
			game.status.text = "Falta confirmar la apertura del paquete."
			if is_instance_valid(submit):submit.text = "Comprobar paquete pendiente"
		else:game.status.text = "No se pudo abrir ese paquete."
	else:
		game.status.text = "La mascota ha salido del paquete."
		if is_instance_valid(target): target.queue_free()
	return result

func recover_pet_package() -> Dictionary:
	if package_pending:return {"error":"pet_package_recovery_busy"}
	var uid := int(game.self_id);var request := PackageJournal.load_request(uid)
	if request.is_empty() or request.has("error"):
		game.status.text = "No hay un paquete pendiente." if request.is_empty() else "No se pudo leer la solicitud del paquete."
		return request
	package_pending = true
	var operation := begin_pending("package_pending")
	var result: Dictionary = await game.cms.native.request("rooms.pets.package_receipt",request.duplicate(true))
	if not result.has("error"):PackageJournal.clear(uid,str(request.request))
	if not finish_pending("package_pending",operation) or uid!=int(game.self_id):return {"cancelled":true}
	if result.has("error"):
		game.status.text = "No se pudo confirmar la apertura todavía."
	else:
		game.status.text = "Se confirmó la apertura del paquete." if result.get("consumed",false) else "El paquete pendiente sigue sin abrirse."
		if is_instance_valid(game.services.windows.get("pet_package")):game.services.windows.pet_package.queue_free()
	return result

func pet_item_prompt() -> String:
	return "Selecciona un caballo de la sala." if pet_item_species == 15 else "Selecciona una planta de la sala."

func use_pet_item(id: int) -> Dictionary:
	if pet_item_target <= 0 or pet_item_pending or not game.native_room.active: return {"cancelled":true}
	var item := pet_item_target; var token: int = game.native_room.generation
	var target_name := "caballo" if pet_item_species == 15 else "planta"
	pet_item_target = 0; pet_item_pending = true
	var operation := begin_pending("pet_item_pending")
	var result: Dictionary = await game.cms.native.request("rooms.pets.use_item",{"itemId":item,"petId":id})
	if not finish_pending("pet_item_pending",operation):return {"cancelled":true}
	if token != game.native_room.generation or not game.native_room.active: return {"cancelled":true}
	pet_item_pending = false
	game.status.text = "No se pudo usar ese objeto." if result.has("error") else ("Objeto aplicado al caballo." if target_name == "caballo" else "Objeto aplicado a la planta.") if result.get("consumed",false) else "Ese objeto no se puede aplicar al estado actual de la mascota."
	return result

func remove_saddle(id: int) -> Dictionary:
	if not game.native_room.active or saddle_pending: return {"cancelled":true}
	var token: int = game.native_room.generation
	saddle_pending = true
	var operation := begin_pending("saddle_pending")
	if current_pet == id and pet_details.has(id): show_pet(pet_details[id])
	var result: Dictionary = await game.cms.native.request("rooms.pets.remove_saddle",{"petId":id})
	if not finish_pending("saddle_pending",operation):return {"cancelled":true}
	if token != game.native_room.generation or not game.native_room.active: return {"cancelled":true}
	saddle_pending = false
	game.status.text = "No se pudo quitar la silla." if result.has("error") else "Silla devuelta al inventario." if result.get("changed",false) else "El caballo ya no tiene silla."
	if current_pet > 0 and pet_details.has(current_pet): show_pet(pet_details[current_pet])
	return result

func ride_pet(id: int) -> Dictionary:
	if not game.native_room.active or riding_pending:return {"cancelled":true}
	var token: int = game.native_room.generation
	riding_pending = true;riding_pet_id = id
	var operation := begin_pending("riding_pending")
	if current_pet > 0 and pet_details.has(current_pet):show_pet(pet_details[current_pet])
	var result: Dictionary = await game.cms.native.request("rooms.pets.ride",{"petId":id})
	if not finish_pending("riding_pending",operation,result.get("pending",false) and token == game.native_room.generation and game.native_room.active):return {"cancelled":true}
	if token != game.native_room.generation or not game.native_room.active:return {"cancelled":true}
	if not result.get("pending",false):
		riding_pending = false;riding_pet_id = 0
		if current_pet > 0 and pet_details.has(current_pet):show_pet(pet_details[current_pet])
	if result.has("error"):game.status.text = "No se pudo montar ese caballo."
	return result

func ride_result(payload: Dictionary) -> void:
	if riding_pet_id != int(payload.petId):return
	riding_pending = false;riding_pet_id = 0
	game.status.text = "Montado en el caballo." if payload.get("mounted",false) else "Se canceló la aproximación al caballo." if payload.get("cancelled",false) else "Has bajado del caballo."
	if current_pet > 0 and pet_details.has(current_pet):show_pet(pet_details[current_pet])

func toggle_public_riding(id: int) -> Dictionary:
	if not game.native_room.active or public_riding_pending:return {"cancelled":true}
	var token: int = game.native_room.generation
	public_riding_pending = true
	var operation := begin_pending("public_riding_pending")
	if current_pet > 0 and pet_details.has(current_pet):show_pet(pet_details[current_pet])
	var result: Dictionary = await game.cms.native.request("rooms.pets.riding_public",{"petId":id})
	if not finish_pending("public_riding_pending",operation):return {"cancelled":true}
	if token != game.native_room.generation or not game.native_room.active:return {"cancelled":true}
	public_riding_pending = false
	if result.has("error"):game.status.text = "No se pudo cambiar el permiso para montar."
	if current_pet > 0 and pet_details.has(current_pet):show_pet(pet_details[current_pet])
	return result

func retire_pet(id: int) -> void:
	pet_details.erase(id); training.erase(id)
	if breed_parent == id: breed_parent = 0
	if respect_pet_id == id: respect_pending = false; respect_pet_id = 0
	if current_pet != id: return
	current_pet = 0; inspection_generation += 1
	for key in ["pet","pet_training"]:
		if is_instance_valid(game.services.windows.get(key)): game.services.windows[key].queue_free()

func compost_pet(id: int) -> Dictionary:
	if not game.native_room.active or compost_pending: return {"cancelled":true}
	var token: int = game.native_room.generation
	compost_pending = true
	var operation := begin_pending("compost_pending")
	if current_pet == id and pet_details.has(id): show_pet(pet_details[id])
	var result: Dictionary = await game.cms.native.request("rooms.pets.compost",{"petId":id})
	if not finish_pending("compost_pending",operation):return {"cancelled":true}
	if token != game.native_room.generation or not game.native_room.active: return {"cancelled":true}
	compost_pending = false
	if result.has("error"):
		game.status.text = "No se pudo convertir la planta en compost."
	else:
		retire_pet(id); game.status.text = "Planta convertida en compost." if result.get("compostCreated",false) else "Planta retirada."
	if current_pet > 0 and pet_details.has(current_pet): show_pet(pet_details[current_pet])
	return result

func begin_breeding(id: int) -> void:
	if not game.native_room.active or breed_pending or pet_item_pending: return
	pet_item_target = 0; breed_parent = 0 if breed_parent == id else id
	game.status.text = "Selecciona otra planta de la sala." if breed_parent > 0 else "Selección cancelada."

func breed_with(id: int) -> Dictionary:
	if breed_parent <= 0 or breed_pending or not game.native_room.active: return {"cancelled":true}
	if breed_parent == id: game.status.text = "Selecciona una planta distinta."; return {"cancelled":true}
	var parent := breed_parent; var token: int = game.native_room.generation
	breed_parent = 0; breed_pending = true
	var operation := begin_pending("breed_pending")
	var result: Dictionary = await game.cms.native.request("rooms.pets.breed",{"petId":parent,"partnerId":id})
	if not finish_pending("breed_pending",operation):return {"cancelled":true}
	if token != game.native_room.generation or not game.native_room.active: return {"cancelled":true}
	breed_pending = false
	game.status.text = "No se pudo completar la reproducción." if result.has("error") else "Reproducción completada." if result.get("changed",false) else "Esas plantas no pueden reproducirse ahora."
	return result

func show_native_inhabitant(actor) -> void:
	var details: Dictionary = actor.get_meta("unit",{})
	if breed_parent > 0 and int(actor.unit_type) == 2:
		if int(details.get("species",0)) != 16: game.status.text = "Selecciona otra planta de la sala."; return
		breed_with(int(actor.user_id)); return
	if pet_item_target > 0 and int(actor.unit_type) == 2:
		if int(details.get("species",0)) != pet_item_species: game.status.text = pet_item_prompt(); return
		use_pet_item(int(actor.user_id)); return
	if bool(details.get("riding",false)) and details.has("riderId"):
		var rider = game.units.get(int(details.riderId))
		if is_instance_valid(rider):
			if rider.is_local:
				if str(details.get("mountKind","")) == "ordinary":ride_pet(int(actor.user_id))
				else:game.services.toggle_mount()
			else: game.services.show_player(rider)
		return
	if actor.unit_type == 2:
		show_native_pet(actor.user_id); return
	if details.get("botManaged",false): show_native_bot(int(details.get("entityId",actor.user_id))); return
	var content = game.services.window("inhabitant",actor.actor_name,Vector2i(400,320))
	game.services.note(content,"Mascota del mundo" if actor.unit_type == 2 else "Bot · "+str(details.get("motto","")))
	game.services.note(content,"Dueño: "+str(details.get("owner_name","")))
	# Bot editing still requires its separate native mutation authority.

func bot_inventory_event(data: Dictionary) -> void:
	var item: Dictionary = data.get("bot",{}); var id := int(item.get("id",0))
	if id <= 0: return
	if data.get("removed",false): bots.erase(id)
	else:
		item = item.duplicate(true); item.placeable = item.get("placeable",false) and game.native_room.bot_transfers and game.native_room.active; bots[id] = item
	if selected_kind == "bot":
		inventory_generation += 1; inventory_loading = false; refresh_inventory()

func transfer_bot(operation: String, id: int, at := Vector2i.ZERO) -> Dictionary:
	var token: int = game.native_room.generation
	if not game.native_room.active: return {"error":"room_session_required"}
	var result: Dictionary = await game.cms.native.request("rooms.bots."+operation,{"botId":id,"x":at.x,"y":at.y})
	if token != game.native_room.generation or not game.native_room.active: return {"cancelled":true}
	if result.has("error"): game.status.text = "No se pudo mover el bot. Comprueba permisos y espacio disponible."
	elif operation == "pickup" and current_bot == id:
		current_bot = 0; bot_inspection_generation += 1; bot_setting_generation += 1
		for key in ["bot","bot_setting"]:
			if is_instance_valid(game.services.windows.get(key)): game.services.windows[key].queue_free()
	return result

func show_native_bot(id: int) -> Dictionary:
	var token: int = game.native_room.generation
	bot_inspection_generation += 1; bot_setting_generation += 1; var inspection := bot_inspection_generation; current_bot = id
	var loading = game.services.window("bot","Bot",Vector2i(400,420)); game.services.note(loading,"Cargando…")
	game.services.windows.bot.close_requested.connect(func():
		if current_bot == id: current_bot = 0; bot_inspection_generation += 1; bot_setting_generation += 1)
	var result: Dictionary = await game.cms.native.request("rooms.bots.info",{"botId":id})
	if token != game.native_room.generation or inspection != bot_inspection_generation or current_bot != id or not game.native_room.active: return {"cancelled":true}
	if result.has("error"): game.status.text = "No se pudo consultar el bot."; return result
	var info: Dictionary = result.bot
	render_native_bot(info)
	return result

func render_native_bot(info: Dictionary) -> void:
	var id := int(info.id)
	var content = game.services.window("bot",str(info.name),Vector2i(400,420))
	game.services.windows.bot.close_requested.connect(func():
		if current_bot == id:
			current_bot = 0; bot_inspection_generation += 1; bot_setting_generation += 1
			if is_instance_valid(game.services.windows.get("bot_setting")): game.services.windows.bot_setting.queue_free())
	game.services.note(content,str(info.motto)); game.services.note(content,"Dueño: "+str(info.owner_name))
	if info.get("can_edit",false):
		for entry in [["Cambiar nombre",5],["Cambiar misión",9],["Configurar conversación",2]]:
			game.services.button(content,entry[0],func():load_native_bot_setting(id,int(entry[1])))
		for entry in [["Usar mi apariencia",1],["Caminar / quedarse quieto",3],["Bailar / parar",4]]:
			game.services.button(content,entry[0],func():save_native_bot_setting(id,int(entry[1]),""))
	if info.get("can_pickup",false): game.services.button(content,"Recoger",func():transfer_bot("pickup",id))

func load_native_bot_setting(id: int, skill: int) -> Dictionary:
	var token: int = game.native_room.generation
	var inspection := bot_inspection_generation
	bot_setting_generation += 1; var setting_token := bot_setting_generation
	var result: Dictionary = await game.cms.native.request("rooms.bots.settings",{"botId":id})
	if token != game.native_room.generation or inspection != bot_inspection_generation or setting_token != bot_setting_generation or current_bot != id or not game.native_room.active: return {"cancelled":true}
	if result.has("error"): game.status.text = "No se pudo consultar la configuración del bot."; return result
	var value: String = str(result.bot.name) if skill == 5 else str(result.bot.motto)
	if skill == 2: value = str(result.settings.chat)+";#;"+str(result.settings.auto).to_lower()+";#;"+str(int(result.settings.delay))+";#;"+str(result.settings.random).to_lower()
	show_bot_setting(id,skill,value)
	game.services.windows.bot_setting.close_requested.connect(func():bot_setting_generation += 1)
	return result

func save_native_bot_setting(id: int, skill: int, value: String) -> Dictionary:
	var token: int = game.native_room.generation
	var inspection := bot_inspection_generation
	var setting_token := bot_setting_generation
	var result: Dictionary = await game.cms.native.request("rooms.bots.save",{"botId":id,"setting":skill,"value":value})
	if token != game.native_room.generation or inspection != bot_inspection_generation or setting_token != bot_setting_generation or current_bot != id or not game.native_room.active: return {"cancelled":true}
	if result.has("error"): game.status.text = "No se pudo guardar la configuración del bot."; return result
	bot_setting_generation += 1
	if is_instance_valid(game.services.windows.get("bot_setting")): game.services.windows.bot_setting.queue_free()
	render_native_bot(result.bot)
	return result

func show_native_pet(id: int) -> Dictionary:
	inspection_generation += 1; var token := inspection_generation; var room_token: int = game.native_room.generation
	current_pet = id
	var content = game.services.window("pet","Mascota",Vector2i(440,430))
	game.services.note(content,"Cargando…")
	game.services.windows.pet.close_requested.connect(func():current_pet = 0; inspection_generation += 1)
	var result: Dictionary = await game.cms.native.request("rooms.pets.info",{"petId":id})
	if token != inspection_generation or room_token != game.native_room.generation or not game.native_room.enabled or current_pet != id: return {"cancelled":true}
	if result.has("error"):
		game.services.note(content,"No se pudo consultar esta mascota."); return result
	pet_details[id] = result; show_pet(result); return result

func load_native_training(id: int) -> Dictionary:
	var token := inspection_generation; var room_token: int = game.native_room.generation
	var result: Dictionary = await game.cms.native.request("rooms.pets.training",{"petId":id})
	if token != inspection_generation or room_token != game.native_room.generation or not game.native_room.enabled or current_pet != id: return {"cancelled":true}
	if result.has("error"): game.status.text = "No se pudieron consultar las órdenes."; return result
	# JSON transports decode numbers as floats; ID membership checks use ints.
	for key in ["all","enabled","supported_commands"]:
		if result.has(key): result[key] = result[key].map(func(value):return int(value))
	training[id] = result; show_training(id); return result

func show_context(actor) -> bool:
	if actor.unit_type == 2:
		current_pet = actor.user_id
		game.net.send(2934,[actor.user_id]); return true
	if actor.unit_type in [3,4]:
		var id: int = actor.user_id
		var content = game.services.window("bot",actor.actor_name,Vector2i(400,420))
		var details: Dictionary = actor.get_meta("unit",{})
		game.services.note(content,"Bot · "+str(details.get("motto","")))
		if int(details.get("owner_id",0)) == game.self_id:
			for entry in [["Cambiar nombre",5],["Cambiar misión",9],["Configurar conversación",2]]:
				game.services.button(content,entry[0],func():game.net.send(1986,[id,entry[1]]))
			for entry in [["Usar mi apariencia",1],["Caminar / quedarse quieto",3],["Bailar / parar",4],["Servir bebida",6]]:
				game.services.button(content,entry[0],func():game.net.send(2624,[id,entry[1],""]))
			game.services.button(content,"Recoger",func():game.net.send(3323,[id]); game.services.windows.bot.queue_free())
		return true
	return false

func show_pet(info: Dictionary) -> void:
	var content = game.services.window("pet",info.name,Vector2i(440,430))
	game.services.windows.pet.close_requested.connect(func():current_pet = 0; inspection_generation += 1)
	if int(info.get("species",0)) == 16:
		game.services.note(content,"Etapa %d / 7 · Rareza %d\nVida restante: %d s\n%s\nDueño: %s" % [info.level,int(info.get("rarity",0)),int(info.get("remaining_life",0)),"Planta muerta" if info.get("dead",false) else "Crecimiento restante: %d s" % int(info.get("remaining_growth",0)),info.owner_name])
	else:
		game.services.note(content,"Nivel %d / %d · Experiencia %d / %d\nEnergía %d / %d · Felicidad %d / %d\nRespeto %d · Dueño: %s" % [info.level,info.max_level,info.experience,info.next_level,info.energy,info.max_energy,info.happiness,info.max_happiness,info.respect,info.owner_name])
	if game.native_room.enabled:
		if info.get("can_ride",false):
			var ride = game.services.button(content,"Bajar del caballo" if info.get("rider",false) else "Montar caballo",func():ride_pet(int(info.id)))
			ride.disabled = riding_pending
		if info.get("can_change_public_riding",false):
			var access = game.services.button(content,"Solo puedo montar yo" if int(info.get("public_riding",0)) == 1 else "Permitir montar a otros",func():toggle_public_riding(int(info.id)))
			access.disabled = public_riding_pending
		if info.get("can_remove_saddle",false):
			var remove = game.services.button(content,"Quitar silla",func():remove_saddle(int(info.id)))
			remove.disabled = saddle_pending
		if info.get("can_breed",false): game.services.button(content,"Reproducir",func():begin_breeding(int(info.id)))
		if info.get("can_compost",false):
			var convert = game.services.button(content,"Convertir en compost",func():compost_pet(int(info.id)))
			convert.disabled = compost_pending
		if info.get("can_respect",false) and (int(info.get("species",0)) != 16 or not info.get("dead",false)):
			var scratch = game.services.button(content,"Acariciar",func():respect(int(info.id)))
			scratch.disabled = respect_pending
		game.services.button(content,"Ver órdenes",func():load_native_training(int(info.id)))
		if info.get("can_pickup",false):
			var target = game.services.windows.pet
			game.services.button(content,"Recoger",func():
				var result: Dictionary = await transfer("pickup",int(info.id))
				if not result.has("error") and not result.get("cancelled",false) and is_instance_valid(target):
					if game.services.windows.get("pet") == target: current_pet = 0; inspection_generation += 1
					target.queue_free())
		return
	game.services.button(content,"Acariciar",func():game.net.send(3202,[int(info.id)]))
	if int(info.owner_id) == game.self_id:
		game.services.button(content,"Entrenar",func():game.net.send(2161,[int(info.id)]))
		game.services.button(content,"Recoger",func():game.net.send(1581,[int(info.id)]); game.services.windows.pet.queue_free())
		if info.saddle:
			game.services.button(content,"Montar / bajar",func():game.net.send(1036,[int(info.id),not info.rider]))

func show_training(id: int) -> void:
	var content = game.services.window("pet_training","Entrenar mascota",Vector2i(420,480))
	var name: String = pet_details.get(id,{}).get("name",pets.get(id,{}).get("name",""))
	var list = game.services.list(content)
	for command in training[id].all:
		var caption: String = str(commands.get(str(command),"Orden %d" % command))
		if game.native_room.enabled and not commands.has(str(command)):
			for definition in training[id].get("commands",[]):
				if int(definition.command_id) == int(command): caption = str(definition.get("text",caption)); break
		list.add_item(caption)
		list.set_item_metadata(list.item_count-1,int(command))
		var unavailable: bool = not command in training[id].enabled
		if game.native_room.enabled: unavailable = unavailable or not training[id].get("can_command",false) or not command in training[id].get("supported_commands",[])
		list.set_item_disabled(list.item_count-1,unavailable)
	list.item_activated.connect(func(index):
		if game.native_room.enabled:
			if not list.is_item_disabled(index): send_native_command(id,int(list.get_item_metadata(index)))
			return
		var command: String = str(commands.get(str(list.get_item_metadata(index)),""))
		if not command.is_empty(): game.net.send(1314,[name+" "+command,0]))

func send_native_command(id: int, command_id: int) -> Dictionary:
	if command_pending or not game.native_room.active or not training.has(id) or not pet_details.has(id): return {"cancelled":true}
	var panel: Dictionary = training[id]
	if not panel.get("can_command",false) or command_id not in panel.get("enabled",[]) or command_id not in panel.get("supported_commands",[]): return {"cancelled":true}
	var definitions: Array = panel.get("commands",[]).filter(func(definition):return int(definition.command_id) == command_id)
	if definitions.is_empty(): return {"cancelled":true}
	var token: int = game.native_room.generation; var inspection := inspection_generation
	command_pending = true
	var operation := begin_pending("command_pending")
	# Send the original SQL text through native chat. This preserves filtering,
	# mute/flood limits and the original all-pets-with-this-name semantics.
	var result: Dictionary = await game.cms.native.request("chat.send",{"message":str(pet_details[id].name)+" "+str(definitions[0].text),"kind":"talk"})
	if not finish_pending("command_pending",operation):return {"cancelled":true}
	if token != game.native_room.generation: return {"cancelled":true}
	command_pending = false
	if inspection != inspection_generation: return {"cancelled":true}
	if result.has("error"): game.status.text = "No se confirmó la orden. Actualiza la mascota antes de repetirla."
	return result

func show_bot_setting(id: int, skill: int, data: String) -> void:
	var content = game.services.window("bot_setting",{5:"Nombre del bot",9:"Misión del bot",2:"Conversación del bot"}.get(skill,"Configurar bot"),Vector2i(500,420))
	if skill == 2:
		var parts := data.split(";#;" if ";#;" in data else ";")
		var text := TextEdit.new(); text.text = str(parts[0]).replace("\r","\n"); text.size_flags_vertical = Control.SIZE_EXPAND_FILL; content.add_child(text)
		var auto := CheckBox.new(); auto.text = "Hablar automáticamente"; auto.button_pressed = parts.size() > 1 and parts[1].to_lower() in ["true","1"]; content.add_child(auto)
		var random := CheckBox.new(); random.text = "Mezclar frases"; random.button_pressed = parts.size() > 3 and parts[3].to_lower() in ["true","1"]; content.add_child(random)
		var delay := SpinBox.new(); delay.min_value = 1; delay.max_value = 120; delay.value = float(parts[2]) if parts.size() > 2 else 5; content.add_child(delay)
		game.services.button(content,"Guardar",func():
			var value: String = text.text.replace(";#;"," ").replace("\n","\r")+";#;"+str(auto.button_pressed).to_lower()+";#;"+str(int(delay.value))+";#;"+str(random.button_pressed).to_lower()
			if game.native_room.enabled: save_native_bot_setting(id,skill,value); return
			game.net.send(2624,[id,skill,value]); game.services.windows.bot_setting.queue_free())
	else:
		var field = game.services.input(content,"Nombre" if skill == 5 else "Misión",data)
		field.max_length = 25 if skill == 5 else 100
		game.services.button(content,"Guardar",func():
			if game.native_room.enabled: save_native_bot_setting(id,skill,field.text); return
			game.net.send(2624,[id,skill,field.text]); game.services.windows.bot_setting.queue_free())
