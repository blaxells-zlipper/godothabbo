extends RefCounted
## Native room surfaces, including the original variable-height blocks.
const Geometry = preload("res://room_geometry.gd")
const RoomGames = preload("res://room_game_pieces.gd")

static func current_height(item: Dictionary) -> float:
	var height := float(item.stack_height)
	# Item.load in Arcturus substitutes this for an exactly zero base height.
	height = .000001 if height == 0 else height
	if str(item.interaction_type) in ["multiheight","water_item"]:
		var values := multi_heights(item)
		var state := str(item.get("extra_data","0"))
		if state.is_empty(): state = "0"
		if not values.is_empty() and java_integer(state):
			var index := int(state)%values.size()
			# Negative array indices throw in Java; do not interpret them as
			# Godot's indexing from the end of the array.
			if index < 0: return NAN
			return values[index]
	return height

static func java_integer(text: String) -> bool:
	return text == text.strip_edges() and text.is_valid_int() and int(text) >= -2147483648 and int(text) <= 2147483647

static func pressure(item: Dictionary) -> bool:return str(item.get("interaction_type","")) in ["pressureplate","effect_tile","effect_tile_group","gym_equipment"]

static func walkable(item: Dictionary) -> bool:
	var kind := str(item.interaction_type)
	if RoomGames.supported(kind):return RoomGames.walkable(kind,str(item.extra_data))
	if str(item.interaction_type) in ["gate","pyramid"]:return str(item.get("extra_data","0")) == "1"
	if str(item.interaction_type) in ["puzzle_box","badge_display","hopper","club_hopper","costume_hopper","onewaygate","guild_gate"]:return false
	if str(item.interaction_type) in ["roller","teleporttile","club_teleporttile"]:return true
	if str(item.interaction_type)=="game_timer":return false
	if str(item.interaction_type) in ["wf_blob","wf_highscore"]:return true
	if str(item.interaction_type) in ["football","customfootball","football_gate"]:return true
	return str(item.allow_walk) == "1" or pressure(item)

static func multi_heights(item: Dictionary) -> PackedFloat64Array:
	var text := str(item.get("multiheight","0"))
	if not text.contains(";"): return []
	var parts := text.split(";",true)
	while not parts.is_empty() and parts[-1].is_empty(): parts.remove_at(parts.size()-1)
	var values := PackedFloat64Array()
	for part in parts:
		if not part.strip_edges().is_valid_float() or not is_finite(float(part)): return []
		values.append(float(part))
	return values

static func next_height_state(item: Dictionary) -> Dictionary:
	var state := str(item.get("extra_data","0"))
	if state.is_empty(): state = "0"
	var values := multi_heights(item)
	if values.is_empty(): return {"state":state}
	if not java_integer(state): return {"error":"invalid_furniture_state"}
	var increment := (int(state)+1+2147483648)%4294967296-2147483648
	var result := str(increment%values.size())
	var candidate := item.duplicate(); candidate.extra_data = result
	if not is_finite(current_height(candidate)): return {"error":"invalid_furniture_state"}
	return {"state":result}

static func cells(item: Dictionary, at: Vector2i, rotation: int) -> Array[Vector2i]:
	var width := int(item.width); var length := int(item.length)
	if rotation in [2,6]: var old := width; width = length; length = old
	elif rotation in [1,3,5,7]: width = 1; length = 1
	var result: Array[Vector2i] = []
	if width <= 0 or length <= 0 or width*length > 65536: return result
	for x in range(at.x,at.x+width):
		for y in range(at.y,at.y+length): result.append(Vector2i(x,y))
	return result

