extends RefCounted
## Placed horses retain their ordinary pet identity. RPG mounts keep their
## separate actor clock, ownership policy, height and persistent authority.
const Runtime = preload("res://room_runtime.gd")
const Geometry = preload("res://room_geometry.gd")
const Mysql = preload("res://mysql.gd")
const Numeric = preload("res://pet_rules.gd")
var companions
var authority
var database
var enabled := false
var pending: Dictionary = {}
var mounted: Dictionary = {}
var clock_seconds: Callable = func():return int(Time.get_unix_time_from_system())
func _init(service):
	companions = service;authority = service.authority;database = service.database
	authority.runtime.cycle.connect(func(id,_odd):tick(authority.runtime.rooms[id],Time.get_ticks_msec()/1000.0))
	authority.runtime.departing.connect(depart)
func available(room: Dictionary) -> bool:return enabled and companions.transfers.available(room)
func rideable(actor: Dictionary) -> bool:return actor.get("pet_transfer_managed",false) and not actor.get("mount_managed",false) and int(actor.get("view",{}).get("species",-1)) == 15
static func first_neighbor(room: Dictionary, at: Vector2i) -> Variant:
	for direction in 8:
		var next: Vector2i = at+Geometry.DIRECTIONS[direction];var tile: Dictionary = room.geometry.tiles.get(next,{})
		if not tile.is_empty() and int(tile.state) == Geometry.State.OPEN:return next
	return null
func current(entry: Dictionary) -> bool:
	return companions.transfers.valid(int(entry.uid),int(entry.peer),entry.member,entry.room) and is_same(entry.room.actors.get(int(entry.uid)),entry.actor) and is_same(entry.room.inhabitants.get(int(entry.pet.id)),entry.pet)
func request(uid: int, peer: int, params: Dictionary) -> Dictionary:
	if not authority.valid_id(params.get("petId")):return {"error":"invalid_pet"}
	var member: Dictionary = authority.runtime.membership.get(uid,{}).duplicate()
	if int(member.get("peer",-1)) != peer:return {"error":"room_session_required"}
	var room: Dictionary = authority.runtime.rooms.get(int(member.room),{})
	if not available(room):return {"error":"pet_riding_authority_pending"}
	if room.get("mutating",false):return {"error":"room_mutation_busy"}
	var pet: Dictionary = room.inhabitants.get(preload("res://room_actor_identity.gd").key(int(params.petId),true),{})
	if not rideable(pet):return {"error":"ordinary_horse_required"}
	if mounted.has(uid):detach(uid);return {"backend":"godot","mounted":false}
	if pending.has(uid):return {"backend":"godot","pending":true}
	if pet.get("ordinary_ridden",false) or pending.values().any(func(entry):return is_same(entry.pet,pet)):return {"error":"horse_rider_pending"}
	if int(pet.view.owner_id) != uid and not pet.view.get("publicRide",false):return {"error":"horse_private"}
	var actor: Dictionary = room.actors[uid]
	if actor.get("mount_managed",false):return {"error":"pet_managed_by_mount"}
	var goal: Variant = first_neighbor(room,pet.at)
	if goal == null:return {"backend":"godot","unchanged":true}
	var walked: Dictionary = authority.runtime.walk(uid,peer,{"x":goal.x,"y":goal.y})
	freeze(pet)
	if not walked.get("accepted",false):actor.goal = actor.at;return {"backend":"godot","unchanged":true}
	pending[uid] = {"uid":uid,"peer":peer,"member":member,"room":room,"actor":actor,"pet":pet,"goal":goal,"due":0.0}
	return {"backend":"godot","pending":true}
func freeze(pet: Dictionary) -> void:
	pet.pet_state.walk_timeout = Numeric.java_int(int(clock_seconds.call())+3)
	pet.route.clear();pet.goal = pet.at;pet.moving = false
func poll_pending(now: float, room_filter: Dictionary = {}) -> void:
	for uid in pending.keys():
		var entry: Dictionary = pending[uid]
		if not room_filter.is_empty() and not is_same(entry.room,room_filter):continue
		if entry.room.get("mutating",false) or now < float(entry.due):continue
		if not current(entry) or entry.actor.goal != entry.goal or entry.pet.get("ordinary_ridden",false):
			pending.erase(uid);result_event(entry,false,true);continue
		if Vector2(entry.actor.at).distance_to(Vector2(entry.pet.at)) <= 1.0:
			pending.erase(uid);attach(entry)
		else:
			entry.due = now+.5
			freeze(entry.pet)
			var walked: Dictionary = authority.runtime.walk(int(uid),int(entry.peer),{"x":entry.goal.x,"y":entry.goal.y})
			if not walked.get("accepted",false):entry.actor.goal = entry.actor.at
