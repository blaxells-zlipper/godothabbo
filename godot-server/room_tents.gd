extends RefCounted
## RoomSpecialTypes.tentAt uses a 2D rectangle, even for odd rotations/Z.
static func rectangle(item: Dictionary) -> Rect2i:
	var width := int(item.width); var length := int(item.length)
	if int(item.rot)%8 in [2,6]: var old := width; width = length; length = old
	return Rect2i(int(item.x),int(item.y),width,length)
static func at(items: Array, point: Vector2i) -> Variant:
	for item in items:
		var region := rectangle(item)
		if region.size.x > 0 and region.size.y > 0 and region.has_point(point): return region
	return null
