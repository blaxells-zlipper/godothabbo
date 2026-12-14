extends RefCounted
## Food/drink consumption and original feeding awards share one transaction.
## The arrival cycle is reserved until that commit; passive cycles between food
## portions continue normally. Old-room callbacks cannot consume moved items.
const Mysql = preload("res://mysql.gd")
const Rules = preload("res://pet_items.gd")
const Numeric = preload("res://pet_rules.gd")
const Cycle = preload("res://pet_cycle_rules.gd")
const Furniture = preload("res://room_furniture.gd")
const Geometry = preload("res://room_geometry.gd")
var companions
var simulation
var authority
var database
var pending: Array = []
var configured := false
var monotonic: Callable = func():return Time.get_ticks_msec()
func _init(service, driver):
	companions = service; simulation = driver; authority = service.authority; database = service.database
func configure() -> Dictionary:
	if configured: return {}
	var ready: Dictionary = await companions.care.storage()
	if not ready.has("error"): configured = true
	return ready
func enter(room: Dictionary, actor: Dictionary, item: Dictionary) -> void:
	if actor.get("pet_feed_pending",false): return
	var kind := str(item.interaction_type)
	var result := Rules.feeding_start(actor.pet_state,kind,simulation.items.compatible(int(actor.view.species),item))
	if not result.accepted: return
	var thirst := int(actor.pet_state.thirst)
	actor.pet_state = result.state; actor.pet_state.thirst = thirst
	simulation.set_goal(room,actor,Vector2i(int(item.x),int(item.y)))
	actor.direction = int(item.rot); actor.head_direction = actor.direction; actor.view.petAction = "eat"; actor.pet_visual_dirty = true
	var entry := {"key":Crypto.new().generate_random_bytes(16).hex_encode(),"room":room,"actor":actor,"owner":int(actor.view.owner_id),"pet":int(actor.view.entityId),"item":int(item.id),"base":int(item.item_id),"kind":kind,"phase":"start","due":int(monotonic.call()),"entered":int(monotonic.call())}
	actor.pet_feed_pending = true; actor.pet_feed_key = entry.key; pending.append(entry)
func capture_cycle(actor: Dictionary, now: float) -> void:
	for entry in pending:
		if entry.key == actor.get("pet_feed_key","") and not entry.has("cycle_at"):
			entry.cycle_at = Numeric.java_int(int(simulation.clock_seconds.call())); entry.cycle_now = now
			return
func next(now: int) -> Dictionary:
	for entry in pending:
		if int(entry.due) <= now: return entry
	return {}
func needs_work(now: int) -> bool: return not next(now).is_empty()
func current(entry: Dictionary) -> bool:
	return is_same(authority.runtime.rooms.get(int(entry.room.id)),entry.room) and is_same(entry.room.inhabitants.get(int(entry.actor.id)),entry.actor) and simulation.active(entry.room,entry.actor)
func release(entry: Dictionary) -> void:
	if entry.actor.get("pet_feed_key","") == entry.key:
		entry.actor.erase("pet_feed_pending"); entry.actor.erase("pet_feed_key")
func action(room: Dictionary, actor: Dictionary) -> void:
	actor.view.petAction = "eat" if actor.pet_state.statuses.has("EAT") else "pla" if actor.pet_state.statuses.has("PLAY") else ""
	authority.runtime.emit_room(int(room.id),"rooms.pet_action",{"userId":int(actor.id),"action":str(actor.view.petAction)})
func cancel(entry: Dictionary) -> void:
	release(entry); pending.erase(entry)
	if current(entry):
		entry.actor.pet_state = Rules.food_finished(entry.actor.pet_state) if entry.kind == "pet_food" else Rules.drink_finished(entry.actor.pet_state)
		entry.actor.can_walk = bool(entry.actor.pet_state.can_walk); action(entry.room,entry.actor)
func clear_drink(entry: Dictionary) -> void:
	var live: Dictionary = simulation.toys.locate(int(entry.pet),int(entry.owner))
	if not live.is_empty() and simulation.active(live.room,live.actor):
		live.actor.pet_state = Rules.drink_finished(live.actor.pet_state); live.actor.can_walk = bool(live.actor.pet_state.can_walk)
		action(live.room,live.actor)
	pending.erase(entry)