func tick(room: Dictionary, now: float) -> void:
	if pending.is_empty() and mounted.is_empty():return
	poll_pending(now,room)
	for uid in mounted.keys():
		var entry: Dictionary = mounted[uid]
		if not is_same(entry.room,room):continue
		if not current(entry):detach(int(uid),true);continue
		var actor: Dictionary = entry.actor;var pet: Dictionary = entry.pet
		var previous: Vector2i = actor.at;var pet_previous: Vector2i = pet.at
		var actor_z := float(actor.z);var pet_z := float(pet.z);var direction := int(pet.direction)
		# Ordinary horses use Room's 500ms clock and an exact +1.0 offset.
		# Remove the offset before the ground step, then restore both endpoints.
		actor.z = float(pet.z)
		var changed: Dictionary = authority.runtime.step_actor(room,actor)
		pet.at = actor.at;pet.goal = actor.goal;pet.z = actor.z;pet.direction = actor.direction;pet.moving = actor.moving
		actor.z = float(pet.z)+1.0
		companions.simulation.cycle(room,pet,now)
		if not changed.is_empty() or previous != actor.at or pet_previous != pet.at or actor_z != float(actor.z) or pet_z != float(pet.z) or direction != int(pet.direction):
			publish_pair(entry,previous,pet_previous,bool(actor.moving),actor_z,pet_z)
			companions.simulation.mark(room,now)
	authority.runtime.refresh_occupancy(room,now)
func attach(entry: Dictionary) -> void:
	var actor: Dictionary = entry.actor;var pet: Dictionary = entry.pet
	actor.route.clear();actor.at = pet.at;actor.goal = pet.at;actor.z = float(pet.z)+1.0;actor.direction = pet.direction;actor.head_direction = pet.direction;actor.moving = false
	actor.ordinary_mount = int(pet.id);actor.view = actor.get("view",{})
	actor.view.mounted = true;actor.view.mountUnit = int(pet.id);actor.view.effect = 77
	actor.view.mountKind = "ordinary";pet.view.mountKind = "ordinary"
	pet.ordinary_ridden = true;pet.view.riding = true;pet.view.riderId = int(entry.uid);pet.pet_state.task = "RIDE"
	mounted[int(entry.uid)] = entry
	publish_pair(entry,actor.at,pet.at,false,float(actor.z),float(pet.z));publish_pet(entry.room,pet)
	authority.runtime.emit_room(int(entry.room.id),"rooms.effect",{"userId":int(entry.uid),"effect":77})
	result_event(entry,true)
func publish_pair(entry: Dictionary, previous: Vector2i, pet_previous: Vector2i, moving: bool, actor_z: float, pet_z: float) -> void:
	var rider := Runtime.movement(entry.actor,previous,moving);var horse := Runtime.movement(entry.pet,pet_previous,moving)
	rider.fromZ = actor_z;horse.fromZ = pet_z
	authority.runtime.emit_room(int(entry.room.id),"rooms.moved",{"units":[rider,horse],"stepSeconds":Runtime.STEP_SECONDS})
func publish_pet(room: Dictionary, pet: Dictionary) -> void:
	authority.runtime.emit_room(int(room.id),"rooms.pet_care",{"petId":int(pet.view.entityId),"stats":{"physical_saddle":bool(pet.view.get("saddle",false)),"rider_id":int(pet.view.get("riderId",0)),"public_riding":1 if pet.view.get("publicRide",false) else 0},"experienceGained":0,"levelUp":false})
func result_event(entry: Dictionary, value: bool, cancelled := false) -> void:
	if not is_same(authority.runtime.rooms.get(int(entry.room.id)),entry.room):return
	if authority.runtime.membership.get(int(entry.uid),{}) != entry.member:return
	authority.runtime.emit_to(int(entry.room.id),int(entry.peer),"rooms.pet_ride_result",{"petId":int(entry.pet.view.entityId),"mounted":value,"cancelled":cancelled})
