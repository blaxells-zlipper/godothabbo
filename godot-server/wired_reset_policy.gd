extends RefCounted
## Values come from the installed original classes' virtual method, not a
## guessed list based on furniture appearance or native handler availability.
static var data: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://data/wired-reset-policy.json"))
static func allowed(kind: String) -> bool:
	return bool(data.definitions.get(kind.to_lower(),data.definitions[str(data.fallback)]))
