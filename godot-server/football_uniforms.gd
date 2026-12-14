extends RefCounted
## Football gate uniforms are temporary room appearance. Canonical SQL look
## stays intact, so a crash cannot strand an account in its temporary uniform.
const Mysql = preload("res://mysql.gd")
const Catalog = preload("res://room_catalog.gd")
const Text = preload("res://room_text.gd")
const HEAD := ["hd","hr","ha","he","ea","fa"]
const BODY := ["ch","ca","cc","cp","lg","wa","sh"]
var authority
var enabled := false
var validation_enabled := false
var validator
var looks := {}
var publishing := false
func _init(rooms):
	authority = rooms
	rooms.runtime.departing.connect(departing)
	rooms.runtime.event.connect(external_figure)
static func merge(original: String,uniform: String) -> String:
	var result: Array[String] = []
	for source in [[original,HEAD],[uniform,BODY]]:
		var bits := {}
		for part in str(source[0]).split(".",false):
			var type := str(part).get_slice("-",0)
			if type in source[1]:bits[type] = str(part).substr(type.length()+1) if str(part).contains("-") else ""
		for type in bits:result.append(str(type)+"-"+str(bits[type]))
	return ".".join(result)
static func figure_valid(value: Variant) -> bool:
	if not value is String or Text.java_length(value)>256 or value.to_utf8_buffer().has(0) or value.contains(";"):return false
	if value.is_empty():return true
	var pattern := RegEx.new();pattern.compile("^[a-z]{2,3}-[0-9]+(?:-[0-9]+)*(?:\\.[a-z]{2,3}-[0-9]+(?:-[0-9]+)*)*$")
	return pattern.search(value) != null
func validated(actor: Dictionary,figure: String) -> String:
	if not validation_enabled or validator == null:return figure
	var access: Dictionary = actor.get("footballClothing",{})
	return validator.validate(figure,str(actor.gender),int(access.get("clubUntil",0))>int(Time.get_unix_time_from_system()),access.get("owned",[]))
func publish(room: Dictionary,actor: Dictionary,figure: String) -> void:
	actor.figure = figure;publishing = true
	authority.runtime.emit_room(int(room.id),"rooms.figure",{"userId":int(actor.id),"figure":figure})
	publishing = false
func enter(room: Dictionary,actor: Dictionary,item: Dictionary) -> void:
	if not enabled or int(actor.get("unit_type",1)) != 1:return
	var uid := int(actor.id);var previous: Dictionary = looks.get(uid,{})
	if not previous.is_empty() and is_same(previous.actor,actor):
		looks.erase(uid);publish(room,actor,validated(actor,str(previous.original)));return
	var uniform := str(item.get("extra_data","")).get_slice(";",1 if str(actor.gender) == "F" else 0)
	var figure := validated(actor,merge(str(actor.figure),uniform))
	looks[uid] = {"room":room,"actor":actor,"original":str(actor.figure),"uniform":figure}
	publish(room,actor,figure)
func external_figure(_peers: Array,topic: String,data: Dictionary) -> void:
	if publishing or topic != "rooms.figure":return
	var uid := int(data.get("userId",0));var previous: Dictionary = looks.get(uid,{})
	if not previous.is_empty() and int(previous.room.id) == int(data.get("roomId",0)):looks.erase(uid)
func departing(room: Dictionary,actor: Dictionary) -> void:
	var previous: Dictionary = looks.get(int(actor.id),{})
	if previous.is_empty() or not is_same(previous.actor,actor):return
	looks.erase(int(actor.id));publish(room,actor,str(previous.original))
func retire(room: Dictionary) -> void:
	for uid in looks.keys():
		if is_same(looks[uid].room,room):looks.erase(uid)
func view(uid: int,room: Dictionary,item: Dictionary) -> Dictionary:
	var text := str(item.get("extra_data",""))
	return {"backend":"godot","footballGate":true,"itemId":int(item.id),"maleFigure":text.get_slice(";",0),"femaleFigure":text.get_slice(";",1),"canEdit":uid == int(room.payload.get("ownerId",0))}
func context(uid: int,peer: int) -> Dictionary:
	var member: Dictionary = authority.runtime.membership.get(uid,{})
	if int(member.get("peer",0)) != peer:return {}
	var room: Dictionary = authority.runtime.rooms.get(int(member.room),{})
	if room.is_empty() or not room.actors.has(uid):return {}
	return {"member":member.duplicate(),"room":room,"uid":uid,"peer":peer,"actor":room.actors[uid]}
func current(entry: Dictionary) -> bool:return authority.runtime.membership.get(int(entry.uid),{}) == entry.member and is_same(authority.runtime.rooms.get(int(entry.room.id)),entry.room) and is_same(entry.room.actors.get(int(entry.uid)),entry.actor)
func abort(room: Dictionary,error := "database_unavailable") -> Dictionary:
	await authority.database.rollback();room.mutating = false;return {"error":error}
func save(uid: int,peer: int,params: Dictionary) -> Dictionary:
	if not enabled:return {"error":"native_football_not_enabled"}
	var entry := context(uid,peer)
	if entry.is_empty():return {"error":"room_session_required"}
	if not Catalog.integer(params.get("itemId")) or int(params.itemId) <= 0 or not params.get("gender") is String or Text.java_length(str(params.gender))>16 or not figure_valid(params.get("figure")):return {"error":"invalid_football_uniform"}
	var room: Dictionary = entry.room
	if room.get("mutating",false):return {"error":"furniture_busy"}
	room.mutating = true
	if (await authority.database.begin()).has("error"):room.mutating = false;return {"error":"database_unavailable"}
	var found: Dictionary = await authority.database.query("SELECT i.id,i.extra_data,r.owner_id,r.users,b.interaction_type,u.online,u.disabled FROM items i JOIN items_base b ON b.id=i.item_id JOIN rooms r ON r.id=i.room_id JOIN users u ON u.id=%d WHERE i.id=%d AND i.room_id=%d FOR UPDATE OF i,r,u" % [uid,int(params.itemId),int(room.id)])
	if found.has("error"):return await abort(room)
	if found.rows.is_empty() or str(found.rows[0].interaction_type) != "football_gate":return await abort(room,"football_gate_required")
	var item: Dictionary = found.rows[0]
	if int(item.owner_id) != uid:return await abort(room,"room_owner_required")
	if int(item.users) != 0 or str(item.online) != "0" or str(item.disabled) != "0":return await abort(room,"account_unavailable")
	var male := str(item.extra_data).get_slice(";",0);var female := str(item.extra_data).get_slice(";",1)
	if str(params.gender).to_lower() == "f":female = str(params.figure)
	else:male = str(params.figure)
	var value := male+";"+female
	if (await authority.database.query("UPDATE items SET extra_data=%s WHERE id=%d AND room_id=%d" % [Mysql.sql_text(value),int(item.id),int(room.id)])).has("error"):return await abort(room)
	if not current(entry):return await abort(room,"room_session_required")
	var committed: Dictionary = await authority.database.commit();room.mutating = false
	if committed.has("error"):authority.invalidate(int(room.id));return {"error":"database_commit_uncertain"}
	if not is_same(authority.runtime.rooms.get(int(room.id)),room):return {"error":"room_connection_closed"}
	var cached: Dictionary = authority.cached_item(room,int(item.id))
	if cached.is_empty():authority.invalidate(int(room.id));return {"error":"furniture_changed"}
	cached.extra_data = value
	authority.runtime.emit_room(int(room.id),"rooms.furniture",{"itemId":int(item.id),"state":value})
	var result := view(uid,room,cached);result.saved = true;return result