func detach(uid: int, removing := false) -> void:
	if not mounted.has(uid):return
	var entry: Dictionary = mounted[uid];mounted.erase(uid)
	var pet: Dictionary = entry.pet;var actor: Dictionary = entry.actor
	pet.erase("ordinary_ridden");pet.view.riding = false;pet.view.erase("riderId");pet.pet_state.task = "FREE"
	actor.erase("ordinary_mount");actor.view.mounted = false;actor.view.erase("mountUnit");actor.view.effect = 0
	actor.view.erase("mountKind");pet.view.erase("mountKind")
	actor.z = float(pet.z);actor.route.clear();actor.goal = actor.at;actor.moving = false
	if not is_same(authority.runtime.rooms.get(int(entry.room.id)),entry.room):return
	if not removing and current(entry):
		var goal: Variant = first_neighbor(entry.room,actor.at)
		if goal != null:
			var walked: Dictionary = authority.runtime.walk(uid,int(entry.peer),{"x":goal.x,"y":goal.y})
			if not walked.get("accepted",false):actor.goal = actor.at
	publish_pair(entry,actor.at,pet.at,false,float(actor.z),float(pet.z));publish_pet(entry.room,pet)
	authority.runtime.emit_room(int(entry.room.id),"rooms.effect",{"userId":uid,"effect":0})
	result_event(entry,false)
func depart(_room: Dictionary, actor: Dictionary) -> void:
	var uid := int(actor.id);pending.erase(uid)
	if mounted.has(uid):detach(uid,true)
func removed(room: Dictionary, pet: Dictionary) -> void:
	for uid in pending.keys():
		if is_same(pending[uid].pet,pet):
			var entry: Dictionary = pending[uid];pending.erase(uid);result_event(entry,false,true)
	for uid in mounted.keys():
		if is_same(mounted[uid].room,room) and is_same(mounted[uid].pet,pet):detach(int(uid),true)
func toggle_public(uid: int, peer: int, params: Dictionary) -> Dictionary:
	if not authority.valid_id(params.get("petId")):return {"error":"invalid_pet"}
	var member: Dictionary = authority.runtime.membership.get(uid,{}).duplicate()
	if int(member.get("peer",-1)) != peer:return {"error":"room_session_required"}
	var room: Dictionary = authority.runtime.rooms.get(int(member.room),{})
	if not available(room):return {"error":"pet_riding_authority_pending"}
	if room.get("mutating",false):return {"error":"room_mutation_busy"}
	var pet: Dictionary = room.inhabitants.get(preload("res://room_actor_identity.gd").key(int(params.petId),true),{})
	if not rideable(pet):return {"error":"ordinary_horse_required"}
	if int(pet.view.owner_id) != uid:return {"error":"pet_owner_required"}
	var entry := {"uid":uid,"peer":peer,"member":member,"room":room,"actor":room.actors[uid],"pet":pet}
	var ready: Dictionary = await companions.transfers.storage()
	if ready.has("error"):return ready
	if not current(entry):return {"error":"room_session_required"}
	room.mutating = true
	if (await database.begin()).has("error"):room.mutating = false;return {"error":"database_unavailable"}
	var result := await save_public(uid,room,pet)
	if not result.has("error") and not result.has("public"):result = {"error":"pet_riding_operation_failed"}
	if result.has("error") or not current(entry):
		await database.rollback();room.mutating = false
		return result if result.has("error") else {"error":"room_session_required"}
	var committed: Dictionary = await database.commit();room.mutating = false
	if committed.has("error"):authority.invalidate(int(room.id));return {"error":"database_commit_uncertain"}
	if not current(entry):
		if is_same(authority.runtime.rooms.get(int(room.id)),room):authority.invalidate(int(room.id))
		return {"error":"room_session_required"}
	pet.view.publicRide = result.public
	if not result.public:
		var rider := int(pet.view.get("riderId",0))
		if rider > 0 and rider != uid:detach(rider)
	publish_pet(room,pet)
	return {"backend":"godot","public":result.public}
func save_public(uid: int, room: Dictionary, pet: Dictionary) -> Dictionary:
	var account: Dictionary = await authority.catalog.account(uid,true)
	if account.has("error"):return account
	var selected: Dictionary = await database.query("SELECT users FROM rooms WHERE id=%d FOR UPDATE" % int(room.id))
	if selected.has("error"):return {"error":"database_unavailable"}
	if selected.rows.is_empty() or int(selected.rows[0].users) != 0 or not await authority.owns(int(room.id)):return {"error":"room_authority_not_migrated"}
	selected = await database.query("SELECT user_id,room_id,type,ride FROM users_pets WHERE id=%d FOR UPDATE" % int(pet.view.entityId))
	if selected.has("error"):return {"error":"database_unavailable"}
	if selected.rows.is_empty() or int(selected.rows[0].user_id) != uid or int(selected.rows[0].room_id) != int(room.id) or int(selected.rows[0].type) != 15:return {"error":"pet_not_in_room"}
	var value := str(selected.rows[0].ride) != "1"
	selected = await database.query("UPDATE users_pets SET ride='%s' WHERE id=%d AND room_id=%d" % ["1" if value else "0",int(pet.view.entityId),int(room.id)])
	return {"error":"database_unavailable"} if selected.has("error") else {"public":value}
