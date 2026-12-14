extends Node
## Native room transport and rendering, independent of the Nitro/WebSocket path.
var game
var backend
var active := false
var enabled := false
var room_id := 0
var revision := 0
var generation := 0
var inventory_generation := 0
var inventory_next := 0
var inventory_has_more := false
var inventory_page_loading := false
var editor_generation := 0
var special_owner := 0
var special_requests: Dictionary = {}
var pickup_mode := false
var room_tag_active := false
var pet_transfers := false
var horse_items := false
var bot_transfers := false
var loss_session := -1
const WALK_DIRECTIONS := [Vector2i(0,-1),Vector2i(1,-1),Vector2i(1,0),Vector2i(1,1),Vector2i(0,1),Vector2i(-1,1),Vector2i(-1,0),Vector2i(-1,-1)]
var walk_sequence := 0
var walk_obstacles: Dictionary = {}
var walk_footprints: Dictionary = {}

func _ready() -> void:
	backend.event_received.connect(receive)

func reset() -> void:
	clear_walk_obstacles()
	loss_session = -1
	special_owner = 0;special_requests.clear()
	pickup_mode = false
	room_tag_active = false
	editor_generation += 1
	generation += 1; inventory_generation += 1;inventory_has_more = false;inventory_page_loading = false;inventory_next = 0; active = false; enabled = false; room_id = 0; revision = 0
	pet_transfers = false
	horse_items = false
	bot_transfers = false
	if game.football_windows != null:game.football_windows.reset()
	game.native_social.reset()
	game.native_chat.reset()
	game.native_economy.reset()
	game.native_trade.reset()
	game.services.inventory.clear()
	if is_instance_valid(game.services.windows.get("inventory")): game.services.windows.inventory.queue_free()

func _process(_delta: float) -> void:
	if enabled and not backend.online:
		if not game.cms.native_login_url.is_empty():
			if loss_session != int(game.cms.generation):
				loss_session = int(game.cms.generation)
				finish_disconnect(loss_session)
			return
		reset(); game.offline = true; game.clear_room()
		game.status.text = "Se perdió la conexión con la sala nativa."

func finish_disconnect(session: int) -> void:
	# Let requests with a reply already read from the socket settle first.
	await get_tree().process_frame
	if session != int(game.cms.generation) or not enabled:return
	if backend.online:
		loss_session = -1
		return
	return_to_login("Se perdió la conexión. Inicia sesión de nuevo para recuperar tu estado.")

func return_to_login(message: String) -> void:
	game.cms.invalidate()
	game.clear_room()
	game.status.text = message
	game.show_connect()
	game.login_feedback.text = message

func open(id: int, password := "") -> Dictionary:
	if game.net.online: return {"error":"Cierra la sesión del emulador antes de entrar a una sala nativa."}
	generation += 1; var token := generation
	var result: Dictionary = await backend.request("rooms.open",{"roomId":id,"password":password})
	if token != generation: return {"error":"La sesión cambió.","cancelled":true}
	if result.has("error"):
		if str(result.error) == "room_admission_pending":game.activity_windows.show_doorbell(id)
		else:game.status.text = str(result.error)
		return result
	apply_open(result)
	return result

func apply_open(result: Dictionary) -> void:
	if is_instance_valid(game.services.windows.get("rooms")): game.services.windows.rooms.hide()
	if is_instance_valid(game.services.windows.get("rooms_for_sale")):game.services.windows.rooms_for_sale.hide()
	pickup_mode = false
	room_tag_active = false
	active = true; enabled = true; room_id = int(result.roomId); revision = int(result.revision)
	pet_transfers = bool(result.get("petTransfers",false))
	horse_items = bool(result.get("horseItems",false)) and pet_transfers
	bot_transfers = bool(result.get("botTransfers",false))
	game.clear_room(); game.offline = false; game.self_id = int(result.selfId)
	game.native_chat.room_changed()
	game.native_trade.reset(true)
	game.current_room = room_id; game.connected_room = room_id
	game.room = {"id":room_id,"name":result.name,"items":result.furniture,"heightmap":result.heightmap}
	game.hud.layout()
	game.floor_layer.floor_id = str(result.floor); game.floor_layer.wall_id = str(result.wall)
	game.floor_layer.landscape_id = str(result.get("landscape","default"))
	for item in result.furniture:
		if str(item.get("interaction_type",""))=="dimmer":show_moodlight(str(item.extra_data));break
	game.floor_layer.hide_walls = bool(result.hideWalls); game.floor_layer.wall_height = 3.6+maxi(0,int(result.wallHeight))
	game.parse_heightmap(str(result.heightmap))
	clear_walk_obstacles()
	for item in result.furniture:
		game.pending_furniture[int(item.id)] = item
		track_walk_obstacle(item)
	for unit in result.units:
		game.spawn_unit(unit)
		game.units[int(unit.id)].posture = {"stand":"std","sit":"sit","lay":"lay"}.get(str(unit.posture),"std")
	game.title.text = str(result.name)+"   /   Servidor Godot"
	game.status.text = ""
	game.native_social.activate()
	game.native_economy.activate()
	game.native_trade.activate()
	if game.get("native_music")!=null:game.native_music.enter(room_id)

func create(params: Dictionary) -> Dictionary:
	var result: Dictionary = await backend.request("rooms.create",params)
	if result.has("error"): game.services.notify(message(str(result.error))); return result
	var opened: Dictionary = await open(int(result.roomId))
	return result if not opened.has("error") else opened