func step(now: int) -> Dictionary:
	var entry := next(now)
	if entry.is_empty(): return {}
	if entry.phase == "clear":
		var live: Dictionary = simulation.toys.locate(int(entry.pet),int(entry.owner))
		if not live.is_empty() and live.actor.get("pet_feed_pending",false): entry.due = now+50; return {"error":"pet_interaction_pending"}
		clear_drink(entry); return {"backend":"godot","cleared":true}
	if entry.phase == "bite" and entry.actor.get("pet_feed_pending",false): entry.due = now+50; return {"error":"pet_interaction_pending"}
	if not current(entry):
		# An uncertain commit invalidates the cache. Reconcile its receipt even
		# after the old room actor is gone, but never replay its consumptions.
		var saved: Dictionary = await database.query("SELECT result FROM world_native_pet_item_ops WHERE operation_key=%s AND server_scope=%s" % [Mysql.sql_text(entry.key),Mysql.sql_text(authority.scope)])
		if saved.has("error"): entry.due = now+1000; return {"error":"database_unavailable"}
		cancel(entry)
		return {"backend":"godot","replayed":not saved.rows.is_empty(),"cancelled":saved.rows.is_empty()}
	if entry.room.get("mutating",false): entry.due = now+50; return {"error":"room_mutation_busy"}
	entry.room.mutating = true
	if (await database.begin()).has("error"): entry.room.mutating = false; entry.due = now+1000; return {"error":"database_unavailable"}
	var result := await mutate(entry)
	if result.has("error") or not current(entry):
		await database.rollback(); entry.room.mutating = false
		var reason := str(result.get("error","pet_changed_during_feeding"))
		if reason in ["pet_not_in_room","pet_food_no_longer_available","invalid_pet_food_state","pet_changed_during_feeding","account_unavailable"]:
			cancel(entry); return {"backend":"godot","cancelled":true,"reason":reason}
		entry.due = now+1000; return result
	var committed: Dictionary = await database.commit(); entry.room.mutating = false
	if committed.has("error"):
		authority.invalidate(int(entry.room.id)); entry.due = now+1000; return {"error":"database_commit_uncertain"}
	release(entry); pending.erase(entry)
	if result.get("replayed",false): return result
	apply(entry,result)
	if result.get("consumed",false):
		var following: Dictionary = entry.duplicate(); following.key = Crypto.new().generate_random_bytes(16).hex_encode(); following.phase = "bite"; following.due = now+1000
		following.erase("policy"); following.erase("context"); pending.append(following)
	elif entry.kind == "pet_drink":
		var following: Dictionary = entry.duplicate(); following.phase = "clear"; following.due = int(entry.entered)+500; pending.append(following)
	return result
