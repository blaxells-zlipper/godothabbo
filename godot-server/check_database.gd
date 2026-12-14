extends SceneTree
func _initialize() -> void:
	call_deferred("run")
func run() -> void:
	var path := ProjectSettings.globalize_path("res://../.local-hotel/private/godot-server.json")
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("--config="):path = argument.trim_prefix("--config=")
	var config = JSON.parse_string(FileAccess.get_file_as_string(path))
	var db = preload("res://mysql.gd").new(self)
	var connected: bool = await db.connect_database(config.database)
	print("DATABASE connected=",connected," error=",db.error)
	var valid := false
	if connected:
		var probe: Dictionary = await db.query("SELECT DATABASE() AS db,@@port AS port,COUNT(*) AS definitions FROM items_base")
		valid = not probe.has("error") and probe.rows.size() == 1 and str(probe.rows[0].db) == str(config.database.database) and int(probe.rows[0].port) == int(config.database.port) and int(probe.rows[0].definitions) > 0
		print("DATABASE identity_and_definitions=",valid)
	quit(0 if valid else 1)
