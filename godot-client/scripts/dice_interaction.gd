extends RefCounted
## FurnitureDiceLogic mouse rules, using the clicked original sprite tag.
static func action(state: int, tag: String) -> String:
	if tag == "activate" or state in [0,100]: return "roll"
	if tag == "deactivate": return "close"
	return ""
