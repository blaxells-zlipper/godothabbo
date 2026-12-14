extends RefCounted
const Text = preload("res://room_text.gd")
static func integer(value: Variant) -> bool:return preload("res://room_catalog.gd").integer(value)
static func member(rank: int) -> bool:return rank >= 0 and rank <= 2
static func admin(rank: int) -> bool:return rank in [0,1]
static func room_rights(rank: int, shared: bool) -> bool:return admin(rank) or (rank == 2 and shared)
static func forum_allowed(setting: String,rank: int,owner: bool,staff := false) -> bool:
	return staff or setting == "EVERYONE" or setting == "MEMBERS" and member(rank) or setting == "ADMINS" and admin(rank) or setting == "OWNER" and owner
static func valid_text(name: Variant,description: Variant) -> bool:
	return name is String and description is String and Text.java_length(name) <= 29 and Text.java_length(description) <= 250
static func badge(parts: Variant,known: Array) -> Dictionary:
	if not parts is Array or parts.is_empty() or parts.size() > 5:return {"error":"invalid_group_badge"}
	var result := ""
	for index in range(parts.size()):
		var part: Variant = parts[index]
		if not part is Dictionary:return {"error":"invalid_group_badge"}
		for field in ["id","color","position"]:
			if not integer(part.get(field)):return {"error":"invalid_group_badge"}
		if int(part.id) < 1 or int(part.id) > 999 or int(part.color) < 0 or int(part.color) > 99 or int(part.position) < 0 or int(part.position) > 8:return {"error":"invalid_group_badge"}
		var type := "base" if index == 0 else "symbol"
		if not known.any(func(entry):return str(entry.type).to_lower() == type and int(entry.id) == int(part.id)):return {"error":"invalid_group_badge"}
		if not known.any(func(entry):return str(entry.type).to_lower() == "base_color" and int(entry.id) == int(part.color)):return {"error":"invalid_group_badge"}
		result += ("b" if index == 0 else "s")+"%03d%02d%d" % [int(part.id),int(part.color),int(part.position)]
	return {"code":result}
