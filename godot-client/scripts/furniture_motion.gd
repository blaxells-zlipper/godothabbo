extends RefCounted
## Original planet-system hierarchy and 30-step orbital motion.
static func planet_offsets(planets: Array, elapsed: float, scale := 64.0) -> Dictionary:
	var positions := {}
	var result := {}
	var time := floorf(maxf(0,elapsed)*30)/30
	for planet in planets:
		var angle := deg_to_rad(float(planet.get("arcSpeed",0))*time+float(planet.get("arcOffset",0)))
		var cosine := float(planet.get("radius",0))*cos(angle)
		var sine := float(planet.get("radius",0))*sin(angle)
		var point := Vector3((cosine-sine)*scale/2,(sine+cosine)*scale/4-float(planet.get("height",0))*scale/2,-int(4*(cosine+sine)-.7))
		point += positions.get(str(planet.get("parent","")),Vector3.ZERO)
		positions[str(planet.get("name",""))] = point
		result[int(planet.id)] = point
	return result