static func supported(item: Dictionary) -> bool:
	if not preload("res://furniture_resource_policy.gd").available(item):return false
	if preload("res://wired_physics.gd").supported(item):return true
	if str(item.interaction_type) in ["effect_tile","effect_tile_group","gym_equipment"]:return true
	if str(item.interaction_type) in ["water","water_item"]:return true
	if str(item.interaction_type) == "fx_box":return true
	var kind := str(item.interaction_type)
	if RoomGames.supported(kind):return str(item.type)=="s"
	if kind in ["jukebox","musicdisc","trax_machine","trax_cd"]:return str(item.type)=="s"
	if kind=="dimmer":return str(item.type)=="i"
	if kind=="external_image":return str(item.type)=="i" and str(item.item_name)=="external_image_wallitem_poster_small"
	if kind=="game_timer":return bool(item.get("_native_game_timer",false)) and str(item.type)=="s"
	if kind in ["wf_blob","wf_highscore"]:return bool(item.get("_native_game_piece",false)) and str(item.type)=="s"
	if item.get("_native_paint",false):return false
	if item.get("_native_clothing",false) or item.get("_native_currency",false) or item.get("_native_poster",false):return true
	if kind == "gift":return bool(item.get("_native_gift",false))
	if kind in ["puzzle_box","pyramid","badge_display","trophy","rentals","crafting"]:return bool(item.get("_native_special",false))
	if kind in ["teleport","teleporttile","club_teleporttile","hopper","club_hopper","costume_hopper","onewaygate","guild_gate"]:return bool(item.get("_native_transport",false))
	if kind == "roller":return bool(item.get("_native_roller",false))
	if kind in ["football","customfootball","football_gate","football_goal_blue","football_goal_green","football_goal_red","football_goal_yellow","football_counter_blue","football_counter_green","football_counter_red","football_counter_yellow"]:return true
	if kind == "gnome_box" and str(item.get("item_name","")) != "gnome_box": return false
	return kind in ["default","multiheight","pressureplate","vendingmachine","effect_vendingmachine","effect_vendingmachine_no_sides","effect_giver","effect_toggle","gate","switch","switch_remote_control","dice","vote_counter","tent","nest","pet_toy","pet_food","pet_drink","monsterplant_seed","gnome_box","guild_furni","guild_forum"] and (kind != "multiheight" or is_finite(current_height(item)))

static func top(items: Array, at: Vector2i, exclude := 0) -> Dictionary:
	var highest: Dictionary = {}
	for item in items:
		if str(item.type) != "s" or int(item.id) == exclude or not cells(item,Vector2i(int(item.x),int(item.y)),int(item.rot)).has(at): continue
		if highest.is_empty() or float(highest.z)+current_height(highest) <= float(item.z)+current_height(item): highest = item
	return highest

static func rebuild(geometry, items: Array, changed_cells: Variant = null) -> Dictionary:
	var surfaces := {}; var levels := {}; var beds := {}
	var selected := {}
	if changed_cells != null:
		for at in changed_cells: selected[at] = true
	for at in geometry.tiles if changed_cells == null else selected:
		if not geometry.tiles.has(at): continue
		var tile: Dictionary = geometry.tiles[at]
		if int(tile.state) == Geometry.State.INVALID: continue
		tile.state = Geometry.State.OPEN; tile.stack = float(tile.z); tile.allow_stack = at != geometry.door
	for item in items:
		if not supported(item): return {"error":"room_special_interaction_pending"}
		if str(item.type) != "s": continue
		var occupied := cells(item,Vector2i(int(item.x),int(item.y)),int(item.rot))
		if occupied.is_empty(): return {"error":"invalid_furniture_dimensions"}
		for at in occupied:
			if changed_cells != null and not selected.has(at): continue
			if not geometry.tiles.has(at) or int(geometry.tiles[at].state) == Geometry.State.INVALID: continue
			if str(item.allow_lay) == "1": beds[at] = true
			var level := float(item.z)+current_height(item)
			if levels.has(at) and float(levels[at]) > level: continue
			# Original >= selection replaces ties in THashSet traversal order.
			# Instance identity hashes are not persistent gameplay data: native
			# rooms use their stable SQL snapshot traversal instead of rejecting
			# every legitimate mixed surface whose heights happen to tie.
			levels[at] = level
			var can_walk := walkable(item) and str(item.interaction_type) not in ["dice","vote_counter","monsterplant_seed"]
			surfaces[at] = {"id":int(item.id),"x":int(item.x),"y":int(item.y),"rotation":int(item.rot),"z":float(item.z),"height":current_height(item),"interaction":str(item.interaction_type),"sit":str(item.allow_sit) == "1","lay":str(item.allow_lay) == "1","walk":can_walk,"stack":str(item.allow_stack) == "1"}
			var tile: Dictionary = geometry.tiles[at]
			tile.state = Geometry.State.OPEN if can_walk else Geometry.State.BLOCKED
			if str(item.allow_sit) == "1": tile.state = Geometry.State.SIT
			if str(item.allow_lay) == "1": tile.state = Geometry.State.LAY
			geometry.set_stack(at,float(item.z)+(0.0 if str(item.allow_sit) == "1" else current_height(item)) if str(item.allow_stack) == "1" else -1.0)
	for at in beds:
		# calculateTileState prioritizes ANY bed; getTopItemAt independently
		# chooses the highest posture anchor, which need not itself be a bed.
		geometry.tiles[at].state = Geometry.State.LAY
	return {"surfaces":surfaces}