func mutate(entry: Dictionary) -> Dictionary:
	var selected: Dictionary = await database.query("SELECT result FROM world_native_pet_item_ops WHERE operation_key=%s AND server_scope=%s FOR UPDATE" % [Mysql.sql_text(entry.key),Mysql.sql_text(authority.scope)])
	if selected.has("error"): return {"error":"database_unavailable"}
	if not selected.rows.is_empty(): return {"backend":"godot","replayed":true}
	selected = await database.query("SELECT user_id FROM items WHERE id=%d" % int(entry.item))
	if selected.has("error"): return {"error":"database_unavailable"}
	if selected.rows.is_empty(): return {"error":"pet_food_no_longer_available"}
	var owners: Array = [int(entry.owner)]; var item_owner := int(selected.rows[0].user_id)
	if not owners.has(item_owner): owners.append(item_owner)
	# Depletion also lowers every pet standing on this surface. Lock those
	# owners before updating their saved heights in the same transaction.
	var cached: Dictionary = authority.cached_item(entry.room,int(entry.item))
	if not cached.is_empty():
		var cells := Furniture.cells(cached,Vector2i(int(cached.x),int(cached.y)),int(cached.rot))
		for actor in entry.room.inhabitants.values():
			if simulation.active(entry.room,actor) and cells.has(actor.at) and not owners.has(int(actor.view.owner_id)): owners.append(int(actor.view.owner_id))
	owners.sort()
	for owner in owners:
		var account: Dictionary = await authority.catalog.account(owner,true)
		if account.has("error"): return account
	selected = await database.query("SELECT users FROM rooms WHERE id=%d FOR UPDATE" % int(entry.room.id))
	if selected.has("error"): return {"error":"database_unavailable"}
	if selected.rows.is_empty() or int(selected.rows[0].users) != 0 or not await authority.owns(int(entry.room.id)): return {"error":"room_authority_not_migrated"}
	selected = await database.query("SELECT user_id,room_id FROM users_pets WHERE id=%d FOR UPDATE" % int(entry.pet))
	if selected.has("error"): return {"error":"database_unavailable"}
	if selected.rows.is_empty() or int(selected.rows[0].user_id) != int(entry.owner) or int(selected.rows[0].room_id) != int(entry.room.id): return {"error":"pet_not_in_room"}
	selected = await database.query("SELECT i.user_id,i.room_id,i.item_id,i.extra_data,b.interaction_type,b.interaction_modes_count FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.id=%d FOR UPDATE OF i" % int(entry.item))
	if selected.has("error"): return {"error":"database_unavailable"}
	if selected.rows.is_empty(): return {"error":"pet_food_no_longer_available"}
	var item: Dictionary = selected.rows[0]
	if int(item.user_id) != item_owner or int(item.room_id) != int(entry.room.id) or int(item.item_id) != int(entry.base) or str(item.interaction_type) != entry.kind: return {"error":"pet_food_no_longer_available"}
	var state: Dictionary = entry.actor.pet_state.duplicate(true)
	if entry.phase == "start":
		if not entry.has("policy"):
			if entry.kind == "pet_drink": state.thirst = Numeric.bounded_add(int(state.thirst),-75,100)
			entry.context = simulation.context(entry.room,entry.actor)
			entry.policy = Cycle.cycle(state,entry.actor.at != entry.actor.goal and bool(state.can_walk),int(entry.get("cycle_at",simulation.clock_seconds.call())),entry.context,simulation.choose)
		state = entry.policy.state.duplicate(true)
	var amount := 75 if entry.kind == "pet_drink" else 0
	var name := "PetFeeding"
	var result := {"backend":"godot","petId":int(entry.pet),"itemId":int(entry.item),"kind":str(entry.kind),"state":state,"food_state":str(item.extra_data),"consumed":false,"removed":false,"awards":[]}
	if entry.kind == "pet_food":
		var value := "0" if str(item.extra_data).is_empty() else str(item.extra_data)
		var bite := Rules.bite(state,value,int(item.interaction_modes_count),int(entry.actor.view.species))
		if bite.has("error"): return bite
		result.merge(bite,true); state = bite.state; amount = int(bite.amount); name = str(bite.get("award","PetFeeding"))
		if result.removed:
			var removed := stage_removal(entry)
			if removed.has("error"): return removed
			result.merge(removed,true)
			for height in result._pet_heights.values():
				var checked: Dictionary = await database.query("SELECT user_id,room_id FROM users_pets WHERE id=%d FOR UPDATE" % int(height.id))
				if checked.has("error"): return {"error":"database_unavailable"}
				if checked.rows.is_empty() or int(checked.rows[0].user_id) != int(height.owner) or int(checked.rows[0].room_id) != int(entry.room.id): return {"error":"pet_changed_during_feeding"}
			selected = await database.query("DELETE FROM items WHERE id=%d AND room_id=%d AND item_id=%d" % [int(entry.item),int(entry.room.id),int(entry.base)])
		else: selected = await database.query("UPDATE items SET extra_data=%s WHERE id=%d AND room_id=%d" % [Mysql.sql_text(str(result.food_state)),int(entry.item),int(entry.room.id)])
		if selected.has("error"): return {"error":"database_unavailable"}
	var saved_z := float(entry.actor.z)
	if result.removed and result._pet_heights.has(int(entry.pet)): saved_z = float(result._pet_heights[int(entry.pet)].z)
	selected = await database.query("UPDATE users_pets SET energy=%d,happiness=%d,hunger=%d,thirst=%d,x=%d,y=%d,z=%.17f,rot=%d WHERE id=%d AND room_id=%d" % [int(state.energy),int(state.happiness),int(state.hunger),int(state.thirst),entry.actor.at.x,entry.actor.at.y,saved_z,int(entry.actor.direction),int(entry.pet),int(entry.room.id)])
	if selected.has("error"): return {"error":"database_unavailable"}
	if result.removed:
		for height in result._pet_heights.values():
			if int(height.id) == int(entry.pet): continue
			selected = await database.query("UPDATE users_pets SET z=%.17f WHERE id=%d AND room_id=%d" % [float(height.z),int(height.id),int(entry.room.id)])
			if selected.has("error"): return {"error":"database_unavailable"}
	if amount > 0 and int(companions.care.online_peer.call(int(entry.owner))) > 0:
		var award: Dictionary = await companions.care.awards.progress(int(entry.owner),name,amount)
		if award.has("error"): return award
		if not award.get("unchanged",false): result.awards.append(award)
	result.amount = amount
	result.stats = {"energy":int(state.energy),"happiness":int(state.happiness),"hunger":int(state.hunger),"thirst":int(state.thirst)}
	var receipt := result.duplicate()
	for key in result.keys():
		if str(key).begins_with("_"): receipt.erase(key)
	selected = await database.query("INSERT INTO world_native_pet_item_ops(operation_key,server_scope,kind,pet_id,item_id,user_id,result,created_at) VALUES(%s,%s,%s,%d,%d,%d,%s,%d)" % [Mysql.sql_text(entry.key),Mysql.sql_text(authority.scope),Mysql.sql_text("food" if entry.kind == "pet_food" else "drink"),int(entry.pet),int(entry.item),int(entry.owner),Mysql.sql_text(JSON.stringify(receipt)),int(Time.get_unix_time_from_system())])
	return {"error":"database_unavailable"} if selected.has("error") else result
