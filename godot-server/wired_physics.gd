extends RefCounted
## Only the room authority adds this marker to SQL-owned item definitions.
## RPCs accept item IDs, never client-authored furniture dictionaries.
static var definitions: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://data/wired-settings.json")).definitions
static func decorate(item: Dictionary, enabled: bool) -> Dictionary:
	if not enabled or not definitions.has(str(item.get("interaction_type",""))):return item
	var copy := item.duplicate()
	copy["_native_wired"] = true;copy.allow_walk = "1";copy.allow_sit = "0";copy.allow_lay = "0";copy.extra_data = "0"
	return copy
static func supported(item: Dictionary) -> bool:
	return bool(item.get("_native_wired",false)) and definitions.has(str(item.get("interaction_type",""))) and str(item.get("type","")) == "s" and int(item.get("effect_id_male",0)) == 0 and int(item.get("effect_id_female",0)) == 0 and str(item.get("clothing_on_walk","")).is_empty()