func edit(id: int) -> Dictionary:
	editor_generation += 1
	var token := editor_generation;var session: int = game.cms.generation
	var result: Dictionary = await backend.request("rooms.settings",{"roomId":id})
	if token != editor_generation or session != game.cms.generation:return {"cancelled":true}
	if result.has("error"): game.services.notify(message(str(result.error))); return result
	var meta: Dictionary = await backend.request("rooms.metadata")
	if token != editor_generation or session != game.cms.generation:return {"cancelled":true}
	if meta.has("error"): return meta
	game.services.categories = game.services.localize_categories(meta.categories)
	game.services.show_room_editor(result)
	return result

func save_options(options: Dictionary, password := "") -> Dictionary:
	var window = game.services.windows.get("room_settings");var session: int = game.cms.generation
	var result: Dictionary = await backend.request("rooms.save",{"roomId":int(options.id),"options":options,"password":password})
	if session != game.cms.generation:return {"cancelled":true}
	if result.has("error"): game.services.notify(message(str(result.error)))
	elif is_instance_valid(window) and game.services.windows.get("room_settings") == window:preload("res://scripts/ui_lifecycle.gd").retire(window)
	return result

func delete(id: int) -> Dictionary:
	var window = game.services.windows.get("room_settings");var session: int = game.cms.generation
	var result: Dictionary = await backend.request("rooms.delete",{"roomId":id})
	if session != game.cms.generation:return {"cancelled":true}
	if result.has("error"): game.services.notify(message(str(result.error)))
	elif is_instance_valid(window) and game.services.windows.get("room_settings") == window:preload("res://scripts/ui_lifecycle.gd").retire(window)
	return result

static func message(error: String) -> String:
	if error == "database_commit_uncertain": return "No se confirmó el guardado. Actualiza la lista de salas para comprobar el resultado antes de repetirlo."
	return {"room_owner_required":"Solo el propietario puede gestionar esta sala.","room_limit_reached":"Has alcanzado el máximo de salas de tu cuenta.","room_password_required":"Escribe una contraseña para cerrar la sala.","room_staff_tags_forbidden":"Una etiqueta está reservada para el equipo del hotel.","room_text_rejected":"Revisa el nombre, la descripción y las etiquetas.","home_room_cannot_be_deleted":"No puedes eliminar tu sala de inicio.","invalid_room_details":"Revisa los datos de la sala."}.get(error,"No se pudo completar la operación de la sala.")

func clear_walk_obstacles() -> void:
	walk_obstacles.clear()
	walk_footprints.clear()

func untrack_walk_obstacle(id: int) -> void:
	if not walk_footprints.has(id):return
	var area: Rect2i = walk_footprints[id]
	for y in range(area.position.y,area.end.y):
		for x in range(area.position.x,area.end.x):
			var at := Vector2i(x,y)
			if int(walk_obstacles[at]) == 1:walk_obstacles.erase(at)
			else:walk_obstacles[at] -= 1
	walk_footprints.erase(id)

func track_walk_obstacle(item: Dictionary) -> void:
	var id := int(item.id)
	if item.has("wall_position") or (str(item.get("allow_walk","0")) == "1" and float(item.get("stack_height",0)) <= .05 and float(item.get("z",0)) <= .05):
		untrack_walk_obstacle(id)
		return
	var size := Vector2i(maxi(1,int(item.get("width",1))),maxi(1,int(item.get("length",1))))
	if int(item.get("rot",0)) in [2,6]:size = Vector2i(size.y,size.x)
	var area := Rect2i(Vector2i(int(item.get("x",0)),int(item.get("y",0))),size)
	if walk_footprints.get(id) == area:return
	untrack_walk_obstacle(id)
	walk_footprints[id] = area
	for y in range(area.position.y,area.end.y):
		for x in range(area.position.x,area.end.x):
			var at := Vector2i(x,y)
			walk_obstacles[at] = int(walk_obstacles.get(at,0))+1

func preview_cell_open(at: Vector2i, height: float, occupied: Dictionary) -> bool:
	return game.heights.has(at) and absf(float(game.heights[at])-height) < .05 and not walk_obstacles.has(at) and not occupied.has(at)

func preview_walk(aim: Vector2i) -> void:
	var avatar = game.local_avatar
	if not is_instance_valid(avatar) or avatar.posture != "std" or avatar.walk_correction > 0 or avatar.walking or avatar.interpolation < 1.0:return
	var start: Vector3 = avatar.tile
	var at := Vector2i(roundi(start.x),roundi(start.y))
	if at == aim or not game.heights.has(at) or not game.heights.has(aim) or walk_obstacles.has(aim):return
	var height := float(game.heights[at])
	var occupied := {}
	for unit in game.units.values():
		var details: Dictionary = unit.get_meta("unit",{})
		if unit == avatar or (unit.unit_type == 2 and int(details.get("riderId",-1)) == game.self_id):continue
		var cell := Vector2i(roundi(unit.target.x),roundi(unit.target.y))
		if absi(cell.x-at.x) <= 1 and absi(cell.y-at.y) <= 1:occupied[cell] = true
	var best := at
	var facing := 0
	var distance := Vector2(at-aim).length()
	for index in range(WALK_DIRECTIONS.size()):
		var offset: Vector2i = WALK_DIRECTIONS[index]
		var next := at+offset
		if not preview_cell_open(next,height,occupied):continue
		if offset.x != 0 and offset.y != 0 and (not preview_cell_open(at+Vector2i(offset.x,0),height,occupied) or not preview_cell_open(at+Vector2i(0,offset.y),height,occupied)):continue
		var score := Vector2(next-aim).length()
		if score < distance: best = next; facing = index; distance = score
	if best != at:avatar.preview_walk(Vector3(best.x,best.y,start.z),facing)

