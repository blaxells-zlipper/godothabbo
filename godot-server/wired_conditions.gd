extends RefCounted
## Pure evaluation of original Wired conditions against a server-built room
## context. This is not an RPC and accepts no client-authored actor/room state.
const Furniture = preload("res://room_furniture.gd")
const BUILTINS := ["wf_cnd_has_furni_on","wf_cnd_furnis_hv_avtrs","wf_cnd_stuff_is","wf_cnd_actor_in_group","wf_cnd_user_count_in","wf_cnd_wearing_effect","wf_cnd_wearing_badge","wf_cnd_time_less_than","wf_cnd_match_snapshot","wf_cnd_time_more_than","wf_cnd_not_furni_on","wf_cnd_not_hv_avtrs","wf_cnd_not_stuff_is","wf_cnd_not_user_count","wf_cnd_not_wearing_fx","wf_cnd_not_wearing_b","wf_cnd_not_in_group","wf_cnd_not_in_team","wf_cnd_not_match_snap","wf_cnd_not_trggrer_on","wf_cnd_actor_in_team","wf_cnd_trggrer_on_frn","wf_cnd_has_handitem","wf_cnd_date_rng_active"]
const PLUGINS := ["wf_cnd_not_battlebz","wf_cnd_motto_contains","wf_cnd_not_battlebanzai","wf_cnd_freeze","wf_cnd_not_freeze","wf_cnd_habbo_has_rank","wf_cnd_habbo_not_rank","wf_cnd_not_habbo_has_diamonds","wf_cnd_not_habbo_has_credits","wf_cnd_not_habbo_has_duckets","wf_cnd_habbo_owns_badge","wf_cnd_not_habbo_owns_badge","wf_cnd_habbo_is_dancing","wf_cnd_not_habbo_is_dancing","wf_cnd_habbo_not_owns_furni","wf_cnd_habbo_owns_furni","wf_cnd_not_date_rng_active"]
static func result(value: bool) -> Dictionary:return {"matched":value}
static func selected(data: Dictionary,context: Dictionary) -> Array:
	var keys := {}
	for id in data.get("itemIds",[]):keys[int(id)] = true
	return context.get("items",[]).filter(func(item):return keys.has(int(item.id)))
static func at(item: Dictionary,point: Vector2i) -> bool:
	return Furniture.cells(item,Vector2i(int(item.x),int(item.y)),int(item.rot)).has(point)
static func actor_at(item: Dictionary,actor: Dictionary) -> bool:
	if actor.is_empty():return false
	var point: Vector2i = actor.get("at",Vector2i(int(actor.get("x",0)),int(actor.get("y",0))))
	return at(item,point)
static func furniture_above(item: Dictionary,items: Array) -> bool:
	var cells := Furniture.cells(item,Vector2i(int(item.x),int(item.y)),int(item.rot))
	var top := float(item.z)+Furniture.current_height(item)
	for other in items:
		if str(other.get("type","s")) != "s" or int(other.id) == int(item.id) or float(other.z) < top:continue
		for point in cells:
			if at(other,point):return true
	return false
static func snapshot(data: Dictionary,context: Dictionary) -> bool:
	var items := {}
	for item in context.get("items",[]):items[int(item.id)] = item
	for state in data.get("settings",[]):
		if not items.has(int(state.item_id)):continue
		var item: Dictionary = items[int(state.item_id)]
		if bool(data.get("state",false)) and str(item.get("extra_data","")) != str(state.state):return false
		if bool(data.get("position",false)) and (int(item.x) != int(state.x) or int(item.y) != int(state.y)):return false
		if bool(data.get("direction",false)) and int(item.rot) != int(state.rotation):return false
	return true