func stage_removal(entry: Dictionary) -> Dictionary:
	var items: Array = entry.room.payload.furniture.filter(func(item):return int(item.id) != int(entry.item))
	var geometry = Geometry.new()
	if not geometry.parse(str(entry.room.payload.heightmap),entry.room.geometry.door,entry.room.geometry.door_direction): return {"error":"room_model_missing"}
	for key in ["walkthrough","diagonal","max_step","allow_falling","max_path_ms"]: geometry.set(key,entry.room.geometry.get(key))
	var built := Furniture.rebuild(geometry,items)
	if built.has("error"): return built
	var original: Dictionary = authority.cached_item(entry.room,int(entry.item))
	var heights := {}; var affected := Furniture.cells(original,Vector2i(int(original.x),int(original.y)),int(original.rot))
	for actor in entry.room.inhabitants.values():
		if not simulation.active(entry.room,actor) or not affected.has(actor.at): continue
		var surface: Dictionary = built.surfaces.get(actor.at,{})
		var height := float(geometry.tiles[actor.at].stack) if surface.is_empty() else float(surface.z)+(0.0 if surface.sit else float(surface.height))
		heights[int(actor.view.entityId)] = {"id":int(actor.view.entityId),"owner":int(actor.view.owner_id),"z":height}
	return {"_pet_heights":heights,"_items":items,"_geometry":geometry,"_surfaces":built.surfaces,"_affected":Furniture.cells(original,Vector2i(int(original.x),int(original.y)),int(original.rot)),"_item_owner":int(original.user_id)}
func apply(entry: Dictionary, result: Dictionary) -> void:
	if result.removed:
		entry.room.payload.furniture = result._items; entry.room.geometry = result._geometry; entry.room.surfaces = result._surfaces
		authority.runtime.index_pressure(entry.room); authority.runtime.refresh_occupancy(entry.room)
		authority.runtime.emit_room(int(entry.room.id),"rooms.item",{"itemId":int(entry.item),"ownerId":int(result._item_owner),"removed":true,"consumed":true})
	else:
		var item: Dictionary = authority.cached_item(entry.room,int(entry.item))
		if not item.is_empty() and entry.kind == "pet_food": simulation.toys.publish(entry.room,item,str(result.food_state),true)
	if entry.phase == "start":
		var policy: Dictionary = entry.policy.duplicate(true)
		simulation.apply_cycle(entry.room,entry.actor,policy,entry.context,float(entry.get("cycle_now",Time.get_ticks_msec()/1000.0)))
	# PetEatAction runs after the reserved Pet.cycle, including its goal/effect
	# callbacks. Its canWalk=false must win over that cycle's food search.
	if entry.phase != "start" or entry.kind == "pet_food":
		entry.actor.pet_state = result.state; entry.actor.can_walk = bool(result.state.can_walk)
	action(entry.room,entry.actor)
	if result.removed: authority.inventory.refresh_actors(entry.room,result._affected)
	authority.runtime.emit_room(int(entry.room.id),"rooms.pet_care",{"petId":int(entry.pet),"stats":result.stats,"experienceGained":0,"levelUp":false,"feeding":str(result.kind),"consumed":bool(result.consumed),"removed":bool(result.removed),"itemId":int(entry.item)})
	for award in result.awards: companions.care.awarded.emit(int(award.userId),award)