func walk(at: Vector2i) -> Dictionary:
	var token := generation
	walk_sequence += 1
	var sequence := walk_sequence
	preview_walk(at)
	var result: Dictionary = await backend.request("rooms.walk",{"x":at.x,"y":at.y})
	if token == generation and sequence == walk_sequence and (result.has("error") or not result.get("accepted",false) or int(result.get("steps",0)) == 0):
		if is_instance_valid(game.local_avatar):game.local_avatar.cancel_walk_preview()
		if game.last_walk == at:game.last_walk = Vector2i(-999,-999)
	return result

func use_item(id: int, point: Variant = null) -> Dictionary:
	var wired_ticket: int = game.native_wired_windows.ticket() if game.get("native_wired_windows") != null else -1
	var operation_generation := generation
	if pickup_mode:
		var returned: Dictionary = await backend.request("rooms.use",{"itemId":id})
		if operation_generation!=generation:return {"cancelled":true}
		if returned.has("error"):game.status.text = "No se pudieron recoger esos muebles."
		return returned
	var furniture = game.objects.get(id)
	if is_instance_valid(furniture) and str(furniture.backend_interaction) == "fx_box":return game.effect_windows.confirm(id)
	if is_instance_valid(furniture):
		var item_name := str(furniture.get("backend_item_name")) if furniture.get("backend_item_name") != null else str(furniture.library)
		if item_name.to_lower().begins_with("horse_dye_") or item_name.to_lower().begins_with("horse_hairdye_") or item_name.to_lower().begins_with("horse_hairstyle_") or item_name.to_lower().begins_with("horse_saddle"):
			if horse_items: return game.companions.begin_pet_item(id,15)
			game.status.text = "Los objetos de caballo todavía no están disponibles en esta sala."
			return {"error":"horse_items_pending"}
	if is_instance_valid(furniture) and (str(furniture.library).to_lower() in ["mnstr_revival","mnstr_fert"] or str(furniture.library).begins_with("mnstr_rebreed")):
		return game.companions.begin_pet_item(id)
	if is_instance_valid(furniture) and str(furniture.data.get("logicType","")) == "furniture_dice":
		var action := "roll"
		if point is Vector2:
			var hit: Dictionary = furniture.hit_layer(point)
			action = preload("res://scripts/dice_interaction.gd").action(int(furniture.state),str(hit.get("tag",""))) if not hit.is_empty() else ""
		if action.is_empty(): return {"backend":"godot","unchanged":true}
		var dice: Dictionary = await backend.request("rooms.dice."+action,{"itemId":id})
		if operation_generation != generation: return {"cancelled":true}
		if dice.has("error"): game.status.text = "No se pudo usar ese dado."
		return dice
	var item_params := {"itemId":id}
	var special_key := ""
	if is_instance_valid(furniture) and str(furniture.backend_interaction) in ["puzzle_box","pyramid"]:
		special_key = special_request(id)
		if special_key.is_empty():return {"error":"No se pudo guardar la solicitud del mueble."}
		item_params.request = special_key
	if is_instance_valid(furniture) and str(furniture.backend_interaction).begins_with("football_counter_") and point is Vector2:
		var hit: Dictionary = furniture.hit_layer(point)
		var tag := str(hit.get("tag",""))
		if tag not in ["inc","dec","off"]:return {"backend":"godot","unchanged":true}
		item_params.state = {"inc":1,"dec":2,"off":0}[tag]
	var result: Dictionary = await backend.request("rooms.use",item_params)
	if operation_generation != generation: return {"cancelled":true}
	if not special_key.is_empty():finish_special_request(id,special_key,result)
	if result.has("error"): game.status.text = "No se pudo usar ese objeto."
	elif result.has("itemUse"):game.native_item_use.show(int(result.itemId),str(result.itemUse))
	elif result.get("musicEditor",false) and game.get("native_music")!=null:game.native_music.open(result)
	elif result.get("giftEditor",false):game.gifts.show(int(result.itemId))
	elif result.get("timer",false):show_timer(result)
	elif result.get("specialDetails",false):show_special_details(result)
	elif result.get("crafting",false):game.crafting_windows.show(int(result.altarId))
	elif result.get("package",false): game.companions.show_pet_package(result)
	elif result.get("groupFurniture",false):game.group_windows.show_group(int(result.get("group",{}).get("id",result.get("guildId",0))))
	elif result.get("wiredEditor",false):game.native_wired_windows.show(result,wired_ticket)
	elif result.get("footballGate",false):game.football_windows.show(result)
	return result

func special_path() -> String:return "user://native-special-items-%d.json" % special_owner
func special_request(id: int) -> String:
	if special_owner != int(game.self_id):
		special_owner = int(game.self_id);special_requests.clear()
		if FileAccess.file_exists(special_path()):
			var stored: Variant = JSON.parse_string(FileAccess.get_file_as_string(special_path()))
			if stored is Dictionary and int(stored.get("owner",0)) == special_owner and stored.get("requests") is Dictionary:
				for item in stored.requests:
					if str(item).is_valid_int() and int(item) > 0 and stored.requests[item] is String:
						var pattern := RegEx.new();pattern.compile("^[a-zA-Z0-9-]{16,80}$")
						if pattern.search(str(stored.requests[item])) != null:special_requests[str(item)] = str(stored.requests[item])
	var key := str(id)
	if not special_requests.has(key):special_requests[key] = "furni-"+Crypto.new().generate_random_bytes(16).hex_encode()
	var path := ProjectSettings.globalize_path(special_path());var temporary := path+".tmp-"+str(OS.get_process_id());var file := FileAccess.open(temporary,FileAccess.WRITE)
	if file == null:return ""
	file.store_string(JSON.stringify({"owner":special_owner,"requests":special_requests}));file.flush();var okay := file.get_error() == OK;file.close()
	if not okay or DirAccess.rename_absolute(temporary,path) != OK:return ""
	return str(special_requests[key])

