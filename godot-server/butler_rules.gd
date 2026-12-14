extends RefCounted
## Installed ButlerBot.onUserSay. String.matches matches the WHOLE request;
## configured keywords are regex patterns, including the original []/() quirks.
static func plan(message: String, distance: float, walking: bool, can_walk: bool, in_room: bool, definitions: Array, config: Dictionary, given_text: String, customer_name: String) -> Dictionary:
	if walking or not in_room or distance > float(config.get("commanddistance",0)): return {"events":[]}
	var found: Array = []
	for definition in definitions:
		for key in definition.keys:
			var pattern := RegEx.new()
			if pattern.compile("\\A(?:\\b"+str(key)+"\\b)\\z") != OK: return {"error":"bot_serving_regex_pending"}
			if pattern.search(message.to_lower()) != null: found.append({"key":str(key),"item":int(definition.item)})
	if found.is_empty(): return {"events":[]}
	# Differing matches require the original Trove traversal order; configured
	# definitions are checked by the installed oracle before runtime activation.
	if found.any(func(value):return value != found[0]): return {"error":"bot_serving_order_pending"}
	var match_value: Dictionary = found[0]; var events: Array = []
	if can_walk:
		events.append({"kind":"look"})
		events.append({"kind":"schedule","type":"RoomUnitGiveHanditem","delay":0,"target":"bot","item":int(match_value.item)})
		events.append({"kind":"schedule","type":"RoomUnitWalkToRoomUnit" if distance > float(config.get("reachdistance",3)) else "callback","delay":0 if distance > float(config.get("reachdistance",3)) else 1000})
	else:
		events.append({"kind":"give","item":int(match_value.item)})
		events.append({"kind":"speech","message":given_text.replace("%key%",str(match_value.key)).replace("%username%",customer_name)})
	return {"events":events,"key":str(match_value.key),"item":int(match_value.item),"distance":distance}
