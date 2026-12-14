extends RefCounted
## Server authority for indoor rooms. World entrances keep their own transport.
const Mysql = preload("res://mysql.gd")
const Geometry = preload("res://room_geometry.gd")
const Runtime = preload("res://room_runtime.gd")
const Catalog = preload("res://room_catalog.gd")
const Furniture = preload("res://room_furniture.gd")
const Inventory = preload("res://room_inventory.gd")
const Vending = preload("res://room_vending.gd")
const HandItems = preload("res://room_handitems.gd")
const Actions = preload("res://room_actions.gd")
const Activity = preload("res://room_activity.gd")
const Dice = preload("res://room_dice.gd")
const Signs = preload("res://room_signs.gd")
const Companions = preload("res://room_companions.gd")
const MAX_SNAPSHOT_BYTES := 8*1024*1024
var database
var runtime = Runtime.new()
var allowed: Array[int] = []
var peer_alive: Callable
var catalog
var management := false
var original_rooms := false
var scope := "main"
var inventory
var vending
var handitems
var actions
var activity
var dice
var signs
var companions
var lifecycle
var removal
var building
var plugin_find_furni: Callable
var transfer_guard: Callable
var groups
var wired
var walk_effects
var effects
var gym
var switches
var football
var room_games
var music
var chat_bubbles
var pirate
var special_items
var transports
var rollers
var gifts
var item_use
var clothing
var command_adapter
var floor_editor

func _init(connection, ids: Array = [], server_scope := "main", can_manage := false) -> void:
	database = connection; scope = server_scope; management = can_manage; catalog = Catalog.new(database,scope)
	floor_editor = preload("res://room_floor_editor.gd").new(self)
	inventory = Inventory.new(self)
	vending = Vending.new(self); runtime.interactions = vending
	handitems = HandItems.new(self)
	actions = Actions.new(self)
	activity = Activity.new(self)
	switches = preload("res://room_switches.gd").new(self)
	football = preload("res://room_football.gd").new(self)
	room_games = preload("res://room_games.gd").new(self)
	chat_bubbles = preload("res://chat_bubbles.gd").new(self)
	gym = preload("res://room_gym.gd").new(self)
	special_items = preload("res://room_special_items.gd").new(self,false)
	transports = preload("res://room_transports.gd").new(self,false)
	rollers = preload("res://room_rollers.gd").new(self,false)
	runtime.surface_entry = can_enter_surface
	runtime.path_overrides = transports.overrides
	runtime.furniture_crossing.connect(transports.crossing)
	runtime.departing.connect(func(_room,actor):transports.cancel(int(actor.id)))
	walk_effects = preload("res://room_walk_effects.gd").new(self)
	effects = preload("res://room_effect_inventory.gd").new(self)
	runtime.joining.connect(effects.entered);runtime.cycle.connect(effects.expire)
	dice = Dice.new(self)
	signs = Signs.new(self)
	companions = Companions.new(self)
	lifecycle = preload("res://room_lifecycle.gd").new(self)
	removal = preload("res://room_removal.gd").new(self)
	for id in ids:
		if int(id) > 0 and not allowed.has(int(id)) and allowed.size() < 128: allowed.append(int(id))

func cached_item(room: Dictionary, id: int) -> Dictionary:
	for item in room.payload.get("furniture",[]):
		if int(item.id) == id: return item
	return {}

func can_enter_surface(room: Dictionary,actor: Dictionary,surface: Dictionary) -> bool:
	return gym.can_enter(room,actor,surface) and transports.surface_entry(room,actor,surface) and room_games.can_enter(room,actor,surface)

func decorate(item: Dictionary,constructed := false) -> Dictionary:
	item = room_games.decorate(item,constructed)
	item = preload("res://wired_physics.gd").decorate(item,wired != null and wired.enabled)
	if wired != null:item = wired.decorate(item)
	if str(item.get("interaction_type",""))=="game_timer" and wired!=null and wired.enabled:item["_native_game_timer"] = true
	if str(item.get("interaction_type","")) in ["wf_blob","wf_highscore"] and wired!=null and wired.enabled:item["_native_game_piece"] = true
	item = special_items.decorate(item);item = transports.decorate(item,constructed);item = rollers.decorate(item,constructed)
	if str(item.get("interaction_type","")) == "gift" and gifts != null and gifts.enabled:item["_native_gift"] = true
	if clothing != null and clothing.enabled:item = clothing.decorate(item)
	if item_use != null and item_use.enabled:
		var surface_kind := preload("res://catalog_surface_delivery.gd").kind(item)
		if surface_kind == "poster":item["_native_poster"] = true
		elif not surface_kind.is_empty():item["_native_paint"] = true
		elif not preload("res://currency_exchange.gd").value(str(item.get("item_name",""))).has("error"):item["_native_currency"] = true
	return item