static func evaluate(kind: String,data: Dictionary,context: Dictionary) -> Dictionary:
	var actor: Dictionary = context.get("actor",{});var room: Dictionary = context.get("room",{})
	var habbo: bool = not actor.is_empty() and int(actor.get("unit_type",1)) == 1
	var items: Array = context.get("items",[]);var units: Array = context.get("units",[])
	var selection := selected(data,context)
	match kind:
		"wf_cnd_user_count_in","wf_cnd_not_user_count":
			var negative := kind == "wf_cnd_not_user_count"
			var count := int(room.get("userCount",0));var lower := int(data.get("lowerLimit",10 if negative else 0));var upper := int(data.get("upperLimit",20 if negative else 50))
			return result(count < lower or count > upper) if negative else result(count >= lower and count <= upper)
		"wf_cnd_time_less_than":return result((int(context.get("now",0))-int(room.get("lastTimerReset",0)))*2 < int(data.get("cycles",0)))
		"wf_cnd_time_more_than":return result((int(context.get("now",0))-int(room.get("lastTimerReset",0)))*2 > int(data.get("cycles",0)))
		"wf_cnd_date_rng_active":return result(int(data.get("startDate",0)) < int(context.get("now",0)) and int(data.get("endDate",0)) >= int(context.get("now",0)))
		"wf_cnd_wearing_effect":return result(not actor.is_empty() and int(actor.get("effect",0)) == int(data.get("effectId",0)))
		"wf_cnd_not_wearing_fx":return result(not actor.is_empty() and int(actor.get("effect",0)) != int(data.get("effectId",0)))
		"wf_cnd_has_handitem":return result(not actor.is_empty() and int(actor.get("hand_item",0)) == int(data.get("handItem",0)))
		"wf_cnd_actor_in_team":return result(habbo and actor.has("teamColor") and str(actor.teamColor) == str(data.get("teamColor","RED")))
		"wf_cnd_not_in_team":return result(not habbo or not actor.has("teamColor") or str(actor.teamColor) != str(data.get("teamColor","RED")))
		"wf_cnd_actor_in_group","wf_cnd_not_in_group":
			var group := int(room.get("guildId",0))
			if group == 0:return result(false)
			var member: bool = habbo and actor.get("guilds",[]).any(func(value):return int(value) == group)
			return result(not member) if kind == "wf_cnd_not_in_group" else result(member)
		"wf_cnd_wearing_badge","wf_cnd_not_wearing_b":
			var wears := false
			if habbo:
				for badge in actor.get("badges",[]):
					if str(badge).nocasecmp_to(str(data.get("badge",""))) == 0:wears = true;break
			return result(not wears) if kind == "wf_cnd_not_wearing_b" else result(wears)
		"wf_cnd_stuff_is","wf_cnd_not_stuff_is":
			var trigger := int(context.get("triggerItemId",0));var found: bool = selection.any(func(item):return int(item.id) == trigger)
			# The source's 'type match' actually compares physical item identity.
			return result(not found) if kind == "wf_cnd_not_stuff_is" else result(found)
		"wf_cnd_trggrer_on_frn","wf_cnd_not_trggrer_on":
			if actor.is_empty():return result(false)
			var found: bool = selection.any(func(item):return str(item.get("type","s")) == "s" and actor_at(item,actor))
			return result(not found) if kind == "wf_cnd_not_trggrer_on" else result(found)
		"wf_cnd_furnis_hv_avtrs":
			return result(selection.all(func(item):return units.any(func(unit):return actor_at(item,unit))))
		"wf_cnd_not_hv_avtrs":
			return result(selection.all(func(item):return not units.any(func(unit):return actor_at(item,unit))))
		"wf_cnd_has_furni_on","wf_cnd_not_furni_on":
			if selection.is_empty():return result(true)
			var flags: Array = []
			for item in selection:
				var above := furniture_above(item,items);flags.append(not above if kind == "wf_cnd_not_furni_on" else above)
			return result(flags.all(func(value):return value)) if bool(data.get("all",false)) else result(flags.any(func(value):return value))
		"wf_cnd_match_snapshot":return result(snapshot(data,context))
		"wf_cnd_not_match_snap":return result(not snapshot(data,context))
		"wf_cnd_not_date_rng_active":return result(int(data.get("startDate",0)) > int(context.get("now",0)) or int(data.get("endDate",0)) < int(context.get("now",0)))
		"wf_cnd_habbo_has_rank","wf_cnd_habbo_not_rank":
			var value := str(data.get("badge",""))
			if not habbo or not Furniture.java_integer(value):return result(false)
			return result(int(actor.get("rank",0)) == int(value)) if kind == "wf_cnd_habbo_has_rank" else result(int(actor.get("rank",0)) != int(value))
		"wf_cnd_motto_contains":return result(habbo and str(actor.get("motto","")).contains(str(data.get("motto",""))))
		"wf_cnd_not_habbo_has_credits":return result(habbo and int(actor.get("credits",0)) < int(data.get("effectId",0)))
		"wf_cnd_not_habbo_has_diamonds":return result(habbo and int(actor.get("currencies",{}).get("5",0)) < int(data.get("effectId",0)))
		"wf_cnd_not_habbo_has_duckets":return result(habbo and int(actor.get("currencies",{}).get("0",0)) < int(data.get("effectId",0)))
		"wf_cnd_habbo_is_dancing":return result(not actor.is_empty() and int(actor.get("dance",0)) != 0)
		"wf_cnd_not_habbo_is_dancing":return result(not actor.is_empty() and int(actor.get("dance",0)) == 0)
		"wf_cnd_habbo_owns_badge","wf_cnd_not_habbo_owns_badge":
			if not habbo:return result(false)
			var owned: bool = actor.get("ownedBadges",[]).any(func(badge):return str(badge).nocasecmp_to(str(data.get("badge",""))) == 0)
			return result(owned) if kind == "wf_cnd_habbo_owns_badge" else result(not owned)
		"wf_cnd_habbo_owns_furni","wf_cnd_habbo_not_owns_furni":
			var owned: bool = habbo and str(data.get("furni","")) in actor.get("ownedItemNames",[])
			return result(owned) if kind == "wf_cnd_habbo_owns_furni" else result(not owned)
		"wf_cnd_not_battlebz","wf_cnd_not_battlebanzai","wf_cnd_freeze","wf_cnd_not_freeze":
			var game := "BattleBanzaiGame" if kind in ["wf_cnd_not_battlebz","wf_cnd_not_battlebanzai"] else "FreezeGame"
			var running: bool = str(room.get("games",{}).get(game,"")) == "RUNNING"
			# The installed plugin registers its positive Banzai class under the
			# misleading not_battlebz key. Follow the actual class, not its label.
			return result(not running) if kind in ["wf_cnd_not_battlebanzai","wf_cnd_not_freeze"] else result(running)
	return {"error":"wired_condition_not_supported","interaction":kind}
