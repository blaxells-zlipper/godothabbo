extends Node
const Ui = preload("res://scripts/ui_lifecycle.gd")
var game
var busy := false;var generation := 0;var view_generation := 0
var pending := {};var pending_owner := 0
var last_method := "";var last_result := {};var last_receipt := {}
var inventory: ItemList;var boxes: ItemList;var cursor := 0
func _ready():game.cms.session_reset.connect(func():generation += 1;view_generation += 1;busy = false;pending.clear();pending_owner = 0;last_receipt.clear())
func path(uid: int) -> String:return "user://native-recycler-%d.json" % uid
func restore():
	var uid := int(game.self_id)
	if pending_owner == uid:return
	pending_owner = uid;pending.clear()
	if uid <= 0 or not FileAccess.file_exists(path(uid)):return
	var value: Variant = JSON.parse_string(FileAccess.get_file_as_string(path(uid)))
	if value is Dictionary and int(value.get("owner",0)) == uid and value.get("params") is Dictionary and str(value.get("method","")) in ["recycler.recycle","recycler.open"]:pending = value
func save() -> bool:
	var destination := ProjectSettings.globalize_path(path(pending_owner));var temporary := destination+".tmp-"+str(OS.get_process_id());var file := FileAccess.open(temporary,FileAccess.WRITE)
	if file == null:return false
	file.store_string(JSON.stringify(pending));file.flush();var okay := file.get_error() == OK;file.close()
	if okay and DirAccess.rename_absolute(temporary,destination) == OK:return true
	DirAccess.remove_absolute(temporary);return false
func message(error: String) -> String:
	return {"native_recycler_not_enabled":"El reciclaje nativo todavía no está habilitado.","recycler_disabled":"El reciclaje está cerrado en este momento.","recycler_prize_definition_missing":"Falta configurar los premios del reciclaje. Conservas tus muebles.","recycler_selection_too_small":"Selecciona al menos el número indicado de objetos.","recycler_item_not_owned":"Algún objeto ya no está en tu inventario.","recycler_item_forbidden":"Uno de los objetos no admite reciclaje.","recycler_item_reserved":"Un objeto está reservado en un intercambio.","invalid_recycler_selection":"Revisa los objetos seleccionados.","room_owner_required":"Solo el propietario de la sala puede abrir esta caja.","room_session_required":"Entra en la sala donde está colocada la caja.","recycler_box_not_found":"La caja ya no está disponible.","recycler_reward_definition_missing":"El premio de la caja necesita completar su configuración. Conservas la caja.","reward_special_delivery_pending":"Ese premio todavía necesita su entrega específica. Conservas la caja.","database_commit_uncertain":"Falta confirmar la operación. Comprueba la solicitud pendiente."}.get(error,"No se pudo completar el reciclaje. Comprueba su estado antes de repetir.")
func send(method: String,params: Dictionary = {}) -> Dictionary:
	if busy:return {"error":"request_in_progress"}
	var token := generation;busy = true;var result: Dictionary = await game.cms.native.request(method,params)
	if token != generation:return {"cancelled":true}
	busy = false;last_method = method;last_result = result
	if result.has("error"):game.status.text = message(str(result.error))
	return result
