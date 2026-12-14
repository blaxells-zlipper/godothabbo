extends RefCounted
## Native room AFK clock. Departure is serialized by the server's request worker.
const Rules = preload("res://room_activity_rules.gd")
signal wired_event(room: int, uid: int, trigger: String)
var authority
var automatic := false
var ignore_wired_idle := false
var settings_ready := false
var pending: Dictionary = {}
var exit_allowed: Callable

func _init(rooms):
	authority = rooms
	rooms.runtime.cycle.connect(tick)
	rooms.runtime.idle_changed.connect(func(room,uid,value):wired_event.emit(room,uid,"idles" if value else "unidles"))

func configure() -> Dictionary:
	if settings_ready: return {"ready":true}
	var result: Dictionary = await authority.database.query("SELECT `key`,value FROM emulator_settings WHERE `key` IN ('hotel.rooms.auto.idle','hotel.roomuser.idle.not_dancing.ignore.wired_idle')")
	if result.has("error"): return {"error":"database_unavailable"}
	var values := {}
	for row in result.rows:
		if values.has(str(row.key)): return {"error":"activity_configuration_ambiguous"}
		values[str(row.key)] = str(row.value)
	automatic = Rules.boolean(str(values.get("hotel.rooms.auto.idle","0")))
	ignore_wired_idle = Rules.boolean(str(values.get("hotel.roomuser.idle.not_dancing.ignore.wired_idle","0")))
	settings_ready = true
	return {"ready":true}

static func owner(room: Dictionary, actor: Dictionary) -> bool:
	return int(room.payload.get("ownerId",0)) == int(actor.id) or bool(actor.get("idle_owner_permission",false))

func tick(id: int, _odd: bool) -> void:
	if not automatic: return
	var room: Dictionary = authority.runtime.rooms[id]
	for actor in room.actors.values():
		var result := Rules.advance(int(actor.get("idle_timer",0)),int(actor.get("dance",0)),true,owner(room,actor))
		actor.idle_timer = int(result.timer)
		if result.idled:
			actor.idle = true
			authority.runtime.emit_room(id,"rooms.idle",{"userId":int(actor.id),"idle":true})
			if not ignore_wired_idle: wired_event.emit(id,int(actor.id),"idles")
		if result.kick and not pending.has(int(actor.id)) and (not exit_allowed.is_valid() or exit_allowed.call(room,actor)):
			pending[int(actor.id)] = {"uid":int(actor.id),"peer":int(actor.peer),"room":room,"actor":actor}

func valid(entry: Dictionary) -> bool:
	var runtime = authority.runtime
	var member: Dictionary = runtime.membership.get(int(entry.uid),{})
	return int(member.get("peer",-1)) == int(entry.peer) and int(member.get("room",0)) == int(entry.room.id) and is_same(runtime.rooms.get(int(entry.room.id)),entry.room) and is_same(entry.room.actors.get(int(entry.uid)),entry.actor) and Rules.idle(int(entry.actor.get("idle_timer",0))) and int(entry.actor.idle_timer) >= Rules.KICK_CYCLES and not owner(entry.room,entry.actor)

func next_expiry() -> Dictionary:
	for uid in pending.keys():
		var entry: Dictionary = pending[uid]
		if not valid(entry): pending.erase(uid); continue
		if entry.room.get("mutating",false): continue
		pending.erase(uid)
		return entry
	return {}
