extends RefCounted
## Finite geography translated directly from WorldGeometry.php.
var rules: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://data/world-rules.json"))

func width() -> int: return int(rules.get("width",rules.get("size",3200)))
func height() -> int: return int(rules.get("height",rules.get("size",3200)))

func center() -> Vector2i:
	return Vector2i(int(rules.plaza.get("center",width()/2)),int(rules.plaza.get("centerY",height()/2)))

func safe_plaza(point: Vector2i) -> bool:
	var origin := center(); var radius := int(rules.plaza.get("radius",18))
	return point.x >= origin.x-radius and point.x < origin.x+radius and point.y >= origin.y-radius and point.y < origin.y+radius

func biome(point: Vector2i) -> String:
	for region in rules.get("regions",[]):
		if Rect2i(int(region.x),int(region.y),int(region.width),int(region.height)).has_point(point): return str(region.biome)
	var w := float(rules.get("legacy",{}).get("width",width()))
	var h := float(rules.get("legacy",{}).get("height",height()))
	if point.y < h/5: return "snow"
	if point.x >= w*4/5: return "desert"
	if point.x < w/5: return "woodland"
	if point.x >= w*3/5 and point.y < h/2: return "ruins"
	if point.x >= w*2/5 and point.x < w*3/5 and point.y >= h*2/5 and point.y < h*3/5: return "park"
	if point.x < w/2 and point.y < h/2: return "forest"
	return "meadow"

func habitat(point: Vector2i) -> String:
	var kind := biome(point)
	return str(rules.biomes.get(kind,{}).get("habitat",kind))
