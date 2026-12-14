extends RefCounted
const Plants = preload("res://monsterplant_rules.gd")
var plants := Plants.new()
func breed(one: Dictionary, two: Dictionary, choose: Callable) -> Dictionary:
	if int(one.id) == int(two.id) or str(one.mp_breedable) != "1" or str(two.mp_breedable) != "1": return {"changed":false,"rare":false}
	var first := plants.rarity(one); var second := plants.rarity(two)
	# There is no age/death/public/owner gate in the installed handler. Keep its
	# inclusive roll and short circuit: low-rarity parents do not consume RNG.
	return {"changed":true,"rare":first >= 8 and second >= 8 and int(choose.call(100)) <= first+second}
