extends RefCounted
## Inventory and ordinary furniture transfers share the room authority's SQL
## connection and request queue. Nothing is broadcast before a confirmed commit.
const Mysql = preload("res://mysql.gd")
const Furniture = preload("res://room_furniture.gd")
const Geometry = preload("res://room_geometry.gd")
const Catalog = preload("res://room_catalog.gd")
const RoomTimer = preload("res://room_wired_timer.gd")
const COLUMNS := "i.id,i.user_id,i.room_id,i.item_id,i.x,i.y,i.z,i.rot,i.extra_data,i.wall_pos,i.limited_data,i.guild_id,b.sprite_id,b.item_name,b.public_name,b.width,b.length,b.stack_height,b.multiheight,b.allow_stack,b.allow_sit,b.allow_lay,b.allow_walk,b.interaction_type,b.type,b.effect_id_male,b.effect_id_female,b.clothing_on_walk,b.allow_trade,b.interaction_modes_count,b.customparams"
var authority
var database
var level_activity: Callable

func _init(rooms) -> void:
	authority = rooms; database = rooms.database

static func view(item: Dictionary, constructed := false) -> Dictionary:
	var value := item.duplicate(); value.owner_id = int(item.user_id)
	if constructed and str(item.interaction_type) == "pet_toy": value.extra_data = "0"
	if str(item.interaction_type) in ["pressureplate","vendingmachine","effect_vendingmachine","effect_vendingmachine_no_sides","effect_giver"]: value.extra_data = "0"
	if str(item.interaction_type) in ["football","customfootball"] or str(item.interaction_type).begins_with("football_counter_"):value.extra_data = "0"
	if str(item.interaction_type) == "gate":value.allow_walk = "1" if str(item.extra_data) == "1" else "0"
	if str(item.interaction_type) == "dice" and str(item.extra_data).is_empty(): value.extra_data = "0"
	if str(item.interaction_type) in ["pressureplate","dice","vote_counter"]: value.allow_walk = "1" if str(item.interaction_type) == "pressureplate" else "0"
	if Furniture.pressure(item):value.extra_data = "0";value.allow_walk = "1"
	if str(item.interaction_type) == "vote_counter":
		var counter := preload("res://vote_rules.gd").parse(str(item.extra_data))
		if not counter.has("error"): value.object_data = preload("res://vote_rules.gd").object_data(counter)
	if str(item.interaction_type) == "monsterplant_seed":
		value.allow_walk = "0"; value.object_data = {"type":1,"values":{"rarity":str(item.extra_data)}}
	if str(item.interaction_type)=="game_timer" and item.get("_native_game_timer",false):
		var data: PackedStringArray = str(item.extra_data).split("\t")
		value.timer_base = int(item.get("timer_base",RoomTimer.durable(str(item.extra_data))))
		value.extra_data = str(value.timer_base) if data.size()>1 else str(item.extra_data)
	value["trade_reserved"] = item.get("trade_reserved") != null and int(item.trade_reserved) != 0
	value["placeable"] = not value.trade_reserved and Furniture.supported(item) and str(item.type) in ["s","i"] and (int(item.guild_id) == 0 or str(item.interaction_type) in ["guild_furni","guild_forum","guild_gate"])
	value["graphic_available"] = preload("res://furniture_resource_policy.gd").available(item)
	if item.get("_native_paint",false) and not value.trade_reserved:value["use_action"] = "paint"
	value["tradable"] = not value.trade_reserved and str(item.get("allow_trade","0")) == "1"
	if str(item.type) == "i": value["wall_position"] = str(item.wall_pos)
	return preload("res://gift_data.gd").view(value) if str(item.interaction_type) == "gift" else value