func execute(uid: int, peer: int, method: String, params: Dictionary) -> Dictionary:
	if not enabled(): return {"error":"native_rooms_not_enabled"}
	if method in ["rooms.floor.read","rooms.floor.save"]:
		return await floor_editor.execute(uid,peer,method,params) if management else {"error":"native_room_management_not_enabled"}
	if method=="rooms.look":return room_games.look(uid,peer,params)
	if method.begins_with("rooms.music.") and music!=null:return await music.execute(uid,peer,method,params)
	if method=="rooms.timer":return await wired.runtime_host.game_timers.click(uid,peer,params) if wired!=null and wired.enabled else {"error":"native_wired_not_enabled"}
	if method.begins_with("rooms.pets.") or method.begins_with("rooms.bots."): return await companions.execute(uid,peer,method,params)
	if method == "rooms.football_gate.save":return await football.uniforms.save(uid,peer,params)
	if method in ["rooms.chat.styles","rooms.chat.style"]:return await chat_bubbles.execute(uid,peer,method,params)
	if method == "rooms.sign": return await signs.execute(uid,peer,params)
	if method in ["rooms.dice.roll","rooms.dice.close"]: return await use_item(uid,peer,params,false,method.get_slice(".",2))
	if method in ["rooms.action","rooms.dance","rooms.posture","rooms.typing"]: return actions.execute(uid,peer,method,params)
	if method in ["rooms.handitem.give","rooms.handitem.drop"]: return handitems.execute(uid,peer,method,params,Time.get_ticks_msec()/1000.0)
	if method in ["rooms.inventory","rooms.place","rooms.move","rooms.place_wall","rooms.move_wall","rooms.pickup"]: return await inventory.execute(uid,peer,method,params)
	if method in ["rooms.metadata","rooms.create","rooms.settings","rooms.save","rooms.delete"]:
		if not management: return {"error":"native_room_management_not_enabled"}
		if method == "rooms.metadata": return await catalog.metadata(uid)
		if method == "rooms.create": return await catalog.create(uid,params)
		if not valid_id(params.get("roomId")): return {"error":"invalid_room"}
		var room_id := int(params.roomId)
		if not await owns(room_id): return {"error":"room_authority_not_migrated"}
		if method == "rooms.settings": return await catalog.settings(uid,room_id)
		if method == "rooms.save":
			var saved: Dictionary = await catalog.save(uid,room_id,params)
			if saved.get("error") == "database_commit_uncertain": invalidate(room_id)
			if not saved.has("error") and runtime.rooms.has(room_id):
				var room: Dictionary = runtime.rooms[room_id]
				room.geometry.walkthrough = bool(saved.walkthrough)
				room.payload.name = saved.name; room.payload.hideWalls = saved.hide_walls; room.payload.wallThickness = saved.wall_thickness; room.payload.floorThickness = saved.floor_thickness
				runtime.emit_room(room_id,"rooms.settings",{"options":saved})
			return saved
		var removed: Dictionary = await removal.execute(uid,peer,room_id) if removal.enabled else await catalog.delete(uid,room_id)
		if removed.get("error") == "database_commit_uncertain": invalidate(room_id)
		if not removed.has("error"):
			if runtime.rooms.has(room_id):
				runtime.emit_room(room_id,"rooms.deleted",{})
				for actor_id in runtime.rooms[room_id].actors.keys(): runtime.leave(int(actor_id))
				lifecycle.retire(runtime.rooms[room_id])
				runtime.rooms.erase(room_id)
			allowed.erase(room_id)
			removal.publish(removed)
			if int(removed.get("removedGroupId",0)) > 0 and groups != null:await groups.publish(int(removed.removedGroupId),room_id,uid)
		return removed
	match method:
		"rooms.walk":
			if command_adapter!=null:
				var override: Dictionary = await command_adapter.walk_override(uid,peer,params)
				if override.get("handled",false) or override.has("error"):return override
			var member: Dictionary = runtime.membership.get(uid,{})
			if transports.enabled and int(member.get("peer",-1)) == peer and runtime.rooms.has(int(member.get("room",0))):
				var live: Dictionary = runtime.rooms[int(member.room)];var actor: Dictionary = live.actors.get(uid,{})
				if not actor.is_empty() and not actor.get("transport_access_ready",false):
					var access: Dictionary = await transports.prepare_actor(live,actor)
					if access.has("error"):return access
			return runtime.walk(uid,peer,params,true)
		"rooms.state": return runtime.snapshot(uid,peer)
		"rooms.leave": return await companions.simulation.depart(uid,peer)
		"rooms.use": return await use_item(uid,peer,params)
		"rooms.open":
			if not valid_id(params.get("roomId")): return {"error":"invalid_room"}
			return await open(uid,peer,int(params.roomId),str(params.get("password","")))
		"rooms.sale.list":
			if command_adapter==null or command_adapter.commands.plugins==null:return {"error":"native_room_sale_unavailable"}
			return await command_adapter.commands.plugins.room_sale.listed(listed_room_predicate(),params.get("afterRoomId",0))
		"rooms.list":
			return await list_rooms(uid,params)
	return {"error":"unknown_room_method"}

func list_rooms(uid: int, params: Dictionary) -> Dictionary:
	const FILTERS := {"any":"CONCAT_WS(' ',r.name,r.owner_name,r.tags,g.name)","name":"r.name","owner":"r.owner_name","tag":"r.tags","group":"g.name","official":"r.name"}
	const OFFICIAL := "EXISTS(SELECT 1 FROM navigator_publics n WHERE n.room_id=r.id AND n.visible='1')"
	var mode: Variant = params.get("scope","all")
	var filter: Variant = params.get("filter","any")
	var query: Variant = params.get("query","")
	var after: Variant = params.get("afterRoomId",0)
	if mode not in ["all","mine"] or not FILTERS.has(filter) or not query is String or query.length() > 64 or not Catalog.integer(after) or int(after) < 0:
		return {"error":"invalid_room_search"}
	var conditions := "(%s) AND (r.state<>'invisible' OR r.owner_id=%d) AND r.id>%d" % [listed_room_predicate(),uid,int(after)]
	if mode == "mine":conditions += " AND r.owner_id=%d" % uid
	if filter == "official":conditions += " AND "+OFFICIAL
	if not query.strip_edges().is_empty():conditions += " AND LOCATE(LOWER(%s),LOWER(%s))>0" % [Mysql.sql_text(query.strip_edges()),FILTERS[filter]]
	var statement := "SELECT r.id,r.name,r.description,r.owner_id,r.owner_name,r.state,r.users_max,r.tags,COALESCE(g.name,'') AS guild_name,%s AS official FROM rooms r LEFT JOIN guilds g ON g.id=r.guild_id WHERE %s ORDER BY r.id LIMIT 201" % [OFFICIAL,conditions]
	var result: Dictionary = await database.query(statement)
	if result.has("error"):return {"error":"database_unavailable"}
	var rows: Array = result.rows.slice(0,200)
	for room in rows:
		var active: Dictionary = runtime.rooms.get(int(room.id),{})
		var players: Dictionary = active.get("actors",{})
		room.users = players.values().filter(func(actor):return int(actor.get("unit_type",1)) == 1 and not actor.get("core_invisible",false)).size()
		room.official = int(room.official) == 1
	var next := int(rows.back().id) if result.rows.size() > 200 else 0
	return {"rooms":rows,"backend":"godot","canManage":management,"nextRoomId":next}