func finish_special_request(id: int,key: String,result: Dictionary):
	if special_owner != int(game.self_id) or special_requests.get(str(id)) != key:return
	var error := str(result.get("error",""))
	if result.has("error") and error not in ["room_rights_required","furniture_not_found","special_furniture_required","invalid_operation_request","operation_request_conflict"]:return
	special_requests.erase(str(id))
	var file := FileAccess.open(special_path(),FileAccess.WRITE)
	if file != null:file.store_string(JSON.stringify({"owner":special_owner,"requests":special_requests}));file.close()

func show_timer(data: Dictionary) -> void:
	var item_id := int(data.itemId);var token := generation
	var content: VBoxContainer = game.services.window("game_timer","Temporizador",Vector2i(340,220))
	var label: Label = game.services.note(content,timer_text(data.state));label.name = "GameTimerState"
	content.get_parent().set_meta("timerItemId",item_id)
	for action in [["Iniciar o pausar","toggle"],["Cambiar duración","interval"]]:
		game.services.button(content,action[0],func():
			if token!=generation:return
			var result: Dictionary = await backend.request("rooms.timer",{"itemId":item_id,"action":action[1]})
			if token!=generation or not is_instance_valid(label):return
			label.text = "Se necesitan permisos de sala." if result.get("error")=="room_rights_required" else ("No se pudo ajustar el temporizador." if result.has("error") else timer_text(result.state)))

static func timer_text(timer: Dictionary) -> String:
	var seconds := maxi(0,int(timer.remaining))
	return "%02d:%02d · %s" % [seconds/60,seconds%60,"En pausa" if timer.paused else ("En marcha" if timer.running else "Detenido")]

func show_highscore(object: Node2D,data: Dictionary) -> void:
	var previous := object.get_node_or_null("WiredHighscore")
	if previous!=null:object.remove_child(previous);previous.queue_free()
	if str(data.get("state","0"))!="1":return
	var panel := PanelContainer.new();panel.name = "WiredHighscore";panel.position = Vector2(-100,-172)
	panel.z_index = 300;panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var body := VBoxContainer.new();body.mouse_filter = Control.MOUSE_FILTER_IGNORE;panel.add_child(body)
	var title := Label.new();title.text = "Clasificación";body.add_child(title)
	var scroll := ScrollContainer.new();scroll.custom_minimum_size = Vector2(195,110);body.add_child(scroll)
	var rows := VBoxContainer.new();rows.size_flags_horizontal = Control.SIZE_EXPAND_FILL;scroll.add_child(rows)
	for entry in data.get("rows",[]):
		var label := Label.new();label.text = "%s   %d" % [", ".join(entry.users),int(entry.score)];rows.add_child(label)
	object.add_child(panel)

func show_special_details(data: Dictionary):
	var badge := str(data.get("interaction","")) == "badge_display"
	var content: VBoxContainer = game.services.window("special_details","Placa conmemorativa" if badge else "Trofeo",Vector2i(410,300))
	if badge:game.services.note(content,game.profile_windows.badge_name(str(data.get("badge",""))))
	else:game.services.note(content,str(data.get("message","")))
	game.services.note(content,"De: "+str(data.get("author","")));game.services.note(content,str(data.get("date","")))
	if data.get("canExchange",false):game.services.button(content,"Canjear mueble",func():game.native_item_use.show(int(data.itemId),"exchange"))

func hand_action(action: String, target_id := 0) -> Dictionary:
	if not active or action not in ["give","drop"]: return {"error":"room_session_required"}
	var token := generation
	var result: Dictionary = await backend.request("rooms.handitem."+action,{"targetId":target_id} if action == "give" else {})
	if token != generation: return {"cancelled":true}
	if result.has("error"): game.status.text = {"hand_item_target_not_in_room":"La otra persona ya no está en la sala.","invalid_hand_item_target":"No se encontró esa persona.","furniture_busy":"Espera un momento y vuelve a intentarlo."}.get(str(result.error),"No se pudo entregar el objeto.")
	return result

func avatar_action(kind: String, value: int) -> Dictionary:
	if not active or kind not in ["action","dance","sign"]: return {"error":"room_session_required"}
	var token := generation
	var result: Dictionary = await backend.request("rooms."+kind,{"value":value})
	if token != generation: return {"cancelled":true}
	if result.has("error"): game.status.text = "No se pudo realizar la acción. Inténtalo de nuevo."
	return result

func set_posture(value: String) -> Dictionary:
	if not active or value not in ["sit","stand"]: return {"error":"room_session_required"}
	var token := generation
	var result: Dictionary = await backend.request("rooms.posture",{"posture":value})
	if token != generation: return {"cancelled":true}
	if result.has("error"): game.status.text = "No puedes cambiar de postura aquí."
	return result

