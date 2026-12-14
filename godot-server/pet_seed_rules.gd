extends RefCounted
## Original seed and offspring sampling policy; randomness is injected by the
## authority. This module does not consume items or create SQL pet identities.
const Numeric = preload("res://pet_rules.gd")
const Plants = preload("res://monsterplant_rules.gd")
var plants := Plants.new()
static func seed_text(text: String, choose: Callable) -> String:
	# The installed constructor uses the NORMAL distribution even for a golden
	# base item. Golden selection in ToggleFloorItemEvent is a separate fallback.
	return str(rarity_level(int(choose.call(66)))) if text.is_empty() else text
static func minimum(text: String, rare: bool, choose: Callable) -> Dictionary:
	if text.is_empty(): return {"minimum":rarity_level(int(choose.call(66)),rare)}
	if text != text.strip_edges() or not text.is_valid_int() or int(text) < -2147483648 or int(text) > 2147483647: return {"error":"invalid_pet_seed_state"}
	var value := Numeric.java_int(int(text)-1)
	if value < 0: value = rarity_level(int(choose.call(66)),rare)
	# The old handler deletes the seed before a malformed/out-of-range draw can
	# throw. Reject it before consuming anything instead of losing the item.
	return {"error":"invalid_pet_seed_state"} if value > 10 else {"minimum":value}
func newborn(owner: int, now: int, minimum_rarity: int, rare: bool, uniform: Callable, choose: Callable) -> Dictionary:
	var body := appearance(minimum_rarity,rare,minf(float(uniform.call()),0.9999999999999999),true)
	var color := appearance(minimum_rarity,rare,minf(float(uniform.call()),0.9999999999999999),false)
	var row := {"user_id":owner,"name":"","type":16,"race":0,"color":"","created":now,"experience":0,"energy":100,"happiness":100,"hunger":0,"thirst":0,"respect":0,"mp_type":body,"mp_color":color,"mp_breedable":"1","mp_allow_breed":"0","mp_is_dead":0,"mp_death_timestamp":Numeric.java_int(now+int(plants.data.time_to_live))}
	for part in ["nose","mouth","eyes"]:
		row["mp_"+part] = int(choose.call(12))+1; row["mp_"+part+"_color"] = int(choose.call(11))
	return row
static func rarity_level(roll: int, golden := false) -> int:
	var count := 0
	for level in range(8 if golden else 1,11):
		count += 11-level
		if roll <= count: return level
	return 10
func appearance(minimum: int, rare: bool, uniform: float, body: bool) -> int:
	var table: Dictionary = plants.data.bodies if body else plants.data.colors
	var values: Array = table.values()
	var low := maxi(minimum-1,0); var high := values.size()-1 if rare else values.size()
	var index := int(float(low)+float(high-low)*pow(uniform,2.0))
	# The installed methods return the mapped rarity VALUE, not its body/color
	# key. Keep that behavior instead of silently correcting its appearance.
	return int(values[index].rarity)
static func distribution(one: int, two: int) -> Dictionary:
	# The int/int overload truncates odd sums before constructing the Gaussian.
	var mean := int(float(Numeric.java_int(one+two))/2.0)
	return {"mean":float(mean),"deviation":(20.0-float(mean)/2.0)/2.0}
static func offspring_race(sample: float) -> int:
	return mini(int(floor(maxf(1.0,sample)+.5)),20)