func listed_room_predicate() -> String:
	var predicate := "0" if allowed.is_empty() else "r.id IN (%s)" % ",".join(allowed.map(func(id):return str(id)))
	if original_rooms:predicate += " OR ("+original_room_predicate()+")"
	if management:
		predicate += " OR r.id IN (SELECT n.room_id FROM world_native_rooms n LEFT JOIN world_nitro_homes h ON h.home_room_id=n.room_id WHERE n.server_scope=%s AND LEFT(r.model,6)<>'hitty_' AND h.home_room_id IS NULL)" % Mysql.sql_text(scope)
	return predicate

static func original_room_predicate() -> String:
	return "LEFT(r.model,6)<>'hitty_' AND NOT EXISTS(SELECT 1 FROM world_native_rooms n WHERE n.room_id=r.id) AND NOT EXISTS(SELECT 1 FROM world_procedural_worlds w WHERE w.room_id=r.id) AND NOT EXISTS(SELECT 1 FROM world_dungeons d WHERE d.room_id=r.id) AND NOT EXISTS(SELECT 1 FROM world_nitro_homes h WHERE h.home_room_id=r.id)"

func enabled() -> bool:
	return original_rooms or not allowed.is_empty() or management

func invalidate(id: int) -> void:
	if not runtime.rooms.has(id): return
	if wired != null:wired.runtime_host.unload(id)
	runtime.emit_room(id,"rooms.unavailable",{})
	for actor_id in runtime.rooms[id].actors.keys(): runtime.leave(int(actor_id))
	switches.retire(runtime.rooms[id])
	football.retire(runtime.rooms[id])
	if pirate != null:pirate.retire(runtime.rooms[id])
	gym.retire(runtime.rooms[id])
	runtime.rooms.erase(id)

func owns(id: int) -> bool:
	if allowed.has(id): return true
	if original_rooms:
		var original: Dictionary = await database.query("SELECT 1 FROM rooms r WHERE r.id=%d AND %s LIMIT 1" % [id,original_room_predicate()])
		if not original.has("error") and not original.rows.is_empty():return true
	if management:
		var result: Dictionary = await database.query("SELECT 1 FROM world_native_rooms n JOIN rooms r ON r.id=n.room_id WHERE n.room_id=%d AND n.server_scope=%s AND LEFT(r.model,6)<>'hitty_' AND NOT EXISTS(SELECT 1 FROM world_nitro_homes h WHERE h.home_room_id=r.id) LIMIT 1" % [id,Mysql.sql_text(scope)])
		if not result.has("error") and not result.rows.is_empty(): return true
	return false

static func next_state(text: String, count: int) -> String:
	if text.is_empty(): text = "0"
	var value := text.to_int() if text.is_valid_int() and text == text.strip_edges() else 0
	if value < -2147483648 or value > 2147483647: value = 0
	# Java int overflow and signed remainder are observable for malformed states.
	value = (value+1+2147483648)%4294967296-2147483648
	return str(value%count) if count > 0 else text

static func valid_id(value: Variant) -> bool:
	return (value is int or value is float) and is_finite(float(value)) and float(value) == floorf(float(value)) and float(value) > 0 and float(value) < 2147483647