func listing(uid: int, params: Dictionary) -> Dictionary:
	var after = params.get("after",0)
	if not Catalog.integer(after) or int(after) < 0: return {"error":"invalid_inventory_cursor"}
	var account: Dictionary = await authority.catalog.account(uid)
	if account.has("error"): return account
	# Keyset pagination cannot drift or repeat items when earlier rows disappear.
	var result: Dictionary = await database.query("SELECT %s,r.item_id AS trade_reserved FROM items i JOIN items_base b ON b.id=i.item_id LEFT JOIN world_native_trade_items r ON r.item_id=i.id WHERE i.user_id=%d AND i.room_id=0 AND i.id>%d ORDER BY i.id LIMIT 101" % [COLUMNS,uid,int(after)])
	if result.has("error"): return {"error":"database_unavailable"}
	var more: bool = result.rows.size() > 100
	if more: result.rows.resize(100)
	var values: Array = []
	var member: Dictionary = authority.runtime.membership.get(uid,{})
	for item in result.rows:
		item = authority.decorate(item,true)
		var value := view(item,true)
		if authority.football.supported(str(item.interaction_type)) and not authority.football.enabled:value.placeable = false
		if authority.groups != null and authority.groups.enabled:
			value = await authority.groups.decorate(value)
			if value.has("error"):return value
		if int(item.guild_id) > 0 and (authority.groups == null or not authority.groups.enabled):value.placeable = false;value.tradable = false
		if authority.companions.packages.accepts(item): value.placeable = value.placeable and authority.companions.packages.available(authority.runtime.rooms.get(int(member.get("room",0)),{}))
		if str(item.interaction_type) == "monsterplant_seed": value.placeable = value.placeable and authority.companions.plants.available(authority.runtime.rooms.get(int(member.get("room",0)),{}))
		values.append(value)
	return {"backend":"godot","items":values,"more":more,"next":int(values[-1].id) if more else 0}

func execute(uid: int, peer: int, method: String, params: Dictionary) -> Dictionary:
	if method == "rooms.inventory": return await listing(uid,params)
	var runtime = authority.runtime
	if not runtime.membership.has(uid) or int(runtime.membership[uid].peer) != peer: return {"error":"room_session_required"}
	if not authority.valid_id(params.get("itemId")): return {"error":"invalid_furniture"}
	if method in ["rooms.place_wall","rooms.move_wall"]:
		if not valid_wall(params.get("wallPosition")): return {"error":"invalid_wall_position"}
	elif method != "rooms.pickup":
		for key in ["x","y","rotation"]:
			if not Catalog.integer(params.get(key)): return {"error":"invalid_furniture_tile"}
		if int(params.x) < 0 or int(params.y) < 0 or int(params.x) > 32767 or int(params.y) > 32767 or int(params.rotation) < 0 or int(params.rotation) > 7: return {"error":"invalid_furniture_tile"}
	var id := int(runtime.membership[uid].room); var room: Dictionary = runtime.rooms[id]
	room["mutating"] = true
	var begun: Dictionary = await database.begin()
	if begun.has("error"): room.mutating = false; return {"error":"database_unavailable"}
	var result := await mutate(uid,peer,method,params,id,room)
	if not result.has("error"):
		for key in ["items","geometry","surfaces","item","affected"]:
			if not result.has(key): result = {"error":"furniture_operation_failed"}; break
	if result.has("error"):
		await database.rollback(); room.mutating = false; return result
	var committed: Dictionary = await database.commit()
	room.mutating = false
	if committed.has("error"):
		# An uncertain COMMIT must be recovered from SQL; never replay it or keep
		# serving the pre-transaction geometry as if persistence were known.
		authority.invalidate(id)
		return {"error":"database_commit_uncertain"}
	if level_activity.is_valid():
		if method in ["rooms.place","rooms.place_wall"]:level_activity.call(uid,peer,"placed")
		elif method=="rooms.move_wall":
			if str(result.former.wall_pos)!=str(result.item.wall_pos):level_activity.call(uid,peer,"moved")
		elif method=="rooms.move":
			var former: Dictionary = result.former
			var item: Dictionary = result.item
			if int(former.x)!=int(item.x) or int(former.y)!=int(item.y) or not is_equal_approx(float(former.z),float(item.z)):level_activity.call(uid,peer,"moved")
			if int(former.rot)!=int(item.rot):level_activity.call(uid,peer,"rotated")
	room.payload.furniture = result.items; room.geometry = result.geometry; room.surfaces = result.surfaces
	authority.walk_effects.item_changed(room,result.get("former",{}),result.item)
	if authority.wired != null and authority.wired.enabled:authority.wired.runtime_host.transfer(id,method,result.item)
	if result.has("highscores"):
		var game = authority.wired.runtime_host.game_effects
		game.highscores.install(result.highscores);game.publish_boards(room,int(Time.get_unix_time_from_system()))
		var presented: Dictionary = authority.cached_item(room,int(result.item.id))
		if presented.has("highscore"):result.item.highscore = presented.highscore
	runtime.index_pressure(room)
	runtime.refresh_occupancy(room)
	var data := {"itemId":int(params.itemId),"ownerId":int(result.item.user_id),"removed":method == "rooms.pickup"}
	if method != "rooms.pickup": data["item"] = view(result.item)
	runtime.emit_room(id,"rooms.item",data)
	if authority.music!=null and result.has("music"):await authority.music.finish_transfer(room,result.item,result.music)
	for changed in result.get("water_changes",[]):
		if int(changed.id) != int(result.item.id):runtime.emit_room(id,"rooms.furniture",{"itemId":int(changed.id),"state":str(changed.extra_data)})
	# A moved plate's initial sprite must arrive before its occupied state.
	runtime.refresh_pressure(room,Time.get_ticks_msec()/1000.0,true)
	refresh_actors(room,result.affected)
	return {"backend":"godot","itemId":int(params.itemId),"roomId":id,"removed":method == "rooms.pickup","item":view(result.item)}

