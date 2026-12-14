extends RefCounted
## Only reviewed residues are excluded, under the user's explicit instruction.
## This never changes original SQL IDs, balances, ownership or source archives.
static var reference: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://data/furniture-resource-policy.json"))
static var excluded_ids: Dictionary = {}
static var excluded_sprites: Dictionary = {}
static var excluded_libraries: Dictionary = {}
static var prepared := false
static func prepare():
	if prepared:return
	for id in reference.unavailable_base_ids:excluded_ids[int(id)] = true
	for key in reference.unavailable_sprite_keys:excluded_sprites[str(key)] = true
	for library in reference.unavailable_libraries:excluded_libraries[str(library)] = true
	prepared = true
static func allowed_id(id: int) -> bool:
	prepare();return not excluded_ids.has(id)
static func available(item: Dictionary) -> bool:
	prepare()
	for field in ["item_id","base_id"]:
		if item.get(field) != null and excluded_ids.has(int(item[field])):return false
	if item.get("sprite_id") != null and excluded_sprites.has(str(item.get("type","s")).to_lower()+":"+str(int(item.sprite_id))):return false
	return not excluded_libraries.has(str(item.get("item_name",item.get("classname",""))).get_slice("*",0))
static func offer_available(item: Dictionary) -> bool:
	prepare()
	for part in str(item.get("item_ids",item.get("base_id",""))).split(";",false):
		var token: String = part.get_slice(":",0).strip_edges()
		if token.is_valid_int() and excluded_ids.has(int(token)):return false
	return available(item)