func use_item(uid: int, peer: int, params: Dictionary, outdoor := false, dice_action := "") -> Dictionary:
	if not runtime.membership.has(uid) or int(runtime.membership[uid].peer) != peer: return {"error":"room_session_required"}
	if not valid_id(params.get("itemId")): return {"error":"invalid_furniture"}
	var id := int(params.itemId); var room := int(runtime.membership[uid].room)
	var use_member: Dictionary = runtime.membership[uid].duplicate(true);var use_room: Dictionary = runtime.rooms[room]
	if id <= 0: return {"error":"invalid_furniture"}
	var clicked: Dictionary = cached_item(runtime.rooms[room],id)
	var clicked_actor: Dictionary = use_room.actors[uid]
	if not outdoor and dice_action.is_empty() and clicked_actor.get("plugin_pickup_mode",false) and command_adapter!=null:
		var returned: Dictionary = await command_adapter.commands.plugins.pickup.click(uid,peer,room,clicked,params)
		if not returned.is_empty():return returned
	if not outdoor and dice_action.is_empty() and (clicked_actor.get("plugin_find_furni",false) or clicked_actor.get("plugin_inspect_furni",false)) and plugin_find_furni.is_valid():
		var inspected: Dictionary = await plugin_find_furni.call(uid,peer,room,clicked,params.get("state",1))
		if not inspected.is_empty():return inspected
	if wired != null and wired.enabled and not outdoor and dice_action.is_empty() and not clicked.is_empty() and str(clicked.get("type","")) == "s" and str(clicked.get("interaction_type","")) != "dice" and (str(clicked.get("interaction_type","")) != "switch" or preload("res://room_switches.gd").adjacent(use_room.actors[uid],clicked)):wired.runtime_host.enqueue(room,"CUSTOM",runtime.rooms[room].actors[uid],{"triggerItemId":id},"wf_trg_double_click_furni")
	if wired != null and wired.enabled and wired.codec.definitions.has(str(cached_item(runtime.rooms[room],id).get("interaction_type",""))):
		if outdoor or not dice_action.is_empty():return {"error":"outdoor_furniture_protected"}
		var editor: Dictionary = await wired.execute(uid,peer,"wired.read",{"itemId":id})
		if not editor.has("error"):editor.wiredEditor = true
		return editor
	if str(cached_item(runtime.rooms[room],id).get("interaction_type","")) in ["guild_furni","guild_forum"]:
		if groups == null or not groups.enabled:return {"error":"room_group_authority_pending"}
		var widget: Dictionary = await groups.furniture_widget(uid,peer,params)
		if not widget.has("error"):widget.groupFurniture = true
		return widget
	if companions.packages.accepts(cached_item(runtime.rooms[room],id)):
		if outdoor or not dice_action.is_empty(): return {"error":"outdoor_furniture_protected"}
		return await companions.packages.prompt(uid,peer,params)
	if str(cached_item(runtime.rooms[room],id).get("interaction_type","")) == "monsterplant_seed":
		if outdoor or not dice_action.is_empty(): return {"error":"outdoor_furniture_protected"}
		return await companions.births.seed(uid,peer,params)
	if not outdoor and dice_action.is_empty():
		if clicked.get("_native_game_timer",false) and wired!=null and wired.runtime_host.active(room):return wired.runtime_host.game_timers.inspect(use_room,clicked)
		if preload("res://room_game_pieces.gd").supported(str(clicked.get("interaction_type",""))):return room_games.use(use_room,clicked_actor,clicked)
		if str(clicked.get("interaction_type",""))=="jukebox" and music!=null:return await music.open_click(uid,peer,clicked)
		if str(clicked.get("interaction_type",""))=="wf_blob":return {"backend":"godot","unchanged":true}
		if clicked.get("_native_clothing",false):return {"backend":"godot","itemUse":"clothing","itemId":id}
		if str(clicked.get("interaction_type","")) == "gift":return {"backend":"godot","giftEditor":true,"itemId":id}
		if special_items.accepts(str(clicked.get("interaction_type",""))):
			var special: Dictionary = await special_items.use(uid,peer,params)
			if special.get("specialDetails",false) and clicked.get("_native_currency",false):special.canExchange = int(clicked.get("owner_id",0)) == uid
			return special
		if clicked.get("_native_currency",false):return {"backend":"godot","itemUse":"exchange","itemId":id}
		if transports.accepts(str(clicked.get("interaction_type",""))):
			if str(clicked.interaction_type) == "guild_gate" and groups != null and groups.enabled:
				var group: Dictionary = await groups.info(uid,int(clicked.get("guild_id",0)))
				return group if group.has("error") else {"backend":"godot","groupFurniture":true,"group":group.group}
			return await transports.use(uid,peer,params)
	var started: Dictionary = await database.begin()
	if started.has("error"): return {"error":"database_unavailable"}
	var query: Dictionary = await database.query("SELECT i.id,i.item_id,i.x,i.y,i.rot,i.extra_data,b.interaction_type,b.interaction_modes_count,b.vending_ids,b.effect_id_male,b.effect_id_female,r.owner_id,r.users,u.disabled,p.acc_anyroomowner FROM items i JOIN items_base b ON b.id=i.item_id JOIN rooms r ON r.id=i.room_id JOIN users u ON u.id=%d LEFT JOIN permissions p ON p.id=u.rank WHERE i.id=%d AND i.room_id=%d FOR UPDATE OF i,r,u" % [uid,id,room])
	var rights: Dictionary = await database.query("SELECT 1 FROM room_rights WHERE room_id=%d AND user_id=%d LIMIT 1" % [room,uid])
	if query.has("error") or rights.has("error"): await database.rollback(); return {"error":"database_unavailable"}
	if query.rows.is_empty(): await database.rollback(); return {"error":"furniture_not_found"}
	if runtime.membership.get(uid,{}) != use_member or not is_same(runtime.rooms.get(room),use_room) or not use_room.actors.has(uid):
		await database.rollback();return {"error":"room_session_required"}
	var item: Dictionary = query.rows[0]
	if str(item.interaction_type) == "fx_box":
		await database.rollback();return await effects.open_box(uid,peer,id)
	if football.supported(str(item.interaction_type)):
		await database.rollback();return await football.use(uid,peer,item,params)
	if not dice_action.is_empty() and str(item.interaction_type) != "dice": await database.rollback(); return {"error":"dice_item_required"}
	if str(item.disabled) == "0" and int(item.users) == 0 and str(item.interaction_type) in ["tent","nest","water","water_item"]:
		await database.rollback()
		return {"backend":"godot","itemId":id,"unchanged":true}
	if outdoor and not Vending.dispenser(str(item.interaction_type)) and str(item.interaction_type) != "dice": await database.rollback(); return {"error":"outdoor_furniture_protected"}
	if str(item.disabled) == "0" and int(item.users) == 0 and str(item.interaction_type) == "dice": return await dice.interact(uid,peer,room,item,"roll" if dice_action.is_empty() else dice_action)
	if str(item.disabled) == "0" and int(item.users) == 0 and Vending.dispenser(str(item.interaction_type)):
		await database.rollback()
		var rules: Dictionary = await vending.configure()
		if rules.has("error"): return rules
		if int(runtime.membership.get(uid,{}).get("room",0)) != room: return {"error":"room_session_required"}
		return vending.use(uid,peer,item,Time.get_ticks_msec()/1000.0)
	if str(item.disabled) == "0" and int(item.users) == 0 and Furniture.pressure(item):
		await database.rollback()
		return {"backend":"godot","itemId":id,"unchanged":true}
	if str(item.disabled) == "0" and int(item.users) == 0 and str(item.interaction_type) == "effect_giver" and int(item.owner_id) != uid and str(item.acc_anyroomowner) != "1" and rights.rows.is_empty():
		await database.rollback()
		if not is_same(runtime.rooms.get(room),use_room) or runtime.membership.get(uid,{}) != use_member:return {"error":"room_session_required"}
		return vending.effect_giver(uid,peer,item,Time.get_ticks_msec()/1000.0)
	var public_switch := str(item.interaction_type) in ["switch","switch_remote_control"]
	if str(item.disabled) == "0" and int(item.users) == 0 and str(item.interaction_type) == "switch" and not preload("res://room_switches.gd").adjacent(use_room.actors[uid],item):
		await database.rollback()
		if not is_same(runtime.rooms.get(room),use_room) or runtime.membership.get(uid,{}) != use_member:return {"error":"room_session_required"}
		return switches.approach(uid,peer,item)
	if str(item.disabled) != "0" or (not public_switch and int(item.owner_id) != uid and str(item.acc_anyroomowner) != "1" and rights.rows.is_empty()): await database.rollback(); return {"error":"room_rights_required"}
	if int(item.users) > 0: await database.rollback(); return {"error":"furniture_authority_not_migrated"}
	if str(item.interaction_type) == "gate":return await preload("res://room_gate.gd").new(self).use(uid,peer,use_room,item)
	if str(item.interaction_type) == "multiheight": return await change_height(uid,peer,room,id)
	if str(item.interaction_type) == "vote_counter": return await signs.toggle(uid,peer,room,item)
	if str(item.interaction_type) == "effect_toggle":
		var live := cached_item(use_room,id)
		var state := str(live.get("extra_data","0"));state = "0" if state.is_empty() else state
		var actor: Dictionary = use_room.actors[uid]
		var effect := int(item.get("effect_id_female" if str(actor.gender) == "F" else "effect_id_male",0))
		if not Furniture.java_integer(state) or int(state) >= int(item.interaction_modes_count)-1 or walk_effects.effect(actor) != effect:
			await database.rollback();return {"backend":"godot","itemId":id,"unchanged":true}
		item.extra_data = state
	if str(item.interaction_type) not in ["default","trax_machine","trax_cd","pet_toy","pet_food","pet_drink","effect_giver","effect_toggle","switch","switch_remote_control","wf_highscore"]: await database.rollback(); return {"error":"furniture_authority_not_migrated"}
	if str(item.interaction_type) in ["pet_toy","effect_giver"]:
		var live: Dictionary = cached_item(runtime.rooms[room],id)
		if not live.is_empty(): item.extra_data = live.extra_data
	if not is_same(runtime.rooms.get(room),use_room) or runtime.membership.get(uid,{}) != use_member:
		await database.rollback();return {"error":"room_session_required"}
	if public_switch and int(item.interaction_modes_count) <= 0:
		await database.rollback();return {"backend":"godot","itemId":id,"unchanged":true}
	var wired_frame := wired_state_frame(uid,room,id)
	var value := next_state(str(item.extra_data),int(item.interaction_modes_count))
	if str(item.interaction_type)=="wf_highscore":value = str(absi(int(item.extra_data)-1))
	var states: Array[String] = [value];var frames: Array = [wired_frame]
	# RemoteControl calls InteractionDefault first, then its own public toggle.
	if str(item.interaction_type) == "switch_remote_control" and (int(item.owner_id) == uid or str(item.acc_anyroomowner) == "1" or not rights.rows.is_empty()):
		var second_frame := wired_frame.duplicate(true)
		if not second_frame.is_empty():
			for selected in second_frame.context.items:
				if int(selected.id) == id:selected.extra_data = value
		value = next_state(value,int(item.interaction_modes_count));states.append(value);frames.append(second_frame)
	var saved: Dictionary = await database.query("UPDATE items SET extra_data=%s WHERE id=%d AND room_id=%d" % [Mysql.sql_text(value),id,room])
	if saved.has("error"): await database.rollback(); return {"error":"database_unavailable"}
	var committed: Dictionary = await database.commit()
	if committed.has("error"): invalidate(room);return {"error":"database_commit_uncertain"}
	if not is_same(runtime.rooms.get(room),use_room) or runtime.membership.get(uid,{}) != use_member:
		if is_same(runtime.rooms.get(room),use_room):invalidate(room)
		return {"error":"room_connection_closed"}
	for index in states.size():
		for view in runtime.rooms[room].payload.furniture:
			if int(view.id) == id:view.extra_data = states[index]
		if wired != null and wired.enabled:wired.runtime_host.submit(frames[index])
		runtime.emit_room(room,"rooms.furniture",{"itemId":id,"state":states[index]})
	if str(item.interaction_type)=="wf_highscore":wired.runtime_host.game_effects.publish_boards(use_room,int(Time.get_unix_time_from_system()))
	if str(item.interaction_type) == "effect_giver":return vending.effect_giver(uid,peer,item,Time.get_ticks_msec()/1000.0)
	return {"backend":"godot","itemId":id,"state":value}

