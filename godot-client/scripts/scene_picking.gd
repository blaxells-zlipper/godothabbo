extends RefCounted
## Choose the visible interactive layer using the same absolute depth and tree
## order as CanvasItems. Dictionary insertion order is not rendering order.
static func pick(units: Dictionary, objects: Dictionary, point: Vector2) -> Dictionary:
	var found := {}
	for object in objects.values():
		if not is_instance_valid(object) or object.is_terrain or not object.is_visible_in_tree():continue
		var hit: Dictionary = object.hit_layer(point)
		if not hit.is_empty():found = front(found,{"kind":"furniture","object":object,"canvas":hit.canvas,"z":int(hit.z)})
	for actor in units.values():
		if not is_instance_valid(actor) or not actor.is_visible_in_tree() or not actor.hit_test(point):continue
		found = front(found,{"kind":"avatar","object":actor,"canvas":actor,"z":actor.z_index})
	return found

static func front(previous: Dictionary, candidate: Dictionary) -> Dictionary:
	if previous.is_empty() or int(candidate.z) > int(previous.z):return candidate
	if int(candidate.z) == int(previous.z) and candidate.canvas.is_greater_than(previous.canvas):return candidate
	return previous
