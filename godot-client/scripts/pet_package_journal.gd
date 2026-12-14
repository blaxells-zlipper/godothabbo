extends RefCounted
## Save the exact package opening before sending it to the native authority.
static func path(uid: int) -> String:return "user://native-pet-package-%d.json" % uid
static func load_request(uid: int) -> Dictionary:
	if uid<=0 or not FileAccess.file_exists(path(uid)):return {}
	var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(path(uid)))
	if not data is Dictionary or int(data.get("owner",0))!=uid or not data.get("params") is Dictionary:return {"error":"pet_package_journal_invalid"}
	var params: Dictionary = data.params
	var key := RegEx.new();key.compile("^pet-package-[a-f0-9]{32}$")
	if not params.get("request") is String or key.search(params.request)==null or not params.get("name") is String or not params.get("itemId") is float and not params.get("itemId") is int:return {"error":"pet_package_journal_invalid"}
	var number := float(params.itemId)
	if not is_finite(number) or floorf(number)!=number or number<1 or number>2147483647:return {"error":"pet_package_journal_invalid"}
	params.itemId = int(number)
	return params
static func remember(uid: int, item: int, pet_name: String) -> Dictionary:
	var previous := load_request(uid)
	if not previous.is_empty():return {"error":"pet_package_recovery_required"} if not previous.has("error") else previous
	if uid<=0 or item<=0 or item>2147483647:return {"error":"pet_package_journal_invalid"}
	var params := {"itemId":item,"name":pet_name,"request":"pet-package-"+Crypto.new().generate_random_bytes(16).hex_encode()}
	var destination := ProjectSettings.globalize_path(path(uid))
	var temporary := destination+".tmp-"+str(OS.get_process_id())
	var file := FileAccess.open(temporary,FileAccess.WRITE)
	if file==null:return {"error":"pet_package_journal_unavailable"}
	file.store_string(JSON.stringify({"owner":uid,"params":params}));file.flush()
	var saved := file.get_error()==OK;file.close()
	if not saved or DirAccess.rename_absolute(temporary,destination)!=OK:
		DirAccess.remove_absolute(temporary);return {"error":"pet_package_journal_unavailable"}
	return params
static func clear(uid: int, request: String) -> void:
	if not request.is_empty() and load_request(uid).get("request","")==request:DirAccess.remove_absolute(ProjectSettings.globalize_path(path(uid)))