func wired_state_frame(uid: int,room_id: int,item_id: int) -> Dictionary:
	if wired == null or not wired.enabled:return {}
	if not runtime.rooms.has(room_id) or not runtime.rooms[room_id].actors.has(uid):return {}
	var item := cached_item(runtime.rooms[room_id],item_id)
	if str(item.get("type","")) != "s" or int(item.get("interaction_modes_count",0)) <= 1:return {}
	return wired.runtime_host.capture(room_id,"STATE_CHANGED",runtime.rooms[room_id].actors[uid],{"triggerItemId":item_id})

func change_height(uid: int, peer: int, room_id: int, item_id: int) -> Dictionary:
	var room: Dictionary = runtime.rooms[room_id]
	room.mutating = true
	var staged := await stage_height(uid,peer,room_id,item_id,room)
	if staged.has("error"):
		await database.rollback(); room.mutating = false; return staged
	if staged.get("unchanged",false):
		await database.rollback(); room.mutating = false
		return {"backend":"godot","itemId":item_id,"state":staged.state,"unchanged":true}
	var wired_frame := wired_state_frame(uid,room_id,item_id)
	var committed: Dictionary = await database.commit()
	room.mutating = false
	if committed.has("error"):
		invalidate(room_id); return {"error":"database_commit_uncertain"}
	room.payload.furniture = staged.items.map(func(value):return Inventory.view(value)); room.geometry = staged.geometry; room.surfaces = staged.surfaces
	runtime.index_pressure(room)
	runtime.refresh_occupancy(room)
	if wired != null and wired.enabled:wired.runtime_host.submit(wired_frame)
	runtime.emit_room(room_id,"rooms.furniture",{"itemId":item_id,"state":staged.state})
	var changes: Array = []
	for actor in room.actors.values()+room.inhabitants.values():
		if not staged.cells.has(actor.at) or (actor.moving and actor.goal != actor.at): continue
		var surface: Dictionary = room.surfaces.get(actor.at,{})
		actor.z = float(surface.z) if not surface.is_empty() and (surface.sit or surface.lay) else float(room.geometry.tiles[actor.at].stack)
		changes.append(runtime.movement(actor,actor.at,bool(actor.moving)))
	if not changes.is_empty(): runtime.emit_room(room_id,"rooms.moved",{"units":changes,"stepSeconds":runtime.STEP_SECONDS})
	return {"backend":"godot","itemId":item_id,"state":staged.state}

