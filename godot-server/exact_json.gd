extends RefCounted
## Preserve the float64 clocks encoded by PHP and the native simulation.
static func parse_string(text: String) -> Variant:
	var parser = ClassDB.instantiate("HittyExactJson")
	if parser == null:return null
	var result: Dictionary = parser.parse(text)
	return result.data if result.get("ok",false) else null
