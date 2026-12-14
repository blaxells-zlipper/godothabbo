extends RefCounted
## Keep the authenticated account's exact gift operation across disconnects.
var owner := 0
var pending: Dictionary = {}
static func path(uid: int) -> String:return "user://native-gift-%d.json" % uid
static func valid(value: Variant,uid: int) -> bool:
	if not value is Dictionary or int(value.get("owner",0)) != uid or value.get("kind") not in ["send","open"] or not value.get("params") is Dictionary:return false
	var pattern := RegEx.new();pattern.compile("^[a-zA-Z0-9-]{16,80}$")
	if not value.get("request") is String or pattern.search(value.request) == null:return false
	var fields: Dictionary = value.params
	if value.kind == "open":return (fields.get("itemId") is float or fields.get("itemId") is int) and is_finite(float(fields.itemId)) and float(fields.itemId) == floorf(float(fields.itemId)) and int(fields.itemId) > 0 and int(fields.itemId) <= 2147483647
	for key in ["receiver","extraData","message"]:
		if not fields.get(key) is String:return false
	for key in ["pageId","offerId","spriteId","shape","ribbon"]:
		if not (fields.get(key) is int or fields.get(key) is float) or not is_finite(float(fields[key])) or float(fields[key]) != floorf(float(fields[key])):return false
	return fields.get("showSender") is bool
func reset():owner = 0;pending.clear()
func restore(uid: int) -> Dictionary:
	if uid <= 0:return {"error":"Entra al juego para consultar tus regalos."}
	if owner == uid and not pending.is_empty():return {}
	owner = uid;pending.clear()
	if not FileAccess.file_exists(path(uid)):return {}
	var value: Variant = JSON.parse_string(FileAccess.get_file_as_string(path(uid)))
	if not valid(value,uid):return {"error":"No se pudo leer la confirmación del regalo pendiente."}
	value.owner = uid
	for key in (["itemId"] if value.kind == "open" else ["pageId","offerId","spriteId","shape","ribbon"]):value.params[key] = int(value.params[key])
	pending = value;return {}
func begin(uid: int,kind: String,params: Dictionary) -> Dictionary:
	var restored := restore(uid)
	if restored.has("error"):return restored
	if not pending.is_empty():return {"error":"Confirma primero el regalo pendiente."}
	var value := {"owner":uid,"kind":kind,"params":params.duplicate(true),"request":"gift-"+Crypto.new().generate_random_bytes(16).hex_encode()}
	if not valid(value,uid):return {"error":"Los datos del regalo no son válidos."}
	var destination := ProjectSettings.globalize_path(path(uid));var temporary := destination+".tmp-"+str(OS.get_process_id())
	var file := FileAccess.open(temporary,FileAccess.WRITE)
	if file == null:return {"error":"No se pudo guardar la solicitud del regalo. No se ha enviado."}
	file.store_string(JSON.stringify(value));file.flush();var okay := file.get_error() == OK;file.close()
	if not okay or DirAccess.rename_absolute(temporary,destination) != OK:
		DirAccess.remove_absolute(temporary);return {"error":"No se pudo guardar la solicitud del regalo. No se ha enviado."}
	pending = value;return value
func clear():
	if owner <= 0 or pending.is_empty():return
	var destination := path(owner)
	if FileAccess.file_exists(destination):
		var value: Variant = JSON.parse_string(FileAccess.get_file_as_string(destination))
		if valid(value,owner) and str(value.request) == str(pending.request):DirAccess.remove_absolute(ProjectSettings.globalize_path(destination))
	pending.clear()
