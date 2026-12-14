extends Node
## Original FX confirmation and owned selection; never grants an arbitrary ID.
const Ui = preload("res://scripts/ui_lifecycle.gd")
var game
var busy := false;var generation := 0
var last_result: Dictionary = {};var pending: Dictionary = {};var pending_owner := 0
var texts: Dictionary = {}
func text(key: String,fallback: String) -> String:
	if texts.is_empty():
		if not game.services.room_texts.is_empty():texts = game.services.room_texts
		else:texts = game.bank.json_file(game.bank.root.path_join("gamedata/ExternalTexts.json"));game.services.room_texts = texts
	return str(texts.get(key,fallback))
func effect_name(id: int) -> String:return text("fx_"+str(id),"Efecto "+str(id))
func _ready():game.cms.session_reset.connect(func():generation += 1;busy = false;pending.clear();pending_owner = 0)
func path(uid: int) -> String:return "user://native-effects-%d.json" % uid
func restore():
	var uid := int(game.self_id)
	if pending_owner == uid:return
	pending_owner = uid;pending.clear()
	if uid <= 0 or not FileAccess.file_exists(path(uid)):return
	var value: Variant = JSON.parse_string(FileAccess.get_file_as_string(path(uid)))
	if value is Dictionary and int(value.get("owner",0)) == uid and value.get("itemId") is float and int(value.itemId) > 0 and float(value.itemId) == float(int(value.itemId)):pending = value
func save() -> bool:
	var destination := ProjectSettings.globalize_path(path(pending_owner));var temporary := destination+".tmp-"+str(OS.get_process_id());var file := FileAccess.open(temporary,FileAccess.WRITE)
	if file == null:return false
	file.store_string(JSON.stringify(pending));file.flush();var okay := file.get_error() == OK;file.close()
	if okay and DirAccess.rename_absolute(temporary,destination) == OK:return true
	DirAccess.remove_absolute(temporary);return false
func forget():
	if pending_owner > 0:DirAccess.remove_absolute(path(pending_owner))
	pending.clear()
func fail(error: String,feedback: Label) -> Dictionary:
	last_result = {"error":error};game.status.text = message(error)
	if Ui.current(feedback):feedback.text = message(error)
	return last_result
static func message(error: String) -> String:
	var additional := {"effect_operation_busy":"Espera a que termine la operación actual.","pending_effect_box_required":"Comprueba primero la caja pendiente.","effect_request_storage_unavailable":"No se pudo guardar la solicitud. La caja no se ha abierto.","furniture_graphic_unavailable":"El gráfico original de esta caja no está disponible. La caja se conserva.","outdoor_furniture_protected":"Usa esta caja dentro de una sala."}
	if additional.has(error):return str(additional[error])
	return {"effect_not_owned":"Ese efecto no está en tu inventario.","effect_expired":"Este efecto se ha agotado.","effect_box_owner_required":"Solo el propietario puede abrir esta caja.","effect_box_already_owned":"Ya tienes este efecto. La caja se conserva.","furniture_not_found":"La caja ya no está en esta sala.","effect_box_required":"Ese objeto no es una caja de efectos.","room_session_required":"Entra a una sala para consultar tus efectos.","native_effect_inventory_not_enabled":"Los efectos todavía no están disponibles en esta conexión.","effects_transaction_storage_required":"El almacenamiento de efectos necesita preparación.","database_commit_uncertain":"No se confirmó el resultado. Entra de nuevo a la sala y comprueba la caja pendiente.","database_unavailable":"No se pudo consultar el resultado. Conservamos la caja pendiente para reintentar."}.get(error,"No se pudo completar la operación de efectos.")
func confirm(id: int) -> Dictionary:
	restore()
	if busy:return {"error":"effect_operation_busy"}
	if not pending.is_empty() and int(pending.itemId) != id:show();return {"error":"pending_effect_box_required"}
	if game.objects.has(id) and int(game.objects[id].owner_id) != int(game.self_id):game.services.notify(message("effect_box_owner_required"));return {"unchanged":true}
	var content: VBoxContainer = game.services.window("effect_box",text("effectbox.header.title","Usar caja de efectos"),Vector2i(420,230))
	game.services.note(content,text("effectbox.header.description","Al usar esta caja obtendrás su efecto y la caja desaparecerá."))
	var feedback: Label = game.services.note(content,"");var buttons: HBoxContainer = game.services.row(content)
	game.services.button(buttons,text("generic.cancel","Cancelar"),func():game.services.windows.effect_box.hide())
	game.services.button(buttons,text("generic.ok","Usar"),func():consume(id,feedback))
	return {"effectBox":true}
func consume(id: int,feedback: Label = null) -> Dictionary:
	restore()
	if busy:return fail("effect_operation_busy",feedback)
	if not pending.is_empty() and int(pending.itemId) != id:return fail("pending_effect_box_required",feedback)
	if not game.native_room.active:return fail("room_session_required",feedback)
	pending = {"owner":int(game.self_id),"itemId":id}
	if not save():return fail("effect_request_storage_unavailable",feedback)
	busy = true;var token := generation;var uid := int(game.self_id)
	var result: Dictionary = await game.cms.native.request("effects.box",{"itemId":id})
	if token != generation or uid != int(game.self_id):return {"cancelled":true}
	busy = false;last_result = result
	if not result.has("error") or str(result.error) in ["effect_box_required","effect_box_owner_required","furniture_not_found","invalid_furniture","furniture_graphic_unavailable","outdoor_furniture_protected"]:forget()
	var text := message(str(result.error)) if result.has("error") else message(str(result.reason)) if result.has("reason") else "Efecto añadido a Mis efectos."
	if Ui.current(feedback):feedback.text = text
	game.status.text = text
	if not result.has("error"):game.native_room.load_inventory()
	return result
func show():
	restore();var token := generation
	var content: VBoxContainer = game.services.window("effects","Mis efectos",Vector2i(520,420));var feedback: Label = game.services.note(content,"Cargando efectos…")
	if not pending.is_empty():
		var pending_id := int(pending.itemId)
		game.services.button(content,"Comprobar caja pendiente",func():consume(pending_id,feedback))
	var choices: ItemList = game.services.list(content)
	var controls: HBoxContainer = game.services.row(content)
	game.services.button(controls,"Usar efecto",func():
		var selected = choices.get_selected_items()
		if not selected.is_empty():select_effect(int(choices.get_item_metadata(selected[0]).id),feedback))
	game.services.button(controls,"Quitar efecto",func():select_effect(0,feedback))
	game.services.button(controls,"Actualizar",show)
	var result: Dictionary = await game.cms.native.request("effects.inventory",{})
	if token != generation or not Ui.current(content):return
	last_result = result
	if result.has("error"):feedback.text = message(str(result.error));return
	feedback.text = "Selecciona uno de tus efectos."
	for effect in result.effects:
		choices.add_item("%s · %s" % [effect_name(int(effect.id)),"permanente" if effect.permanent else "%d disponibles" % maxi(0,int(effect.quantity))])
		choices.set_item_metadata(choices.item_count-1,effect)
		if int(effect.id) == int(result.selected):choices.select(choices.item_count-1)
func select_effect(id: int,feedback: Label) -> Dictionary:
	if busy:return {"error":"effect_operation_busy"}
	busy = true;var token := generation
	var result: Dictionary = await game.cms.native.request("effects.enable",{"effectId":id})
	if token != generation:return {"cancelled":true}
	busy = false;last_result = result
	if Ui.current(feedback):feedback.text = message(str(result.error)) if result.has("error") else "Efecto actualizado."
	return result
