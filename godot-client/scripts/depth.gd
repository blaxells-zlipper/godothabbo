extends RefCounted
## Same depth vector as Nitro (-135,30,0), including its native Z scale.
static func value(tile: Vector3, origin: Vector2, relative := 0.0) -> float:
	return (tile.x-origin.x+tile.y-origin.y)*sqrt(0.375)+tile.z/sqrt(6.0)-relative

static func index(tile: Vector3, origin: Vector2, relative := 0.0) -> int:
	return clampi(roundi(value(tile,origin,relative)*24),-4095,4095)
