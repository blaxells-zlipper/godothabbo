extends RefCounted
## InteractionDefault walk-on/off effects and HabboItem clothing callbacks.
## Movement never yields to SQL; durable look changes use the server SQL owner.
const Mysql = preload("res://mysql.gd")
const Furniture = preload("res://room_furniture.gd")
var authority
var pending: Array = []
func _init(rooms):
	authority = rooms
	rooms.runtime.furniture_crossing.connect(crossing)
static func effect(actor: Dictionary) -> int:
	return int(actor.get("wired_visual_effect",actor.get("view",{}).get("effect",0)))
func give(room: Dictionary,actor: Dictionary,value: int) -> void:
	if not room.get("allow_effects",true):return
	actor.erase("effect_due")
	actor.erase("wired_visual_effect")
	actor.view = actor.get("view",{});actor.view.effect = int(actor.get("native_class_effect",value))
	authority.runtime.emit_room(int(room.id),"rooms.effect",{"userId":int(actor.id),"effect":int(actor.view.effect)})
func crossing(room: Dictionary,actor: Dictionary,id: int,entering: bool) -> void:
	var item: Dictionary = authority.cached_item(room,id)
	if item.is_empty():return
	if entering:enter(room,actor,item)
	else:leave(room,actor,item)
func enter(room: Dictionary,actor: Dictionary,item: Dictionary) -> void:
	authority.football.crossing(room,actor,item,true)
	var kind := int(actor.get("unit_type",1))
	if str(item.interaction_type) == "gym_equipment":authority.gym.enter(room,actor,item)
	if str(item.interaction_type) == "water" and kind == 2:
		if authority.companions.simulation.definitions.get(int(actor.get("view",{}).get("species",-1)),{}).get("can_swim",false):actor.view.swimming = true
	if kind == 1:
		var clothes := str(item.get("clothing_on_walk",""))
		if not clothes.is_empty() and actor.goal == Vector2i(int(item.x),int(item.y)) and actor.get("previous_at",actor.at) != actor.goal:
			var member: Dictionary = authority.runtime.membership.get(int(actor.id),{}).duplicate()
			if not member.is_empty():pending.append({"uid":int(actor.id),"member":member,"actor":actor,"room":room,"clothes":clothes})
	if kind not in [1,3,4]:return
	var value := int(item.get("effect_id_female" if str(actor.gender) == "F" else "effect_id_male",0))
	if str(item.interaction_type) in ["effect_tile","effect_tile_group","gym_equipment"]:give(room,actor,value);return
	if value > 0 and effect(actor) != value:give(room,actor,value)
func leave(room: Dictionary,actor: Dictionary,item: Dictionary) -> void:
	authority.football.crossing(room,actor,item,false)
	if str(item.interaction_type) == "gym_equipment":authority.gym.leave(room,actor,item);return
	if str(item.interaction_type) == "water" and int(actor.get("unit_type",1)) == 2:actor.view.swimming = false
	if str(item.interaction_type) in ["effect_tile","effect_tile_group"]:return
	if int(actor.get("unit_type",1)) not in [1,3,4]:return
	var male := int(item.get("effect_id_male",0));var female := int(item.get("effect_id_female",0))
	if male <= 0 and female <= 0:return
	# The original callback examines the departed tile excluding this item,
	# then onWalkOn applies the destination. Preserve its cross-gender OR.
	var top: Dictionary = Furniture.top(room.payload.get("furniture",[]),actor.at,int(item.id))
	if not top.is_empty() and (int(top.get("effect_id_male",0)) == male or int(top.get("effect_id_female",0)) == female):return
	var key := "effect_id_female" if str(actor.gender) == "F" else "effect_id_male"
	if int(item.get(key,0)) > 0:give(room,actor,int(top.get(key,0)))
static func clothing(figure: String,clothes: String) -> String:
	var types := Array(clothes.split(".")).map(func(piece):return str(piece).get_slice("-",0))
	var retained := Array(figure.split(".")).filter(func(piece):return not types.has(str(piece).get_slice("-",0)))
	return ".".join(retained)+"."+clothes
func item_changed(room: Dictionary,former: Dictionary,item: Dictionary) -> void:
	authority.gym.item_changed(room,former,item)
	authority.football.item_changed(room,former,item)
	if authority.get("room_games")!=null:authority.room_games.item_changed(room,former,item)
	if former.is_empty() or int(former.get("room_id",0)) == 0:return
	var before := Furniture.cells(former,Vector2i(int(former.x),int(former.y)),int(former.rot))
	var after: Array = [] if int(item.get("room_id",0)) == 0 else Furniture.cells(item,Vector2i(int(item.x),int(item.y)),int(item.rot))
	for actor in room.actors.values()+room.inhabitants.values():
		if before.has(actor.at) and not after.has(actor.at):leave(room,actor,former)
func current(entry: Dictionary) -> bool:
	return authority.runtime.membership.get(int(entry.uid),{}) == entry.member and is_same(authority.runtime.rooms.get(int(entry.member.room)),entry.room) and is_same(entry.room.actors.get(int(entry.uid)),entry.actor)
func needs_work() -> bool:return not pending.is_empty()
func abort(error: String) -> Dictionary:
	await authority.database.rollback();return {"error":error}
func step() -> Dictionary:
	if pending.is_empty():return {}
	var entry: Dictionary = pending.pop_front()
	if not current(entry):return {"retired":true}
	var db = authority.database
	if (await db.begin()).has("error"):return {"error":"database_unavailable"}
	var user: Dictionary = await db.query("SELECT look,online,disabled FROM users WHERE id=%d FOR UPDATE" % int(entry.uid))
	if user.has("error"):return await abort("database_unavailable")
	if user.rows.is_empty() or str(user.rows[0].online) != "0" or str(user.rows[0].disabled) != "0":return await abort("account_unavailable")
	if not current(entry):return await abort("room_session_required")
	var figure := clothing(str(user.rows[0].look),str(entry.clothes))
	if (await db.query("UPDATE users SET look=%s WHERE id=%d" % [Mysql.sql_text(figure),int(entry.uid)])).has("error"):return await abort("database_unavailable")
	if not current(entry):return await abort("room_session_required")
	if (await db.commit()).has("error"):
		authority.invalidate(int(entry.member.room));return {"error":"database_commit_uncertain"}
	if current(entry):
		entry.actor.figure = figure
		authority.runtime.emit_room(int(entry.room.id),"rooms.figure",{"userId":int(entry.uid),"figure":figure})
	return {"figure":figure}
