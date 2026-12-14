extends RefCounted

static func key(id: int, pet: bool) -> int:
	# Separate namespaces remain exact JSON integers and never collide with a
	# positive authenticated player ID, or with the other entity kind.
	return -(2*id+(2 if pet else 1))