func transfer(method: String, id: int, tile := Vector2i.ZERO, rotation := 0) -> Dictionary:
	var token := generation
	var result: Dictionary = await backend.request("rooms."+method,{"itemId":id,"x":tile.x,"y":tile.y,"rotation":rotation})
	if token != generation: return {"cancelled":true,"error":"La sala cambió durante la operación."}
	if result.get("committed",false) and method == "place": game.services.inventory.erase(id); game.services.refresh_inventory()
	if result.has("error"):
		game.services.notify({"room_rights_required":"No tienes permisos para modificar esos muebles.","inventory_item_required":"Ese mueble ya no está en tu inventario.","furniture_tile_occupied":"Hay un personaje en esa casilla.","furniture_cannot_stack":"No se puede apilar el mueble en esa posición.","invalid_furniture_tile":"El mueble no cabe en esas casillas.","furniture_authority_not_migrated":"Ese tipo de mueble todavía no está disponible en las salas nativas."}.get(str(result.error),"No se pudo cambiar el mueble."))
	elif method in ["place","place_wall"] and not result.get("committed",false):
		game.services.inventory.erase(id); game.services.refresh_inventory()
	return result

func transfer_wall(method: String, id: int, location: String) -> Dictionary:
	var token := generation
	var result: Dictionary = await backend.request("rooms."+method+"_wall",{"itemId":id,"wallPosition":location})
	if token != generation:return {"cancelled":true,"error":"La sala cambió durante la operación."}
	if result.has("error"): game.services.notify("No se pudo colocar ese mueble en la pared.")
	else: game.services.inventory.erase(id); game.services.refresh_inventory()
	return result

func load_inventory(after := 0, append := false) -> Dictionary:
	inventory_generation += 1; var token := inventory_generation
	var result: Dictionary = await backend.request("rooms.inventory",{"after":after})
	if token != inventory_generation or not enabled: return {"cancelled":true}
	if result.has("error"): game.services.notify("No se pudo cargar el inventario."); return result
	if not append: game.services.inventory.clear()
	for item in result.items: game.services.inventory[int(item.id)] = item
	game.services.refresh_inventory()
	if game.native_trade.state.get("status") == "active": game.services.refresh_trade()
	inventory_next = int(result.next)
	inventory_has_more = bool(result.more)
	return result

func load_next_inventory() -> void:
	if inventory_page_loading or not inventory_has_more:return
	inventory_page_loading = true
	await load_inventory(inventory_next,true)
	inventory_page_loading = false

func leave() -> Dictionary:
	var method := "rooms.leave"; var token := generation
	var result: Dictionary = await backend.request(method)
	if token == generation and (not result.has("error") or result.get("departed",false)):
		hotel_view("La sala se ha cerrado. El servidor está reintentando guardar la salida." if result.has("error") else "Has salido de la sala.")
	return result

func hotel_view(message: String) -> void:
	if game.football_windows != null:game.football_windows.reset()
	if game.get("native_music")!=null:game.native_music.reset()
	pickup_mode = false
	# Room departure keeps the authenticated account, messenger and wallet.
	generation += 1; inventory_generation += 1; active = false; room_id = 0; revision = 0
	game.native_chat.reset(); game.native_trade.reset(true)
	game.offline = true; game.clear_room(); game.current_room = 0; game.connected_room = 0
	game.hud.layout()
	game.status.text = message; game.services.show_native_rooms()

func open_wired_page(destination: String) -> void:
	match destination.strip_edges().to_lower().split("/")[0]:
		"catalog","catalogue","shop":game.services.show_catalog()
		"inventory":game.services.show_inventory()
		"navigator","rooms":game.services.show_rooms()
		"friends":game.services.show_friends()
		_:game.services.notify(destination)

func show_moodlight(raw: String) -> void:
	var fields := raw.split(",")
	if fields.size()!=5 or fields[0]!="2" or not Color.html_is_valid(fields[3]) or not fields[4].is_valid_int():
		game.world.modulate = Color.WHITE;game.floor_layer.modulate = Color.WHITE;return
	var tint := moodlight_color(Color.html(fields[3]),int(fields[4]))
	game.world.modulate = tint if fields[2]=="1" else Color.WHITE
	game.floor_layer.modulate = tint if fields[2]!="1" else Color.WHITE

static func moodlight_color(color: Color,brightness: int) -> Color:
	var maximum := maxf(color.r,maxf(color.g,color.b))
	var minimum := minf(color.r,minf(color.g,color.b))
	var original_lightness := (maximum+minimum)*0.5
	var lightness := float(clampi(brightness,0,255))/255.0
	if maximum==minimum:return Color(lightness,lightness,lightness)
	var saturation := (maximum-minimum)/(1.0-absf(2.0*original_lightness-1.0))
	saturation = roundf(saturation*255.0)/255.0
	var hue := roundf(color.h*255.0)/255.0
	var chroma := (1.0-absf(2.0*lightness-1.0))*saturation
	var offset := lightness-chroma*0.5
	var values := Color.from_hsv(hue,1.0,1.0)*chroma
	return Color(roundf((values.r+offset)*255.0)/255.0,roundf((values.g+offset)*255.0)/255.0,roundf((values.b+offset)*255.0)/255.0)

