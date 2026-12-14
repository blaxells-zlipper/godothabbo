extends RefCounted
const SPECIES := {"val11_present":11,"gnome_box":26,"leprechaun_box":27,"velociraptor_egg":34,"pterosaur_egg":33,"petbox_epic":32}
const SKINS := [0,1,6,7]
static func valid_name(value: Variant) -> bool:
	if not value is String or value.length() > 15: return false
	for character in value:
		var code: int = character.unicode_at(0)
		if not (code >= 48 and code <= 57 or code >= 65 and code <= 90 or code >= 97 and code <= 122): return false
	return true
static func color(choose: Callable) -> int:
	var value := 19
	while value == 19 or value == 27: value = int(choose.call(34))
	return value
static func newborn(uid: int, stamp: int, item_name: String, pet_name: String, breeds: int, choose: Callable) -> Dictionary:
	var species := int(SPECIES.get(item_name.to_lower(),-1))
	if species < 0: return {"error":"pet_package_required"}
	var row := {"user_id":uid,"name":pet_name,"type":species,"race":0,"color":"FFFFFF","created":stamp,"experience":0,"energy":100,"happiness":100,"respect":0,"hunger":0,"thirst":0,"gnome_data":""}
	if species == 26:
		# Keep Java's left-to-right draw order, including rejected uniform colors.
		var skin: int = SKINS[int(choose.call(4))]
		var hat := 101+int(choose.call(2)); var hat_color := color(choose); var coat_color := color(choose)
		var trousers := 301+int(choose.call(2)); var trousers_color := color(choose)
		var shoes := 400+int(choose.call(2)); var shoes_color := color(choose)
		row.gnome_data = "5 0 -1 %d 1 %d %d 2 201 %d 3 %d %d 4 %d %d" % [skin,hat,hat_color,coat_color,trousers,trousers_color,shoes,shoes_color]
	elif species == 27: row.gnome_data = "5 0 -1 0 1 102 19 2 201 27 3 302 23 4 401 27"
	else:
		if breeds < 0: return {"error":"pet_package_breeds_missing"}
		row.race = int(choose.call(breeds+1))
	return row
