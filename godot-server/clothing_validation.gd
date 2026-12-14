extends RefCounted
## Original ClothingValidationManager and original local figuredata. No network
## fetch, replacement wardrobe or client-supplied entitlement is involved.
var data: Dictionary
var fallback_sets := {}
var fallback_colors := {}
func _init():data = JSON.parse_string(FileAccess.get_file_as_string("res://data/clothing-validation.json"))
static func integer(value: String) -> Variant:
	var regex := RegEx.new();regex.compile("^[+-]?[0-9]+$")
	if regex.search(value) == null:return null
	var number := value.to_int()
	return number if number >= -2147483648 and number <= 2147483647 else null
static func java_split(value: String,separator: String) -> PackedStringArray:
	var result := value.split(separator)
	while not result.is_empty() and result[-1].is_empty():result.remove_at(result.size()-1)
	return result
static func set_fallback(sets: Dictionary,gender: String) -> String:
	var ids: Array = sets.keys();ids.sort_custom(func(a,b):return int(a)>int(b))
	for allow_club in [false,true]:
		for id in ids:
			var entry: Dictionary = sets[id]
			if str(entry.gender).to_upper() not in [gender,"U"] or entry.sellable or not entry.selectable or (entry.club and not allow_club):continue
			return str(id)
	return str(ids[0]) if not ids.is_empty() else ""
static func color_fallback(palette: Dictionary) -> Variant:
	var ids: Array = palette.keys();ids.sort_custom(func(a,b):return int(a)<int(b))
	for id in ids:
		if not palette[id].club and palette[id].selectable:return int(id)
	return int(ids[0]) if not ids.is_empty() else null
func validate(look: String,gender: String,club := false,owned: Array = []) -> String:
	if data.palettes.is_empty() or data.types.is_empty():return look
	gender = gender.to_upper();var parts := {};var result: Array[String] = [];var owned_ids := {}
	for value in owned:owned_ids[int(value)] = true
	for part in java_split(look,"."):
		if not part.contains("-"):continue
		var fields := java_split(part,"-")
		if not fields.is_empty() and data.types.has(fields[0]):parts[fields[0]] = fields
	for type in data.types:
		if not parts.has(type) and data.types[type].mandatory.get(gender+str(int(club)),true):parts[type] = PackedStringArray([type])
	for type in parts:
		var definition: Dictionary = data.types[type];var palette: Dictionary = data.palettes.get(str(definition.palette),{})
		if palette.is_empty():continue
		var fields: PackedStringArray = parts[type];var id: Variant = integer(fields[1]) if fields.size()>1 else -1
		if id == null:continue # Original NumberFormatException drops only this part.
		var entry: Dictionary = definition.sets.get(str(id),{})
		if entry.is_empty() or (entry.club and not club) or not entry.selectable or (entry.sellable and not owned_ids.has(int(id))) or str(entry.gender).to_upper() not in [gender,"U"]:
			if not definition.mandatory.get(gender+str(int(club)),true):continue
			var cache_key := str(type)+":"+gender
			if not fallback_sets.has(cache_key):fallback_sets[cache_key] = set_fallback(definition.sets,gender)
			var fallback := str(fallback_sets[cache_key])
			if fallback.is_empty():continue
			id = int(fallback);entry = definition.sets[fallback]
		var colors: Array = [];var invalid := false
		if entry.colorable:
			for index in range(2,mini(maxi(3,fields.size()),4)):
				var color: Variant = integer(fields[index]) if fields.size()>index else -1
				if color == null:invalid = true;break
				var value: Dictionary = palette.get(str(color),{})
				if value.is_empty() or (value.club and not club):
					if not fallback_colors.has(str(definition.palette)):fallback_colors[str(definition.palette)] = color_fallback(palette)
					color = fallback_colors[str(definition.palette)]
				if color == null:invalid = true;break
				if int(color)>-1:colors.append(str(color))
		if invalid:continue
		result.append(str(type)+"-"+str(id)+("-"+"-".join(colors) if not colors.is_empty() else ""))
	return ".".join(result)
func account(uid: int,database,now: int) -> Dictionary:
	var subscriptions: Dictionary = await database.query("SELECT timestamp_start,duration FROM users_subscriptions WHERE user_id=%d AND UPPER(subscription_type)='HABBO_CLUB' AND active=1 AND timestamp_start+duration>%d ORDER BY timestamp_start+duration DESC LIMIT 1" % [uid,now])
	var clothing: Dictionary = await database.query("SELECT c.setid FROM users_clothing u LEFT JOIN catalog_clothing c ON c.id=u.clothing_id WHERE u.user_id=%d ORDER BY u.clothing_id" % uid)
	if subscriptions.has("error") or clothing.has("error"):return {"error":"database_unavailable"}
	var owned: Array = []
	for row in clothing.rows:
		for token in str(row.get("setid","")).split(","):
			var id: Variant = integer(token)
			if id != null and not owned.has(int(id)):owned.append(int(id))
	return {"owned":owned,"clubUntil":0 if subscriptions.rows.is_empty() else int(subscriptions.rows[0].timestamp_start)+int(subscriptions.rows[0].duration)}
