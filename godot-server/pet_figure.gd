extends RefCounted
## RoomPetComposer look, including the original mane and saddle overrides.
const Plants = preload("res://monsterplant_rules.gd")
static func build(pet: Dictionary, saddle := false) -> String:
	if int(pet.type) == 16: return Plants.look(pet)
	if int(pet.type) in [26,27]: return "%d 0 FFFFFF %s" % [int(pet.type),str(pet.get("gnome_data",""))]
	var base := "%d %d %s " % [int(pet.type),int(pet.race),str(pet.color)]
	if int(pet.type) == 15:
		var style := int(pet.get("hair_style",-1)); var color := int(pet.get("hair_color",0))
		return base+("3" if saddle else "2")+" 2 %d %d 3 %d %d" % [style,color,style,color]+(" 4 9 0" if saddle else "")
	return base+"2 2 -1 0 3 -1 0"
