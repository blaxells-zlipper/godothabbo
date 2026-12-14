extends RefCounted
## Original single-occupant gym equipment. Movement stays synchronous; SQL
## achievement callbacks use the server's sole transaction worker.
const Receipts = preload("res://native_receipts.gd")
var authority;var progression;var receipts
var configured := false
var settings := {}
var occupants := {}
var pending: Array = []
var clock: Callable = func():return int(Time.get_unix_time_from_system())
func _init(rooms):
	authority = rooms;receipts = Receipts.new(rooms.database)
	rooms.runtime.cycle.connect(cycle)
	rooms.runtime.empty_cycle.connect(func(room):cycle(int(room.id),false))
	rooms.runtime.departing.connect(departing)
func now() -> int:return int(clock.call())
func configure() -> Dictionary:
	if configured:return {}
	var rows: Dictionary = await authority.database.query("SELECT `key`,value FROM emulator_settings WHERE `key` LIKE 'hotel.furni.gym.%'")
	if rows.has("error"):return {"error":"database_unavailable"}
	var staged := {}
	for row in rows.rows:
		if staged.has(str(row.key)):return {"error":"gym_configuration_ambiguous"}
		staged[str(row.key)] = str(row.value)
	settings = staged;configured = true;return {}
func force_rotation(item: Dictionary) -> bool:return str(settings.get("hotel.furni.gym.forcerot."+str(item.item_name),"1")).to_lower() in ["1","true"]
func achievement(item: Dictionary) -> String:return str(settings.get("hotel.furni.gym.achievement."+str(item.item_name),""))
func key(room: Dictionary,id: int) -> String:return str(room.id)+":"+str(id)
func can_enter(room: Dictionary,actor: Dictionary,surface: Dictionary) -> bool:
	if str(surface.get("interaction","")) != "gym_equipment":return true
	return int(actor.get("unit_type",1)) in [1,3,4] and not occupants.has(key(room,int(surface.id)))
func enter(room: Dictionary,actor: Dictionary,item: Dictionary) -> void:
	if int(actor.get("unit_type",1)) not in [1,3,4]:return
	var id := key(room,int(item.id))
	if occupants.has(id):return
	occupants[id] = {"room":room,"actor":actor,"item":item,"started":now()}
	if force_rotation(item):
		actor.direction = int(item.rot);actor.head_direction = actor.direction;actor.can_rotate = false;actor.gym_rotation = id
func reset(entry: Dictionary,clear_effect := true) -> void:
	var room: Dictionary = entry.room;var actor: Dictionary = entry.actor;var item: Dictionary = entry.item
	var id := key(room,int(item.id));occupants.erase(id)
	if str(actor.get("gym_rotation","")) == id:actor.erase("gym_rotation");actor.can_rotate = true
	if clear_effect:authority.walk_effects.give(room,actor,0)
	var current: Dictionary = authority.cached_item(room,int(item.id))
	if not current.is_empty():current.extra_data = "0"
	if is_same(authority.runtime.rooms.get(int(room.id)),room):authority.runtime.emit_room(int(room.id),"rooms.furniture",{"itemId":int(item.id),"state":"0"})
func leave(room: Dictionary,actor: Dictionary,item: Dictionary) -> void:
	var entry: Dictionary = occupants.get(key(room,int(item.id)),{})
	if not entry.is_empty() and is_same(entry.actor,actor):reset(entry)
func retire(room: Dictionary) -> void:
	for entry in occupants.values().duplicate():
		if is_same(entry.room,room):reset(entry,false)

func departing(room: Dictionary,actor: Dictionary) -> void:
	for entry in occupants.values().duplicate():
		if is_same(entry.room,room) and is_same(entry.actor,actor):reset(entry)