func refresh_actors(room: Dictionary, affected: Array) -> void:
	var runtime = authority.runtime
	var changes: Array = []
	for actor in room.actors.values()+room.inhabitants.values().filter(func(value):return value.get("pet_transfer_managed",false)):
		if not affected.has(actor.at): continue
		if actor.get("pet_transfer_managed",false):
			var pet_surface: Dictionary = room.surfaces.get(actor.at,{})
			actor.z = float(room.geometry.tiles[actor.at].stack) if pet_surface.is_empty() else float(pet_surface.z)+(0.0 if pet_surface.sit else float(pet_surface.height))
			if pet_surface.get("sit",false): actor.direction = int(pet_surface.rotation); actor.head_direction = actor.direction
			elif pet_surface.get("lay",false): actor.posture = "lay"; actor.posture_height = float(pet_surface.z)+float(pet_surface.height)
			authority.companions.simulation.mark(room,Time.get_ticks_msec()/1000.0)
			changes.append(runtime.movement(actor,actor.at,bool(actor.moving)))
			continue
		var surface: Dictionary = room.surfaces.get(actor.at,{})
		var laying: bool = room.geometry.tiles.has(actor.at) and int(room.geometry.tiles[actor.at].state) == Geometry.State.LAY
		if actor.posture == "sit" and not surface.get("sit",false) and (not surface.is_empty() or not actor.get("ground_sit",false)) or actor.posture == "lay" and not laying: actor.posture = "stand"
		actor.z = float(room.geometry.tiles[actor.at].stack) if surface.is_empty() or not (surface.sit or laying) else float(surface.z)
		if laying and not surface.is_empty():actor.posture_height = absf(float(surface.height))
		if actor.posture not in ["sit","lay"]: actor.posture_height = 0.0
		if not surface.is_empty() and (surface.sit or laying): actor.direction = int(surface.rotation) if not laying else posmod(int(surface.rotation),4); actor.head_direction = actor.direction
		changes.append(runtime.movement(actor,actor.at,bool(actor.moving)))
	if not changes.is_empty(): runtime.emit_room(int(room.id),"rooms.moved",{"units":changes,"stepSeconds":runtime.STEP_SECONDS})

static func valid_wall(value: Variant) -> bool:
	if not value is String or value.length() > 20: return false
	var pattern := RegEx.new()
	pattern.compile("^:w=-?[0-9]+,-?[0-9]+ l=-?[0-9]+,-?[0-9]+ [lr]$")
	return pattern.search(value) != null

func initialized_seed(item: Dictionary, room: Dictionary) -> Dictionary:
	# Original constructors initialize an empty persisted seed once per loaded
	# instance. A SQL-backed move/pickup must keep that same exposed rarity.
	if str(item.extra_data).is_empty() and int(item.room_id) == int(room.id):
		var live: Dictionary = authority.cached_item(room,int(item.id))
		if not live.is_empty() and int(live.item_id) == int(item.item_id) and int(live.user_id) == int(item.user_id) and str(live.interaction_type) == "monsterplant_seed":
			item = item.duplicate(true);item.extra_data = str(live.extra_data)
	return authority.companions.births.initialize(item)