func stage_height(uid: int, peer: int, room_id: int, item_id: int, cached: Dictionary) -> Dictionary:
	var selected: Dictionary = await database.query("SELECT %s FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.room_id=%d ORDER BY i.id LIMIT 5001 FOR UPDATE OF i" % [Inventory.COLUMNS,room_id])
	if selected.has("error"): return {"error":"database_unavailable"}
	if selected.rows.size() > 5000: return {"error":"room_streaming_pending"}
	var items: Array = selected.rows
	for index in items.size():items[index] = decorate(items[index],false)
	var pressure_states := {}
	for plate in cached.pressure_items: pressure_states[int(plate.id)] = str(plate.extra_data)
	for value in items:
		if pressure_states.has(int(value.id)): value.extra_data = pressure_states[int(value.id)]
	var item: Dictionary = {}
	for value in items:
		if int(value.id) == item_id: item = value; break
	if item.is_empty(): return {"error":"furniture_not_found"}
	var at := Vector2i(int(item.x),int(item.y))
	# The installed interaction refuses to toggle a block underneath another.
	var top := Furniture.top(items,at)
	if not top.is_empty() and int(top.id) != item_id: return {"unchanged":true,"state":str(item.extra_data)}
	var next := Furniture.next_height_state(item)
	if next.has("error"): return next
	item.extra_data = next.state
	var geometry := Geometry.new()
	if not geometry.parse(str(cached.payload.heightmap),cached.geometry.door,cached.geometry.door_direction): return {"error":"room_model_missing"}
	for key in ["walkthrough","diagonal","max_step","allow_falling","max_path_ms"]: geometry.set(key,cached.geometry.get(key))
	var built := Furniture.rebuild(geometry,items)
	if built.has("error"): return built
	if peer_alive.is_valid() and not peer_alive.call(peer,uid): return {"error":"room_connection_closed"}
	var saved: Dictionary = await database.query("UPDATE items SET extra_data=%s WHERE id=%d AND room_id=%d" % [Mysql.sql_text(str(next.state)),item_id,room_id])
	if saved.has("error"): return {"error":"database_unavailable"}
	return {"state":next.state,"items":items,"geometry":geometry,"surfaces":built.surfaces,"cells":Furniture.cells(item,at,int(item.rot))}

func open(uid: int, peer: int, id: int, password: String, arrival: Variant = null, door_authorized := false) -> Dictionary:
	if not await owns(id): return {"error":"room_authority_not_migrated"}
	if transfer_guard.is_valid():
		var guarded: Dictionary = await transfer_guard.call(uid,peer,id)
		if guarded.has("error"): return guarded
	var admission := await admit(uid,id,password,database,door_authorized)
	if admission.has("error"): return admission
	var room: Dictionary = admission.room; var user: Dictionary = admission.account
	if not runtime.rooms.has(id):
		var loaded := await load_room(room)
		if loaded.has("error"): return loaded
	if arrival != null:
		var tile: Dictionary = runtime.rooms[id].geometry.tiles.get(arrival,{})
		if tile.is_empty() or int(tile.state) in [Geometry.State.BLOCKED,Geometry.State.INVALID]: return {"error":"world_arrival_not_ready"}
	if peer_alive.is_valid() and not peer_alive.call(peer,uid): return {"error":"room_connection_closed"}
	if runtime.membership.has(uid) and int(runtime.membership[uid].room) != id:
		var former: Dictionary = runtime.rooms[int(runtime.membership[uid].room)]
		var checkpoint: Dictionary = await companions.simulation.persist(former,Time.get_ticks_msec()/1000.0)
		if checkpoint.has("error"): return checkpoint
	var effect_session: Dictionary = await effects.prepare_user(uid,peer)
	if effect_session.has("error"):return effect_session
	if peer_alive.is_valid() and not peer_alive.call(peer,uid):
		return {"error":"room_connection_closed"}
	if transfer_guard.is_valid():
		var guarded: Dictionary = await transfer_guard.call(uid,peer,id)
		if guarded.has("error"):
			return guarded
	var visiting_room: Dictionary = runtime.rooms[id]
	var visitor_entry: Dictionary = await companions.bots.visitors.prepare_entry(visiting_room,uid,peer,user)
	if not is_same(visiting_room,runtime.rooms.get(id)) or peer_alive.is_valid() and not peer_alive.call(peer,uid):
		return {"error":"room_connection_closed"}
	var joined: Dictionary = runtime.join(id,uid,peer,user,Time.get_ticks_msec()/1000.0,arrival,not transports.enabled)
	if not joined.has("error") and transports.enabled:
		var prepared: Dictionary = await transports.prepare_actor(runtime.rooms[id],runtime.rooms[id].actors[uid])
		if prepared.has("error"):runtime.leave(uid,peer);return prepared
		joined = runtime.snapshot(uid,peer)
	if not joined.has("error"):companions.bots.visitors.stage(visiting_room,uid,peer,visitor_entry)
	return joined

