extends RefCounted
## Transaction participant for ordinary chat-addressed pet commands. The chat
## service owns BEGIN/COMMIT and freezes this room while staging effects.
const Rules = preload("res://pet_command_rules.gd")
const Numeric = preload("res://pet_rules.gd")
const Geometry = preload("res://room_geometry.gd")
var companions
var authority
var database
func _init(service): companions = service; authority = service.authority; database = service.database
static func words(message: String) -> PackedStringArray:
	var parts := message.split(" ",true)
	while not parts.is_empty() and parts[-1].is_empty(): parts.remove_at(parts.size()-1)
	return parts
func candidate(room: Dictionary, message: String) -> bool:
	var parts := words(message)
	if parts.size() < 2: return false
	return room.get("inhabitants",{}).values().any(func(actor):return int(actor.get("unit_type",0)) == 2 and str(actor.get("name","")).nocasecmp_to(parts[0]) == 0)
func stage(room: Dictionary, uid: int, message: String) -> Dictionary:
	var entries: Array = []; var parts := words(message)
	if parts.size() < 2: return {"entries":entries}
	var text := " ".join(Array(parts).slice(1))
	for actor in room.get("inhabitants",{}).values():
		if int(actor.get("unit_type",0)) != 2 or str(actor.get("name","")).nocasecmp_to(parts[0]) != 0: continue
		var owner := int(actor.view.get("owner_id",0))
		var mappings: Dictionary = await database.query("SELECT d.* FROM pet_commands c JOIN pet_commands_data d ON d.command_id=c.command_id WHERE c.pet_id=%d ORDER BY d.command_id" % int(actor.view.get("species",-1)))
		if mappings.has("error"): return {"error":"database_unavailable"}
		var matches: Array = mappings.rows.filter(func(command):return str(command.text).nocasecmp_to(text) == 0)
		if matches.is_empty(): continue
		if not companions.simulation.active(room,actor): return {"error":"pet_command_authority_pending"}
		if actor.get("pet_feed_pending",false): return {"error":"pet_interaction_pending"}
		var command: Dictionary = matches[0]
		if not Rules.supported(int(command.command_id)): return {"error":"pet_command_variant_pending"}
		# The installed handler allows every room participant, including visitors,
		# to command a pet. Ownership still guards the underlying SQL identity.
		if owner != uid:
			var account: Dictionary = await authority.catalog.account(owner,true)
			if account.has("error"): return account
		var selected: Dictionary = await database.query("SELECT * FROM users_pets WHERE id=%d FOR UPDATE" % int(actor.view.entityId))
		if selected.has("error"): return {"error":"database_unavailable"}
		if selected.rows.is_empty(): return {"error":"pet_not_found"}
		var row: Dictionary = selected.rows[0]
		if int(row.room_id) != int(room.id) or int(row.user_id) != owner or int(row.type) != int(actor.view.species): return {"error":"pet_not_in_room"}
		row = companions.simulation.overlay(row,actor)
		var state: Dictionary = actor.pet_state.duplicate(true)
		var result: Dictionary
		if int(command.required_level) > int(state.level):
			result = {"state":state,"events":[{"kind":"vocal","type":"UNKNOWN_COMMAND"}],"rewarded":false,"disobeyed":false}
		else:
			var delta := Numeric.java_int(int(state.level)-int(command.required_level))
			var bound := Numeric.java_int((2 if delta <= 0 else delta)+2)
			if bound <= 0: return {"error":"invalid_pet_command_definition"}
			var person: Dictionary = room.actors[uid]
			var target: Vector2i = person.at+Geometry.DIRECTIONS[posmod(int(person.direction),8)]
			var context := {"height":float(room.geometry.tiles[actor.at].stack),"target":[target.x,target.y],"now":Numeric.java_int(int(companions.simulation.clock_seconds.call()))}
			result = Rules.evaluate(state,command,row,context,int(companions.simulation.choose.call(bound)))
		var awards: Array = []
		if result.rewarded:
			var stats: Dictionary = result.stats
			var saved: Dictionary = await database.query("UPDATE users_pets SET experience=%d,energy=%d,happiness=%d,hunger=%d,thirst=%d,x=%d,y=%d,z=%.17f,rot=%d WHERE id=%d AND room_id=%d" % [int(stats.experience),int(stats.energy),int(stats.happiness),int(state.hunger),int(state.thirst),int(actor.at.x),int(actor.at.y),float(actor.z),int(actor.direction),int(row.id),int(room.id)])
			if saved.has("error"): return {"error":"database_unavailable"}
			if stats.level_up and int(companions.care.online_peer.call(owner)) > 0:
				var award: Dictionary = await companions.care.awards.progress(owner,"PetLevelUp")
				if award.has("error"): return award
				if not award.get("unchanged",false): awards.append(award)
		# Consume original vocal selections between commands, not later during
		# publication; otherwise two same-named pets receive different RNG draws.
		for effect in result.events:
			if effect.kind != "vocal": continue
			var available: Array = companions.simulation.context(room,actor).get("vocals",{}).get(str(effect.type),[])
			effect.message = "" if available.is_empty() else str(available[int(companions.simulation.choose.call(available.size()))])
		entries.append({"actor":actor,"result":result,"awards":awards,"commandId":int(command.command_id)})
	return {"entries":entries}
func publish(room: Dictionary, entries: Array) -> void:
	var sim = companions.simulation
	for entry in entries:
		var actor: Dictionary = entry.actor
		if not is_same(room.inhabitants.get(int(actor.id)),actor): continue
		var result: Dictionary = entry.result
		actor.pet_state = result.state; actor.pet_level = int(result.state.level); actor.can_walk = bool(result.state.can_walk)
		for effect in result.events:
			if effect.kind == "stop": sim.set_goal(room,actor,actor.at); actor.moving = false
			elif effect.kind == "here": sim.set_goal(room,actor,Vector2i(int(effect.x),int(effect.y)))
			elif effect.kind == "vocal": sim.say(room,actor,str(effect.get("message","")))
		actor.posture = "lay" if result.state.statuses.has("LAY") else "sit" if result.state.statuses.has("SIT") else "stand"
		actor.posture_height = float(result.state.statuses.get("LAY",0)) if actor.posture == "lay" else float(result.state.statuses.get("SIT",0)) if actor.posture == "sit" else 0.0
		actor.view.petGesture = str(result.state.statuses.get("GESTURE","")); actor.pet_visual_dirty = true
		authority.runtime.emit_room(int(room.id),"rooms.moved",{"units":[authority.runtime.movement(actor,actor.at,false)],"stepSeconds":authority.runtime.STEP_SECONDS})
		if result.rewarded:
			var stats: Dictionary = result.stats.duplicate()
			stats.hunger = int(result.state.hunger); stats.thirst = int(result.state.thirst)
			authority.runtime.emit_room(int(room.id),"rooms.pet_care",{"petId":int(actor.view.entityId),"stats":stats,"experienceGained":int(stats.experience_gained),"levelUp":bool(stats.level_up),"commandId":int(entry.commandId)})
		for award in entry.awards: companions.care.awarded.emit(int(award.userId),award)