func receive(topic: String, data: Dictionary) -> void:
	if active and topic=="games.playing" and int(data.get("roomId",0))==room_id:
		if str(data.get("game","")) in ["IceTagGame","BunnyrunGame","RollerskateGame","SkateboardGame"]:room_tag_active = bool(data.get("playing",false))
		return
	if active and topic=="commands.pickup_mode" and int(data.get("roomId",0))==room_id:
		pickup_mode = bool(data.get("active",false))
		return
	if active and topic=="commands.multi":
		preload("res://scripts/p10_windows.gd").batch(self);return
	if enabled and topic=="hotelview.changed":
		if is_instance_valid(game.services.windows.get("native_hotel_view")):preload("res://scripts/p10_windows.gd").hotel(self,data)
		return
	if enabled and topic=="target_offer.promoted":
		var offer_notice: VBoxContainer = game.services.notify(str(data.get("title","Oferta especial")))
		game.services.button(offer_notice,"Ver oferta",func():preload("res://scripts/p10_windows.gd").offer(self))
		return
	if enabled and topic=="commands.shutdown":
		game.services.notify(str(data.get("message","El hotel se cerrará.")));return
	if enabled and topic=="commands.calendar" and data.get("state") is Dictionary:
		game.activity_windows.show_calendar(data.state);return
	if enabled and topic=="commands.name_change":
		game.services.notify("Ya puedes cambiar tu nombre desde tu perfil." if data.get("allowed",false) else "Se desactivó el cambio de nombre.")
		return
	if enabled and topic=="commands.hotel_event":
		var destination := int(data.get("ROOMID","0"))
		var content: VBoxContainer = game.services.notify("%s\n%s\n%s" % [str(data.get("ROOMNAME","")),str(data.get("USERNAME","")),str(data.get("MESSAGE",""))])
		if destination>0:game.services.button(content,"Abrir sala",func():await open(destination,""))
		return
	if enabled and topic=="commands.catalog_updated":
		if is_instance_valid(game.services.windows.get("catalog")):game.services.show_catalog()
		return
	if enabled and topic=="commands.definitions_reloaded":
		match str(data.get("command","")):
			"UpdateCatalogCommand":
				if is_instance_valid(game.services.windows.get("catalog")):game.services.show_catalog()
			"UpdateNavigatorCommand":
				if is_instance_valid(game.services.windows.get("rooms")):game.services.show_rooms()
		return
	if enabled and topic=="effects.inventory_changed":
		if is_instance_valid(game.services.windows.get("effects")):game.effect_windows.show()
		return
	if enabled and topic=="commands.gift":
		game.services.notify("Recibiste un regalo.");return
	if enabled and topic=="inventory.refresh":
		if int(data.get("userId",0))==int(game.self_id):load_inventory()
		return
	if enabled and topic=="commands.companions.refresh" and int(data.get("userId",0))==int(game.self_id):
		if is_instance_valid(game.services.windows.get("companions")) and str(data.get("kind",""))==game.companions.selected_kind:
			game.companions.show_inventory(game.companions.selected_kind)
		return
	if enabled and topic=="inventory.removed":
		if int(data.get("userId",0))==int(game.self_id):
			for id in data.get("itemIds",[]):game.services.inventory.erase(int(id))
			game.services.refresh_inventory()
		return
	if enabled and topic=="commands.room_open" and data.get("room",{}).has("selfId"):
		generation += 1;apply_open(data.room);return
	if active and topic=="commands.room_info" and int(data.get("roomId",0))>0:
		var destination := int(data.roomId)
		var content: VBoxContainer = game.services.window("command_room_info","Sala del jugador",Vector2i(360,180))
		game.services.button(content,"Abrir sala",func():await open(destination,""))
		return
	if enabled and topic=="wired.reward":
		var messages := {1:"Ya recibiste este premio.",2:"Aún no puedes repetir este premio.",3:"Aún no puedes repetir este premio.",4:"Ya se entregaron todos los premios.",5:"Ya recibiste todos los premios.",6:"Recibiste un premio.",7:"Recibiste una placa.",8:"Espera un minuto antes de volver a intentar."}
		if messages.has(int(data.get("alert",0))):game.services.notify(messages[int(data.alert)])
		return
	if active and int(data.get("roomId",0))==room_id:
		if topic=="wired.bubble_alert":game.services.notify(str(data.get("message","")));return
		if topic=="wired.open_page":open_wired_page(str(data.get("page","")));return
	if topic == "inventory.returned" and enabled and int(data.get("userId",0)) == game.self_id:
		inventory_generation += 1
		for item in data.get("items",[]):
			var value: Dictionary = item.duplicate(true);value.placeable = value.get("placeable",false) and active
			game.services.inventory[int(value.id)] = value
		game.services.refresh_inventory()
		return
	# Other authorities have their own revision counters. A group update may
	# mention this room, but must never advance its ordered room event stream.
	if not topic.begins_with("rooms."):return
	if not active or int(data.get("roomId",0)) != room_id or int(data.get("revision",0)) <= revision: return
	revision = int(data.revision)
	match topic:
		"rooms.highscores":
			for entry in data.get("items",[]):
				var id := int(entry.itemId)
				if game.pending_furniture.has(id):game.pending_furniture[id].highscore = entry
				if game.objects.has(id):show_highscore(game.objects[id],entry)
		"rooms.timer":
			var timer_window = game.services.windows.get("game_timer")
			if is_instance_valid(timer_window):
				var label = timer_window.find_child("GameTimerState",true,false)
				if is_instance_valid(label) and int(label.get_parent().get_parent().get_meta("timerItemId",0))==int(data.itemId):label.text = timer_text(data.timer)
		"rooms.actor_visibility":
			var id := int(data.userId)
			if id!=int(game.self_id):
				if data.get("visible",false) and data.get("unit") is Dictionary:game.spawn_unit(data.unit)
				elif game.units.has(id):game.units[id].queue_free();game.units.erase(id)
		"rooms.moodlight":show_moodlight(str(data.state))
		"rooms.actor_appearance":
			var id := int(data.userId)
			if game.units.has(id):game.units[id].queue_free();game.units.erase(id)
			if id==int(game.self_id) or not data.unit.get("invisible",false):game.spawn_unit(data.unit,id==int(game.self_id))
		"rooms.paint":
			match str(data.surface):
				"floor":game.floor_layer.floor_id = str(data.paint)
				"wallpaper":game.floor_layer.wall_id = str(data.paint)
				"landscape":game.floor_layer.landscape_id = str(data.paint)
		"rooms.pet_ride_result":game.companions.ride_result(data)
		"rooms.account_muted":
			if int(data.get("userId",0)) == game.self_id: game.status.text = "Tu cuenta está silenciada durante %d segundos." % int(data.get("seconds",0))
		"rooms.bot_inventory": game.companions.bot_inventory_event(data)
		"rooms.bot_updated":
			game.spawn_unit(data.unit)
			var bot = game.units.get(int(data.unit.id))
			if is_instance_valid(bot): bot.effect_id = int(data.unit.get("effect",0)); bot.dance = int(data.unit.get("dance",0)); bot.queue_redraw()
		"rooms.bot_speech":
			var bot = game.units.get(int(data.userId))
			if is_instance_valid(bot) and int(bot.unit_type) in [3,4]:
				game.native_chat.show_bubble(bot,str(data.message),str(data.get("kind","talk")),int(data.get("bubble",2)))
				game.native_chat.append_history(bot.actor_name+": "+str(data.message))
		"rooms.pet_care","rooms.pet_respect_balance","rooms.pet_care_failed": game.companions.care_event(topic,data)
		"rooms.pet_plant_status": game.companions.care_event("rooms.pet_care",data)
		"rooms.pet_action":
			var pet = game.units.get(int(data.userId))
			if is_instance_valid(pet) and int(pet.unit_type) == 2: pet.set_pet_action(str(data.action))
		"rooms.pet_speech":
			var actor = game.units.get(int(data.userId))
			if is_instance_valid(actor) and int(actor.unit_type) == 2:
				game.native_chat.show_bubble(actor,str(data.message),"talk",int(data.get("bubble",0)))
				game.native_chat.append_history(actor.actor_name+": "+str(data.message))
		"rooms.body":
			for item in data.items:
				track_walk_obstacle(item)
				var id := int(item.id); game.pending_furniture[id] = item
				for index in range(game.room.get("items",[]).size()):
					if int(game.room.items[index].id) == id: game.room.items[index] = item; break
		"rooms.transfer":
			var destination: Dictionary = data.get("destination",{})
			if destination.get("backend") != "godot" or int(destination.get("selfId",0)) != game.self_id: return
			generation += 1; apply_open(destination)
			game.status.text = str(data.get("message","Has cambiado de sala."))
		"rooms.interaction_failed":
			if int(data.get("roomId",0)) == room_id:game.status.text = "No se pudo activar el mueble. Vuelve a intentarlo."
		"rooms.effect":
			var id := int(data.userId)
			if game.units.has(id):
				game.units[id].effect_id = int(data.effect)
				var details: Dictionary = game.units[id].get_meta("unit",{}); details.effect = int(data.effect); game.units[id].set_meta("unit",details)
		"rooms.freeze_player":
			if int(data.userId)==int(game.self_id) and not data.get("removed",false):
				game.status.text = "Freeze · %d vidas · %d bolas" % [int(data.lives),int(data.snowballs)]
		"rooms.figure":
			var id := int(data.userId)
			if game.units.has(id):
				game.apply_figure(game.units[id],str(data.figure))
				if data.has("gender"):
					var details: Dictionary = game.units[id].get_meta("unit",{});details.gender = str(data.gender);game.units[id].set_meta("unit",details)
		"rooms.profile":
			var id := int(data.userId)
			if game.units.has(id):
				var actor = game.units[id];actor.actor_name = str(data.name)
				var details: Dictionary = actor.get_meta("unit",{});details.name = str(data.name);details.motto = str(data.motto);actor.set_meta("unit",details);actor.queue_redraw()
		"rooms.unavailable":
			hotel_view("Se interrumpió la operación. Vuelve a entrar a la sala para comprobar su estado.")
		"rooms.item":
			var id := int(data.itemId)
			if bool(data.removed):
				untrack_walk_obstacle(id)
				if game.companions.pet_item_target == id: game.companions.pet_item_target = 0
				game.pending_furniture.erase(id)
				if game.objects.has(id):
					if game.selected_object == game.objects[id]: game.selected_object = null
					game.objects[id].queue_free(); game.objects.erase(id)
				if int(data.get("ownerId",0)) == game.self_id and game.services.windows.has("inventory") and is_instance_valid(game.services.windows.inventory): load_inventory()
			else:
				track_walk_obstacle(data.item)
				game.pending_furniture[id] = data.item
				if int(data.ownerId) == game.self_id: game.services.inventory.erase(id); game.services.refresh_inventory()
		"rooms.wired_visibility":
			for value in data.get("itemIds",[]):
				var id := int(value);game.pending_furniture.erase(id);untrack_walk_obstacle(id)
				if game.objects.has(id):game.objects[id].queue_free();game.objects.erase(id)
			if not data.get("hidden",false):
				for item in data.get("items",[]):
					track_walk_obstacle(item)
					game.pending_furniture[int(item.id)] = item
		"rooms.inventory_award":
			inventory_generation += 1
			for item in data.get("items",[]): game.services.inventory[int(item.id)] = item
			game.services.refresh_inventory()
		"rooms.settings":
			if data.has("rollerSpeed"):game.room.rollerSpeed = int(data.rollerSpeed)
			if data.has("pollId"):game.room.pollId = int(data.pollId)
			if data.get("options") is Dictionary:
				var options: Dictionary = data.options
				game.room.name = options.name; game.title.text = str(options.name)+"   /   Servidor Godot"
				game.floor_layer.hide_walls = bool(options.hide_walls); game.floor_layer.queue_redraw()
		"rooms.deleted":
			hotel_view("La sala se eliminó.")
		"rooms.kicked":
			hotel_view("El equipo te ha retirado de la sala." if str(data.get("reason","")) == "moderation" else "Has salido de la sala por inactividad.")
		"rooms.replaced":
			return_to_login("La cuenta abrió otra sesión. Puedes volver a iniciar sesión.")
		"rooms.furniture_roll":
			var id := int(data.itemId)
			if data.get("removed",false):
				untrack_walk_obstacle(id)
				game.pending_furniture.erase(id)
				if game.objects.has(id):
					if game.selected_object == game.objects[id]:game.selected_object = null
					game.objects[id].queue_free();game.objects.erase(id)
				return
			var item: Dictionary = data.item
			track_walk_obstacle(item)
			if game.pending_furniture.has(id) and not game.objects.has(id):game.pending_furniture[id] = item;return
			game.pending_furniture.erase(id)
			if not game.objects.has(id):
				game.spawn_furniture(item)
				if not data.get("spawn",false):game.objects[id].position = game.iso(Vector3(float(data.from[0]),float(data.from[1]),float(data.from[2])))
			var object = game.objects[id];var destination := Vector3(float(item.x),float(item.y),float(item.z))
			object.set_object_data(str(item.extra_data),item.get("object_data",{}))
			object.roll_to(destination,game.iso(destination),int(data.get("milliseconds",500)))
		"rooms.furniture":
			var id := int(data.itemId)
			if game.pending_furniture.has(id):
				game.pending_furniture[id].extra_data = str(data.state)
				game.pending_furniture[id].object_data = data.get("object_data",{}).duplicate(true)
			if game.objects.has(id):
				var object = game.objects[id]
				var previous := str(object.server_state)
				object.set_object_data(str(data.state),data.get("object_data",{}))
				if game.get("native_music")!=null:game.native_music.sound_block(object,previous)
		"rooms.joined": game.spawn_unit(data.unit)
		"rooms.handitem":
			var id := int(data.userId)
			if game.units.has(id): game.units[id].hand_item = int(data.handItem); game.units[id].queue_redraw()
		"rooms.handitem_received":
			var sender = game.units.get(int(data.fromId))
			game.status.text = "Has recibido un objeto de "+sender.actor_name+"." if is_instance_valid(sender) else "Has recibido un objeto."
		"rooms.action":
			var actor = game.units.get(int(data.userId))
			if is_instance_valid(actor) and int(actor.unit_type) != 2: actor.perform_action(int(data.action))
		"rooms.sign":
			var actor = game.units.get(int(data.userId))
			if is_instance_valid(actor) and int(actor.unit_type) != 2: actor.show_sign(int(data.sign))
		"rooms.dance":
			var actor = game.units.get(int(data.userId))
			if is_instance_valid(actor) and int(actor.unit_type) != 2: actor.dance = int(data.dance); actor.queue_redraw()
		"rooms.idle":
			var actor = game.units.get(int(data.userId))
			if is_instance_valid(actor) and int(actor.unit_type) != 2: actor.idle = bool(data.idle); actor.queue_redraw()
		"rooms.typing":
			var actor = game.units.get(int(data.userId))
			if is_instance_valid(actor) and int(actor.unit_type) != 2: actor.typing = bool(data.typing)
		"rooms.left":
			var id := int(data.userId)
			if game.units.has(id):
				if int(game.units[id].unit_type) == 2: game.companions.retire_pet(int(game.units[id].user_id))
				game.units[id].queue_free(); game.units.erase(id)
		"rooms.moved":
			for removed in data.get("removed",[]):
				var id := int(removed)
				if id != game.self_id and game.units.has(id): game.units[id].queue_free(); game.units.erase(id)
			for unit in data.units:
				var id := int(unit.id)
				if not game.units.has(id): game.spawn_unit(unit)
				var actor = game.units[id]
				if int(unit.get("type",1)) == 2: actor.set_pet_gesture(str(unit.get("petGesture",""))); actor.set_pet_action(str(unit.get("petAction","")))
				actor.set_meta("unit",unit)
				actor.step_seconds = float(unit.get("stepSeconds",data.get("stepSeconds",.5)))
				if unit.has("effect"): actor.effect_id = int(unit.effect)
				if int(unit.get("type",1)) != 2: actor.head_direction = int(unit.get("headDirection",unit.direction))
				if int(unit.get("type",1)) != 2: actor.dance = int(unit.get("dance",0)); actor.idle = bool(unit.get("idle",false))
				if int(unit.get("type",1)) != 2: actor.posture_height = float(unit.get("postureHeight",0.0))
				if unit.has("handItem") and int(unit.get("type",1)) != 2 and actor.hand_item != int(unit.handItem): actor.hand_item = int(unit.handItem)
				var from := Vector3(float(unit.from[0]),float(unit.from[1]),float(unit.get("fromZ",actor.tile.z)))
				var next := Vector3(float(unit.x),float(unit.y),float(unit.z))
				actor.posture = {"stand":"std","sit":"sit","lay":"lay"}.get(str(unit.posture),"std")
				actor.confirm_walk(from if bool(unit.moving) else next,next,int(unit.direction),bool(unit.moving))
				if id == game.self_id and game.has_method("update_step_on_furniture"): game.update_step_on_furniture(next if bool(unit.moving) else null)
				if id == game.self_id and not bool(unit.moving): game.last_walk = Vector2i(-999,-999)