func admit(uid: int, id: int, password: String, connection, door_authorized := false) -> Dictionary:
	# The caller verifies room authority before loading or acquiring a world lease.
	var account: Dictionary = await connection.query("SELECT u.id,u.username,u.look,u.gender,u.motto,u.rank,u.disabled,u.online,u.last_online,p.acc_anyroomowner,p.acc_enteranyroom,p.acc_fullrooms FROM users u LEFT JOIN permissions p ON p.id=u.rank WHERE u.id=%d" % uid)
	if account.has("error"): return {"error":"database_unavailable"}
	if account.rows.is_empty() or str(account.rows[0].disabled) != "0": return {"error":"account_unavailable"}
	var query: Dictionary = await connection.query("SELECT r.id,r.name,r.description,r.owner_id,r.owner_name,r.guild_id,r.model,r.override_model,r.state,r.password,r.users,r.users_max,r.allow_walkthrough,r.move_diagonally,r.paper_floor,r.paper_wall,r.paper_landscape,r.thickness_wall,r.thickness_floor,r.wall_height,r.allow_hidewall,r.roller_speed,EXISTS(SELECT 1 FROM room_rights a WHERE a.room_id=r.id AND a.user_id=%d) AS has_right,EXISTS(SELECT 1 FROM room_bans b WHERE b.room_id=r.id AND b.user_id=%d AND b.ends>%d) AS is_banned FROM rooms r WHERE r.id=%d" % [uid,uid,int(Time.get_unix_time_from_system()),id])
	if query.has("error"): return {"error":"database_unavailable"}
	if query.rows.is_empty(): return {"error":"room_not_found"}
	var room: Dictionary = query.rows[0]; var user: Dictionary = account.rows[0]
	if companions.transfers.enabled or companions.bots.enabled:
		var pet_chat: Dictionary = await connection.query("SELECT ignore_pets,ignore_bots FROM users_settings WHERE user_id=%d LIMIT 1" % uid)
		if pet_chat.has("error"): return {"error":"database_unavailable"}
		user.ignore_pets = "0" if pet_chat.rows.is_empty() else str(pet_chat.rows[0].ignore_pets)
		user.ignore_bots = "0" if pet_chat.rows.is_empty() else str(pet_chat.rows[0].ignore_bots)
	var individual_right := int(room.has_right) == 1
	var shared := false
	if int(room.guild_id) > 0:
		if groups == null or not groups.enabled:return {"error":"room_group_authority_pending"}
		var group_rights: Dictionary = await groups.rights(int(room.guild_id),uid)
		if group_rights.has("error"):return group_rights
		shared = bool(group_rights.allowed)
	var staff := str(user.acc_anyroomowner) == "1" or str(user.acc_enteranyroom) == "1"
	var privileged := int(room.owner_id) == uid or staff
	if not staff and int(room.is_banned) == 1: return {"error":"room_banned"}
	if not privileged and not individual_right and not shared and not door_authorized:
		if room.state == "password" and password.nocasecmp_to(str(room.password)) != 0: return {"error":"room_password_required"}
		if room.state in ["locked","invisible"]: return {"error":"room_admission_pending"}
	var count: int = runtime.rooms[id].actors.size() if runtime.rooms.has(id) else 0
	var present: bool = runtime.membership.has(uid) and int(runtime.membership[uid].room) == id
	var has_rights: bool = int(room.owner_id) == uid or str(user.acc_anyroomowner) == "1" or individual_right or shared
	if not present and count >= int(room.users_max) and not has_rights and str(user.acc_fullrooms) != "1": return {"error":"room_full"}
	# A Java-owned live room cannot simultaneously become a native room.
	if int(room.users) > 0: return {"error":"room_owned_by_legacy_service"}
	if football.enabled:
		var ready: Dictionary = await football.configure()
		if ready.has("error"):return ready
		if football.uniforms.validation_enabled:
			var access: Dictionary = await football.uniforms.validator.account(uid,connection,int(Time.get_unix_time_from_system()))
			if access.has("error"):return access
			user.footballClothing = access
	return {"room":room,"account":user}

