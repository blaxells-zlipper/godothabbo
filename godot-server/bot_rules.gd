extends RefCounted
## Installed generic Bot constructor/cycle and BotManager admission rules.
const Numeric = preload("res://pet_rules.gd")
const Geometry = preload("res://room_geometry.gd")
const Text = preload("res://room_text.gd")
static func split_java(value: String, separator: String) -> Array:
	var parts: Array = Array(value.split(separator,true))
	while not value.is_empty() and not parts.is_empty() and parts[-1].is_empty(): parts.remove_at(parts.size()-1)
	return parts
static func initial(row: Dictionary, now: int) -> Dictionary:
	var delay := Geometry.short16(int(row.get("chat_delay",7)))
	return {"can_walk":str(row.get("freeroam","1")) == "1","chat_auto":str(row.get("chat_auto","0")) == "1","chat_random":str(row.get("chat_random","0")) == "1","chat_delay":delay,"chat_timeout":Numeric.java_int(now+delay),"last_chat_index":0,"walk_timeout":0,"following":0,"lines":split_java(str(row.get("chat_lines","")),"\r")}
static func chat_delay(value: int, minimum := 7, maximum := 604800) -> int:
	return Geometry.short16(mini(maxi(Geometry.short16(value),minimum),maximum))
static func cycle(original: Dictionary, walking: bool, allowed: bool, now: int, variables: Dictionary, choose: Callable) -> Dictionary:
	var state := original.duplicate(true); var events: Array = []
	if allowed and state.can_walk and not walking and int(state.walk_timeout) < now and int(state.following) == 0:
		events.append({"kind":"walk"})
		var delay := int(choose.call(20))*2
		state.walk_timeout = Numeric.java_int(now+(5 if delay < 10 else delay))
	if not state.lines.is_empty() and int(state.chat_timeout) <= now and state.chat_auto:
		if int(state.last_chat_index) < 0 or int(state.last_chat_index) >= state.lines.size(): state.last_chat_index = 0
		var message := str(state.lines[int(state.last_chat_index)])
		# Replace in the installed order; substitutions can introduce later keys.
		for key in ["owner","item_count","name","roomname","user_count"]:
			message = message.replace(str(variables.get("key_"+key,"%"+key+"%")),str(variables.get(key,"")))
		events.append({"kind":"speech","message":message})
		if state.chat_random: state.last_chat_index = Geometry.short16(int(choose.call(state.lines.size())))
		else: state.last_chat_index = 0 if int(state.last_chat_index)+1 >= state.lines.size() else int(state.last_chat_index)+1
		state.chat_timeout = Numeric.java_int(now+int(state.chat_delay))
	return {"state":state,"events":events}
static func placement(account: Dictionary, room: Dictionary, permissions: Dictionary, count: int, occupied: bool, bot_occupied: bool, tile: Dictionary, maximum := 10) -> Dictionary:
	if int(room.owner_id) != int(account.id) and str(permissions.get("acc_anyroomowner","0")) != "1" and str(permissions.get("acc_placefurni","0")) != "1": return {"error":"bot_room_permission_required"}
	if count >= maximum and str(permissions.get("acc_unlimited_bots","0")) != "1": return {"error":"bot_room_full","code":2}
	if tile.is_empty() or occupied or int(tile.get("state",Geometry.State.INVALID)) in [Geometry.State.BLOCKED,Geometry.State.INVALID]: return {"error":"bot_tile_invalid"}
	if bot_occupied: return {"error":"bot_tile_occupied","code":3}
	return {}
static func name(value: String, text, maximum := 15) -> Dictionary:
	if Text.java_length(value) > maximum or value.contains("<") or value.contains(">") or value.nocasecmp_to(text.filter(value)) != 0: return {"error":"invalid_bot_name","code":4}
	return {"value":value}