func item_changed(room: Dictionary,former: Dictionary,item: Dictionary) -> void:
	var entry: Dictionary = occupants.get(key(room,int(former.get("id",0))),{})
	if entry.is_empty():return
	if int(item.get("room_id",0)) == 0 or int(item.x) != int(former.x) or int(item.y) != int(former.y):reset(entry)
	else:
		entry.item = item
		if force_rotation(item):
			entry.actor.direction = int(item.rot);entry.actor.head_direction = int(item.rot)
			authority.runtime.emit_room(int(room.id),"rooms.moved",{"units":[authority.runtime.movement(entry.actor,entry.actor.at,bool(entry.actor.moving))],"stepSeconds":authority.runtime.STEP_SECONDS})
func cycle(id: int,_odd: bool) -> void:
	for entry in occupants.values().duplicate():
		if int(entry.room.id) != id:continue
		var actor: Dictionary = entry.actor;var room: Dictionary = entry.room
		var item: Dictionary = authority.cached_item(room,int(entry.item.id))
		var current: Dictionary = room.actors.get(int(actor.id),room.inhabitants.get(int(actor.id),{}))
		var cells := preload("res://room_furniture.gd").cells(item,Vector2i(int(item.get("x",0)),int(item.get("y",0))),int(item.get("rot",0))) if not item.is_empty() else []
		if not is_same(current,actor) or not cells.has(actor.at):
			# A trusted teleport/companion removal can bypass an ordinary step.
			var value := int(entry.item.get("effect_id_female" if str(actor.gender) == "F" else "effect_id_male",0))
			reset(entry,authority.walk_effects.effect(actor) == value);continue
		if int(actor.get("unit_type",1)) != 1 or now()-int(entry.started) < 120:continue
		var name := achievement(item);entry.started = now()
		if name.is_empty() or progression == null or not progression.enabled:continue
		var member: Dictionary = authority.runtime.membership.get(int(actor.id),{})
		if int(member.get("room",0)) != id or int(member.get("peer",0)) != int(actor.peer):continue
		var identity := {"room":id,"item":int(item.id),"session":int(member.generation),"stamp":now(),"name":name}
		pending.append({"uid":int(actor.id),"peer":int(actor.peer),"room":room,"actor":actor,"member":member.duplicate(),"identity":identity,"request":"native-gym-"+(JSON.stringify(identity)+":"+str(actor.id)).sha256_text().substr(0,64)})
func needs_work() -> bool:return not pending.is_empty()
func current(entry: Dictionary) -> bool:return authority.runtime.membership.get(int(entry.uid),{}) == entry.member and is_same(authority.runtime.rooms.get(int(entry.room.id)),entry.room) and is_same(entry.room.actors.get(int(entry.uid)),entry.actor)
func abort(error := "database_unavailable") -> Dictionary:
	await authority.database.rollback();return {"error":error}
func step() -> Dictionary:
	if pending.is_empty():return {}
	var entry: Dictionary = pending.pop_front()
	if not current(entry):return {"retired":true}
	if progression == null or not progression.enabled:return {"disabled":true}
	var db = authority.database
	if (await db.begin()).has("error"):return {"error":"database_unavailable"}
	var account: Dictionary = await progression.moderation.account(int(entry.uid),true)
	if account.has("error"):return await abort(str(account.error))
	var previous: Dictionary = await receipts.lookup(int(entry.uid),str(entry.request),"gym.progress",entry.identity)
	if previous.has("error"):return await abort(str(previous.error))
	var result: Dictionary = previous.get("receipt",{})
	if result.is_empty():
		var award: Dictionary = await progression.awards.progress(int(entry.uid),str(entry.identity.name))
		if award.has("error"):return await abort(str(award.error))
		result = {"backend":"godot","awards":[award]}
		if (await receipts.save(int(entry.uid),str(entry.request),"gym.progress",entry.identity,result)).has("error"):return await abort()
	if not current(entry):return await abort("room_session_required")
	if (await db.commit()).has("error"):
		authority.invalidate(int(entry.room.id));return {"error":"database_commit_uncertain"}
	await progression.publish(int(entry.uid),result.awards)
	return result