static func placement(geometry, items: Array, item: Dictionary, at: Vector2i, rotation: int, under := false, moving := false, maximum := 40.0, height_override: Variant = null) -> Dictionary:
	var occupied := cells(item,at,rotation)
	if occupied.is_empty(): return {"error":"invalid_furniture_dimensions"}
	var same_anchor := moving and at == Vector2i(int(item.x),int(item.y))
	var tallest: Dictionary = {}
	for cell in occupied:
		var tile: Dictionary = geometry.tiles.get(cell,{})
		if tile.is_empty() or int(tile.state) == Geometry.State.INVALID: return {"error":"invalid_furniture_tile"}
		if str(item.interaction_type) == "water":
			for value in items:
				if int(value.id) != int(item.id) and str(value.interaction_type) != "water" and str(value.type) == "s" and cells(value,Vector2i(int(value.x),int(value.y)),int(value.rot)).has(cell):return {"error":"furniture_cannot_stack"}
		var existing := top(items,cell,int(item.id))
		if str(item.interaction_type) in ["battlebanzai_tile","freeze_tile"] and not existing.is_empty():return {"error":"furniture_cannot_stack"}
		var original := top(items,cell)
		if str(item.interaction_type) == "roller" and not item.get("_native_roller_no_rules",false) and not existing.is_empty():return {"error":"furniture_cannot_stack"}
		if moving and not same_anchor and not original.is_empty() and int(original.id) != int(item.id) and (str(original.allow_stack) != "1" or not bool(tile.allow_stack)): return {"error":"furniture_cannot_stack"}
		if not same_anchor and int(tile.units) > 0 and not (under and (str(item.allow_walk) == "1" or str(item.allow_sit) == "1" or str(item.allow_lay) == "1")): return {"error":"furniture_tile_occupied"}
		if not moving and not existing.is_empty() and str(existing.allow_stack) != "1" and not bool(tile.allow_stack): return {"error":"furniture_cannot_stack"}
		if not original.is_empty() and (tallest.is_empty() or float(original.z)+current_height(original) >= float(tallest.z)+current_height(tallest)): tallest = original
	if moving and int(item.rot) != rotation and not tallest.is_empty() and int(tallest.id) != int(item.id) and (str(tallest.allow_stack) != "1" or float(tallest.z)+current_height(tallest)+current_height(item) > maximum): return {"error":"furniture_cannot_stack"}
	var height := float(geometry.tiles[at].stack)
	if moving:
		height = float(item.z) if not tallest.is_empty() and int(tallest.id) == int(item.id) else -INF
		if height == -INF:
			for cell in occupied:
				var existing := top(items,cell,int(item.id))
				var level := float(geometry.tiles[cell].z) if existing.is_empty() else float(existing.z)+(0.0 if str(existing.allow_sit) == "1" else current_height(existing)) if str(existing.allow_stack) == "1" else -1.0
				height = maxf(height,level)
		if height_override == null and (height > maximum or height < float(geometry.tiles[at].z)): return {"error":"furniture_cannot_stack"}
	else:
		for cell in occupied: height = maxf(height,float(geometry.tiles[cell].stack))
	if height_override != null:
		height = float(geometry.tiles[at].z)+float(height_override)
		if moving:height = minf(height,maximum)
	return {"x":at.x,"y":at.y,"z":height,"rot":rotation}