func show(after := 0):
	restore();view_generation += 1;var token := view_generation
	var content = game.moderation_windows.dialog("Reciclaje",Vector2i(640,600));var status = game.services.note(content,"Cargando objetos y premios…")
	inventory = game.services.list(content);inventory.select_mode = ItemList.SELECT_MULTI
	var chosen := inventory
	var recycle_button = game.add_button(content,"Reciclar selección",func():
		var ids: Array = []
		for index in chosen.get_selected_items():ids.append(int(chosen.get_item_metadata(index).id))
		perform("recycler.recycle",{"items":ids}))
	recycle_button.disabled = true
	game.add_button(content,"Cajas de esta sala",show_boxes)
	game.add_button(content,"Mis cosas",game.services.show_inventory)
	if not pending.is_empty():game.add_button(content,"Comprobar reciclaje pendiente",retry)
	var more = game.add_button(content,"Más objetos",func():pass);more.disabled = true
	more.pressed.connect(func():
		if not Ui.current(chosen) or not Ui.current(more) or more.disabled:return
		more.disabled = true
		var next := await send("recycler.state",{"after":cursor})
		if token != view_generation or not Ui.current(chosen) or not Ui.current(more) or next.get("cancelled",false):return
		if next.has("error"):
			more.disabled = false
			if Ui.current(status):status.text = message(str(next.error))
			return
		for item in next.items:chosen.add_item("%s · #%d" % [str(item.public_name),int(item.id)]);chosen.set_item_metadata(chosen.item_count-1,item)
		cursor = int(next.next);more.disabled = not bool(next.more))
	var result := await send("recycler.state",{"after":after})
	if token != view_generation or not Ui.current(status) or result.has("error") or result.get("cancelled",false):return
	status.text = "Selecciona al menos %d objetos. Se convertirán en una caja con un premio sorpresa." % int(result.minimum)
	if not result.enabled:status.text = "El reciclaje está cerrado en este momento."
	elif not result.configured:status.text = "Falta configurar los premios. Tus objetos se conservan."
	for item in result.items:chosen.add_item("%s · #%d" % [str(item.public_name),int(item.id)]);chosen.set_item_metadata(chosen.item_count-1,item)
	recycle_button.disabled = not bool(result.enabled) or not bool(result.configured)
	cursor = int(result.next);more.disabled = not bool(result.more)
	for prize in result.prizes:game.services.note(content,"Premio de rareza %d: %s" % [int(prize.rarity),str(prize.public_name)])
func show_boxes():
	restore();view_generation += 1;var token := view_generation
	var content = game.moderation_windows.dialog("Cajas de reciclaje",Vector2i(540,440));var status = game.services.note(content,"Coloca tu caja en la sala para abrirla.")
	boxes = game.services.list(content);var chosen := boxes
	var result := await send("recycler.state")
	if token != view_generation or not Ui.current(status) or result.has("error") or result.get("cancelled",false):return
	for box in result.boxes:chosen.add_item("Caja #%d · %s" % [int(box.id),str(box.extra_data)]);chosen.set_item_metadata(chosen.item_count-1,box)
	game.add_button(content,"Abrir caja seleccionada",func():
		var selected := chosen.get_selected_items()
		if not selected.is_empty():perform("recycler.open",{"roomId":int(result.get("roomId",0)),"itemId":int(chosen.get_item_metadata(selected[0]).id)}))
	game.add_button(content,"Mis cosas",game.services.show_inventory)
	game.add_button(content,"Volver a reciclaje",show)
	if not pending.is_empty():game.add_button(content,"Comprobar reciclaje pendiente",retry)
func perform(method: String,params: Dictionary):
	if busy:return
	restore()
	if not pending.is_empty():game.status.text = "Primero comprueba el reciclaje pendiente.";return
	params = params.duplicate(true);params.request = "recycler-"+Crypto.new().generate_random_bytes(16).hex_encode();pending = {"owner":pending_owner,"method":method,"params":params}
	if not save():pending.clear();game.status.text = "No se pudo guardar la solicitud de reciclaje.";return
	await retry()
func retry():
	if busy or pending.is_empty() or pending_owner != int(game.self_id):return
	var token := generation;var uid := pending_owner;var result := await send(str(pending.method),pending.params.duplicate(true))
	if token != generation or uid != int(game.self_id):return
	if result.get("success",false):
		last_receipt = result;DirAccess.remove_absolute(ProjectSettings.globalize_path(path(uid)));pending.clear();game.status.text = "Reciclaje confirmado. Revisa tus objetos."
		game.native_economy.refresh();game.native_room.load_inventory()
	elif str(result.get("error","")) in ["recycler_disabled","recycler_prize_definition_missing","recycler_selection_too_small","invalid_recycler_selection","invalid_recycler_box","recycler_item_not_owned","recycler_item_forbidden","recycler_item_reserved","recycler_box_not_found","invalid_recycler_box","recycler_reward_definition_missing","reward_special_delivery_pending","room_owner_required","room_session_required"]:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path(uid)));pending.clear()
