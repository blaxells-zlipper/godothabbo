extends RefCounted
const Numeric = preload("res://pet_rules.gd")
func use_item(name: String, row: Dictionary, base: int) -> Dictionary:
	var result := row.duplicate(true); var lower := name.to_lower()
	if lower.begins_with("horse_saddle"):
		result.saddle = "1"; result.saddle_item_id = base
		return {"consumed":true,"row":result}
	var kind := ""
	for prefix in ["horse_dye","horse_hairdye","horse_hairstyle"]:
		if lower.begins_with(prefix): kind = prefix; break
	if kind.is_empty(): return {"consumed":false,"row":result}
	var parts := name.split("_")
	if parts.size() < 3 or parts[2] != parts[2].strip_edges() or not parts[2].is_valid_int() or int(parts[2]) < -2147483648 or int(parts[2]) > 2147483647: return {"error":"invalid_horse_item"}
	var value := int(parts[2])
	match kind:
		"horse_dye": result.race = 0 if value == 0 else Numeric.java_int((2+value)*4+1) if value >= 13 and value <= 17 else Numeric.java_int(value*4-2)
		"horse_hairdye": result.hair_color = -1 if value == 0 else 1 if value == 1 else 68+value if value >= 13 and value <= 17 else Numeric.java_int(48+value)
		"horse_hairstyle": result.hair_style = -1 if value == 0 else Numeric.java_int(100+value)
	return {"consumed":true,"row":result}