func mutate(uid: int, peer: int, method: String, params: Dictionary, id: int, cached: Dictionary, internal_owner_return := false) -> Dictionary:
	var account: Dictionary = await authority.catalog.account(uid,true)
	if account.has("error"): return account
	var result: Dictionary = await database.query("SELECT owner_id,users,guild_id FROM rooms WHERE id=%d FOR UPDATE" % id)
	if result.has("error"): return {"error":"database_unavailable"}
	if result.rows.is_empty(): return {"error":"room_not_found"}
	var room: Dictionary = result.rows[0]
	if internal_owner_return and (method != "rooms.pickup" or int(room.owner_id) != uid):return {"error":"room_owner_required"}
	if int(room.users) > 0: return {"error":"room_owned_by_legacy_service"}
	var shared := false
	if int(room.guild_id) > 0:
		if authority.groups == null or not authority.groups.enabled:return {"error":"room_group_authority_pending"}
		var group_rights: Dictionary = await authority.groups.rights(int(room.guild_id),uid)
		if group_rights.has("error"):return group_rights
		shared = bool(group_rights.allowed)
	var rights: Dictionary = await database.query("SELECT 1 FROM room_rights WHERE room_id=%d AND user_id=%d LIMIT 1" % [id,uid])
	var permission: Dictionary = await database.query("SELECT p.acc_moverotate,p.acc_placefurni FROM permissions p WHERE p.id=%d" % int(account.rank))
	if rights.has("error") or permission.has("error"): return {"error":"database_unavailable"}
	var is_staff := str(account.acc_anyroomowner) == "1"
	var can_edit: bool = int(room.owner_id) == uid or is_staff or not rights.rows.is_empty() or shared
	var can_move: bool = can_edit or (not permission.rows.is_empty() and str(permission.rows[0].acc_moverotate) == "1")
	var can_move_wall: bool = can_edit or (not permission.rows.is_empty() and str(permission.rows[0].acc_placefurni) == "1")
	result = await database.query("SELECT %s FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.id=%d FOR UPDATE OF i" % [COLUMNS,int(params.itemId)])
	if result.has("error"): return {"error":"database_unavailable"}
	if result.rows.is_empty(): return {"error":"furniture_not_found"}
	var item: Dictionary = result.rows[0]
	if str(item.interaction_type) == "gym_equipment":
		var ready: Dictionary = await authority.gym.configure()
		if ready.has("error"):return ready
	if authority.football.supported(str(item.interaction_type)):
		var ready: Dictionary = await authority.football.configure()
		if ready.has("error"):return ready
	item = authority.decorate(item,method in ["rooms.place","rooms.place_wall"])
	var former := item.duplicate(true)
	if str(item.interaction_type) == "pet_toy":
		var live: Dictionary = cached.get("pet_item_instances",{}).get(int(item.id),{})
		if not live.is_empty(): item.extra_data = live.extra_data
	if not Furniture.supported(item) or str(item.type) not in ["s","i"] or int(item.guild_id) != 0 and (str(item.interaction_type) not in ["guild_furni","guild_forum","guild_gate"] or authority.groups == null or not authority.groups.enabled): return {"error":"furniture_authority_not_migrated"}
	if authority.companions.packages.accepts(item) and not authority.companions.packages.available(cached): return {"error":"pet_package_authority_pending"}
	if str(item.interaction_type) == "monsterplant_seed":
		if not authority.companions.plants.available(cached): return {"error":"pet_plant_authority_pending"}
		item = initialized_seed(item,cached)
	var wall: bool = str(item.type) == "i"
	var placing := method in ["rooms.place","rooms.place_wall"]
	if method != "rooms.pickup" and wall != (method in ["rooms.place_wall","rooms.move_wall"]): return {"error":"furniture_type_mismatch"}
	if placing:
		if int(item.user_id) != uid or int(item.room_id) != 0: return {"error":"inventory_item_required"}
		var reservation: Dictionary = await database.query("SELECT 1 FROM world_native_trade_items WHERE item_id=%d FOR UPDATE" % int(item.id))
		if reservation.has("error"): return {"error":"database_unavailable"}
		if not reservation.rows.is_empty(): return {"error":"furniture_reserved_for_trade"}
		if not (can_edit if wall else can_move): return {"error":"room_rights_required"}
	else:
		if int(item.room_id) != id: return {"error":"furniture_not_found"}
		if method == "rooms.move" and not can_move: return {"error":"room_rights_required"}
		if method == "rooms.move_wall" and not can_move_wall: return {"error":"room_rights_required"}
		if method == "rooms.pickup" and int(item.user_id) != uid and (not can_edit or (not is_staff and int(room.owner_id) != uid and int(item.user_id) == int(room.owner_id))): return {"error":"room_rights_required"}
		var owner: Dictionary = await database.query("SELECT online FROM users WHERE id=%d FOR UPDATE" % int(item.user_id))
		if owner.has("error"): return {"error":"database_unavailable"}
		if not owner.rows.is_empty() and str(owner.rows[0].online) == "1": return {"error":"account_owned_by_legacy_service"}
	var all_items: Dictionary = await database.query("SELECT %s FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.room_id=%d ORDER BY i.id LIMIT 5001 FOR UPDATE OF i" % [COLUMNS,id])
	var options: Dictionary = await database.query("SELECT e.key,e.value FROM emulator_settings e WHERE e.key IN ('wired.place.under','hotel.room.furni.max')")
	if all_items.has("error") or options.has("error"): return {"error":"database_unavailable"}
	if all_items.rows.size() > 5000 or placing and all_items.rows.size() >= 5000: return {"error":"room_streaming_pending"}
	var under := false; var limit := 2500; var maximum := 40.0
	for setting in options.rows:
		if setting.key == "wired.place.under": under = str(setting.value) == "1"
		if setting.key == "hotel.room.furni.max": limit = int(setting.value)
	if method == "rooms.place" and all_items.rows.size() >= limit: return {"error":"room_furniture_limit"}
	var items: Array = all_items.rows
	items = items.filter(func(value):return preload("res://furniture_resource_policy.gd").available(value))
	var building_modes := {}
	if authority.building != null and not wall and method in ["rooms.place","rooms.move"]:
		building_modes = authority.building.prepare(uid,peer,id,item)
		for value in items:
			if int(value.id) == int(item.id):value.extra_data = item.extra_data
	for index in items.size():
		items[index] = authority.decorate(items[index],false)
		if int(items[index].id) != int(item.id):items[index] = preload("res://room_transports.gd").preserve_state(items[index],authority.cached_item(cached,int(items[index].id)))
	for value in items:
		if str(value.interaction_type) == "monsterplant_seed":
			var seed := initialized_seed(value,cached)
			value.extra_data = seed.extra_data
		if str(value.interaction_type) != "pet_toy": continue
		var live: Dictionary = cached.get("pet_item_instances",{}).get(int(value.id),{})
		if not live.is_empty(): value.extra_data = live.extra_data
	var geometry = Geometry.new()
	if not geometry.parse(str(cached.payload.heightmap),cached.geometry.door,cached.geometry.door_direction): return {"error":"room_model_missing"}
	geometry.walkthrough = cached.geometry.walkthrough; geometry.diagonal = cached.geometry.diagonal; geometry.max_step = cached.geometry.max_step; geometry.allow_falling = cached.geometry.allow_falling; geometry.max_path_ms = cached.geometry.max_path_ms
	var built := Furniture.rebuild(geometry,items)
	if built.has("error"): return built
	for actor in cached.actors.values()+cached.inhabitants.values():
		if geometry.tiles.has(actor.at): geometry.tiles[actor.at].units += 1
	var affected: Array[Vector2i] = []
	if not wall and not placing: affected = Furniture.cells(item,Vector2i(int(item.x),int(item.y)),int(item.rot))
	if method == "rooms.pickup":
		if is_staff and int(item.user_id) != uid and not internal_owner_return: item.user_id = uid
		item.room_id = 0
		if str(item.interaction_type) == "dice": item.extra_data = "0"
		if str(item.interaction_type) == "water_item":item.extra_data = "0"
	if authority.transports.accepts(str(item.interaction_type)):item.extra_data = "0"
	if Furniture.pressure(item): item.extra_data = "0"
	if placing and str(item.interaction_type) == "pet_toy": item.extra_data = "0"
	if placing and str(item.interaction_type)=="game_timer":
		var intervals := RoomTimer.definition(item)
		var base := maxi(int(intervals[0]),RoomTimer.durable(str(item.extra_data)))
		item.extra_data = "%d\t%d" % [base,base]
	if placing and str(item.interaction_type)=="wf_blob":item.extra_data = "1"
	if method != "rooms.pickup" and wall:
		item.wall_pos = params.wallPosition; item.room_id = id
	elif method != "rooms.pickup":
		var at := Vector2i(int(params.x),int(params.y))
		var planned := Furniture.placement(geometry,items,item,at,int(building_modes.get("rotation",params.rotation)),under,method == "rooms.move",maximum,building_modes.get("height"))
		if planned.has("error"): return planned
		for key in ["x","y","z","rot"]: item[key] = planned[key]
		item.room_id = id
		for cell in Furniture.cells(item,at,int(item.rot)):
			if not affected.has(cell): affected.append(cell)
	if method == "rooms.move" and str(item.interaction_type) == "pet_toy":
		var old_cells := Furniture.cells(former,Vector2i(int(former.x),int(former.y)),int(former.rot))
		var new_cells := Furniture.cells(item,Vector2i(int(item.x),int(item.y)),int(item.rot))
		if cached.inhabitants.values().any(func(actor):return actor.get("pet_transfer_managed",false) and old_cells.has(actor.at) and not new_cells.has(actor.at)): item.extra_data = "0"
	var next: Array = []
	for old in items:
		if int(old.id) != int(item.id): next.append(old)
	if method != "rooms.pickup": next.append(item)
	var water_changes: Array = preload("res://room_water.gd").prepare(next,geometry)
	for changed in water_changes:
		for cell in Furniture.cells(changed,Vector2i(int(changed.x),int(changed.y)),int(changed.rot)):
			if not affected.has(cell):affected.append(cell)
	built = Furniture.rebuild(geometry,next)
	if built.has("error"): return built
	var views: Array = []
	for value in next:
		var presented := view(value)
		var live: Dictionary = authority.cached_item(cached,int(value.id))
		if str(value.interaction_type)=="wf_highscore" and live.has("highscore"):presented.highscore = live.highscore.duplicate(true)
		if str(value.interaction_type)=="game_timer" and live.has("timer_base"):
			presented.extra_data = str(live.extra_data);presented.timer_base = int(live.timer_base)
		if authority.football.supported(str(value.interaction_type)):authority.football.decorate(id,presented)
		if authority.groups != null and authority.groups.enabled:
			presented = await authority.groups.decorate(presented)
			if presented.has("error"):return presented
		views.append(presented)
	if authority.groups != null and authority.groups.enabled:
		item = await authority.groups.decorate(item)
		if item.has("error"):return item
	var payload: Dictionary = cached.payload.duplicate(); payload.furniture = views
	if JSON.stringify(payload).to_utf8_buffer().size() > 8*1024*1024:return {"error":"room_streaming_pending"}
	if not internal_owner_return and authority.peer_alive.is_valid() and not authority.peer_alive.call(peer,uid): return {"error":"room_connection_closed"}
	var wired_sql := ""
	var highscores := {}
	var placing_board := placing and str(item.interaction_type)=="wf_highscore"
	if placing_board:
		highscores = await authority.wired.runtime_host.game_effects.highscores.load({"payload":{"furniture":[item]}})
		if highscores.has("error"):return highscores
	if authority.wired != null and authority.wired.enabled and authority.wired.codec.definitions.has(str(item.interaction_type)):
		if method == "rooms.pickup":wired_sql = ",wired_data=''"
		elif placing:wired_sql = ",wired_data="+Mysql.sql_text(str(authority.wired.codec.encode(str(item.interaction_type),authority.wired.codec.fresh(str(item.interaction_type))).stored))
	var music_stage := {}
	if authority.music!=null and str(item.interaction_type)=="jukebox":
		music_stage = await authority.music.stage_transfer(cached,method,item)
		if music_stage.has("error"):return music_stage
		if placing or method=="rooms.pickup":
			item.extra_data = "0"
			for view in views:
				if int(view.id)==int(item.id):view.extra_data = "0"
	result = await database.query("UPDATE items SET user_id=%d,room_id=%d,x=%d,y=%d,z=%.6f,rot=%d,wall_pos=%s,extra_data=%s%s WHERE id=%d" % [int(item.user_id),int(item.room_id),int(item.x),int(item.y),float(item.z),int(item.rot),Mysql.sql_text(str(item.wall_pos)),Mysql.sql_text(str(item.extra_data)),wired_sql,int(item.id)])
	if result.has("error"): return {"error":"database_unavailable"}
	for changed in water_changes:
		if int(changed.id) == int(item.id):continue
		if (await database.query("UPDATE items SET extra_data=%s WHERE id=%d AND room_id=%d" % [Mysql.sql_text(str(changed.extra_data)),int(changed.id),id])).has("error"):return {"error":"database_unavailable"}
	var response := {"item":item,"former":former,"items":views,"geometry":geometry,"surfaces":built.surfaces,"affected":affected,"water_changes":water_changes}
	if placing_board:response.highscores = highscores
	if not music_stage.is_empty():response.music = music_stage
	return response