func load_room(room: Dictionary) -> Dictionary:
	if special_items.enabled:
		var special_ready: Dictionary = await special_items.configure()
		if special_ready.has("error"):return special_ready
	if rollers.enabled:
		var rollers_ready: Dictionary = await rollers.configure()
		if rollers_ready.has("error"):return rollers_ready
	var model: Dictionary = await database.query("SELECT door_x,door_y,door_dir,heightmap FROM %s WHERE %s LIMIT 1" % ["room_models_custom" if str(room.override_model) == "1" else "room_models","id=%d" % int(room.id) if str(room.override_model) == "1" else "name="+Mysql.sql_text(room.model)])
	if model.has("error"): return {"error":"database_unavailable"}
	if model.rows.is_empty(): return {"error":"room_model_missing"}
	var layout: Dictionary = model.rows[0]; var geometry := Geometry.new()
	var companions: Dictionary = await database.query("SELECT (SELECT COUNT(*) FROM bots WHERE room_id=%d)+(SELECT COUNT(*) FROM users_pets WHERE room_id=%d) AS count" % [int(room.id),int(room.id)])
	if companions.has("error"): return {"error":"database_unavailable"}
	if int(companions.rows[0].count) > 0 and not self.companions.transfers.enabled and not self.companions.bots.enabled: return {"error":"room_companion_authority_pending"}
	if not geometry.parse(str(layout.heightmap),Vector2i(int(layout.door_x),int(layout.door_y)),int(layout.door_dir)): return {"error":"room_streaming_or_model_pending"}
	geometry.walkthrough = str(room.allow_walkthrough) == "1"; geometry.diagonal = str(room.move_diagonally) == "1"
	var settings: Dictionary = await database.query("SELECT `key`,value FROM emulator_settings WHERE `key` IN ('pathfinder.step.maximum.height','pathfinder.step.allow.falling','pathfinder.execution_time.milli','pathfinder.max_execution_time.enabled')")
	if settings.has("error"): return {"error":"database_unavailable"}
	for setting in settings.rows:
		if setting.key == "pathfinder.step.maximum.height": geometry.max_step = float(setting.value)
		if setting.key == "pathfinder.step.allow.falling": geometry.allow_falling = str(setting.value) == "1"
	var budget := 25
	var bounded := false
	for setting in settings.rows:
		if setting.key == "pathfinder.execution_time.milli": budget = int(setting.value)
		if setting.key == "pathfinder.max_execution_time.enabled": bounded = str(setting.value) == "1"
	geometry.max_path_ms = maxi(1,budget) if bounded else 0
	var furniture: Dictionary = await database.query("SELECT i.id,i.user_id,i.item_id,i.guild_id,i.x,i.y,i.z,i.rot,i.extra_data,i.wall_pos,b.sprite_id,b.item_name,b.width,b.length,b.stack_height,b.multiheight,b.allow_stack,b.allow_sit,b.allow_lay,b.allow_walk,b.interaction_type,b.type,b.effect_id_male,b.effect_id_female,b.clothing_on_walk,b.interaction_modes_count,b.customparams FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.room_id=%d ORDER BY i.id LIMIT 5001" % int(room.id))
	if furniture.has("error"): return {"error":"database_unavailable"}
	if furniture.rows.size() > 5000: return {"error":"room_streaming_pending"}
	var items: Array = []
	for item in furniture.rows:
		if not preload("res://furniture_resource_policy.gd").available(item):continue
		if str(item.interaction_type) == "fx_box" and not effects.enabled:return {"error":"effect_box_authority_pending"}
		item = decorate(item,true)
		if not Furniture.supported(item): return {"error":"room_special_interaction_pending"}
		if self.companions.packages.accepts(item) and not self.companions.packages.enabled: return {"error":"pet_package_authority_pending"}
		if str(item.interaction_type) == "monsterplant_seed":
			if not self.companions.plants.enabled: return {"error":"pet_plant_authority_pending"}
			item = self.companions.births.initialize(item)
		if str(item.interaction_type) in ["pressureplate","vendingmachine","effect_vendingmachine","effect_vendingmachine_no_sides","effect_giver","pet_toy"]: item.extra_data = "0"
		if str(item.interaction_type) == "dice" and str(item.extra_data).is_empty(): item.extra_data = "0"
		if str(item.interaction_type) in ["pressureplate","dice","vote_counter"]: item.allow_walk = "1" if str(item.interaction_type) == "pressureplate" else "0"
		if Furniture.pressure(item):item.extra_data = "0";item.allow_walk = "1"
		if str(item.interaction_type) == "vote_counter":
			var counter := Signs.Rules.parse(str(item.extra_data))
			if counter.has("error"): return counter
			item.object_data = Signs.Rules.object_data(counter)
		var view: Dictionary = Inventory.view(item)
		if str(item.interaction_type) in ["guild_furni","guild_forum","guild_gate"]:
			if groups == null or not groups.enabled:return {"error":"room_group_authority_pending"}
			view = await groups.decorate(view)
			if view.has("error"):return view
		if str(item.type) == "i": view["wall_position"] = str(item.wall_pos)
		items.append(view)
	if items.any(func(value):return football.supported(str(value.interaction_type))):
		var football_ready: Dictionary = await football.configure()
		if football_ready.has("error"):return football_ready
		for value in items:
			if football.supported(str(value.interaction_type)):football.decorate(int(room.id),value)
	if items.any(func(value):return str(value.interaction_type) == "gym_equipment"):
		var gym_ready: Dictionary = await gym.configure()
		if gym_ready.has("error"):return gym_ready
	preload("res://room_water.gd").prepare(items,geometry)
	var wired_prepared: Dictionary = {}
	if wired != null and wired.enabled:
		wired_prepared = await wired.runtime_host.prepare(int(room.id),items)
		if wired_prepared.has("error"):return wired_prepared
	var rebuilt := Furniture.rebuild(geometry,items)
	if rebuilt.has("error"): return rebuilt
	var pets: Dictionary = {}
	if self.companions.transfers.enabled:
		pets = await self.companions.transfers.prepare(int(room.id),geometry)
		if pets.has("error"): return pets
	if self.companions.bots.enabled:
		var prepared: Dictionary = await self.companions.bots.prepare(int(room.id),geometry)
		if prepared.has("error"): return prepared
		if not pets.has("actors"): pets.actors = {}
		pets.actors.merge(prepared.actors,true)
		if not self.companions.transfers.enabled:
			var remaining: Dictionary = await database.query("SELECT COUNT(*) AS n FROM users_pets WHERE room_id=%d" % int(room.id))
			if remaining.has("error"): return {"error":"database_unavailable"}
			if int(remaining.rows[0].n) > 0: return {"error":"room_companion_authority_pending"}
	var payload := {"name":room.name,"ownerId":int(room.owner_id),"ownerName":room.owner_name,"heightmap":layout.heightmap,"door":[geometry.door.x,geometry.door.y],"furniture":items,"floor":room.paper_floor,"wall":room.paper_wall,"landscape":room.paper_landscape,"wallThickness":int(room.thickness_wall),"floorThickness":int(room.thickness_floor),"wallHeight":int(room.wall_height),"hideWalls":str(room.allow_hidewall) == "1"}
	payload.rollerSpeed = int(room.get("roller_speed",4))
	if JSON.stringify(payload).to_utf8_buffer().size() > MAX_SNAPSHOT_BYTES:return {"error":"room_streaming_pending"}
	runtime.install(int(room.id),geometry,payload,rebuilt.surfaces)
	if wired != null and wired.enabled:
		var configured: Dictionary = wired.runtime_host.install(int(room.id),wired_prepared)
		if configured.has("error"):invalidate(int(room.id));return configured
	runtime.rooms[int(room.id)].payload.petTransfers = self.companions.transfers.enabled
	runtime.rooms[int(room.id)].payload.botTransfers = self.companions.bots.enabled
	runtime.rooms[int(room.id)].payload.horseItems = self.companions.horse_items.enabled
	for actor in pets.get("actors",{}).values(): runtime.rooms[int(room.id)].inhabitants[int(actor.id)] = actor
	return {}
