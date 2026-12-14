extends Node
## Inventory consumables and placed clothing/currency use the same durable
## native economy journal as purchases, with their own operation identity.
const Ui = preload("res://scripts/ui_lifecycle.gd")
var game
var generation := 0
var last_result: Dictionary = {}
func _ready():
	game.cms.session_reset.connect(func():generation += 1;last_result.clear())
	game.cms.native.event_received.connect(receive)
static func message(code: String) -> String:
	return {"room_session_required":"Entra a una sala para usar este objeto.","room_rights_required":"Necesitas permisos en esta sala.","room_owner_required":"Solo el dueño de la sala puede hacerlo.","currency_furniture_owner_required":"Este mueble pertenece a otra persona.","currency_furniture_missing":"El mueble ya no está disponible.","currency_furniture_required":"Este objeto no se puede canjear por monedas.","clothing_owner_required":"Este mueble de ropa pertenece a otra persona.","clothing_definition_missing":"No se encontró el conjunto original de esta prenda. El mueble se conserva.","paint_owner_required":"El revestimiento pertenece a otra persona.","furniture_reserved_for_trade":"Termina el intercambio antes de usar este objeto.","operation_request_conflict":"La solicitud corresponde a otra acción.","database_commit_uncertain":"Falta confirmar la acción. Reintenta la solicitud pendiente para comprobarla sin repetir el consumo.","database_unavailable":"No se pudo consultar el resultado. La solicitud queda guardada para reintentar."}.get(code,code)
func show(id: int,action: String):
	if not game.native_room.active:return
	var token := generation;var uid := int(game.self_id);var room := int(game.native_room.room_id)
	var content = game.services.window("item_use",{"paint":"Aplicar revestimiento","clothing":"Canjear ropa","exchange":"Canjear mueble"}.get(action,"Usar objeto"),Vector2i(420,330))
	var feedback = game.services.note(content,"Consultando el objeto…")
	var params := {"itemId":id,"roomId":room,"action":action}
	var result: Dictionary = await game.cms.native.request("economy.clothing.owned" if action == "clothing" else "economy.items.preview",{} if action == "clothing" else params)
	if token != generation or uid != int(game.self_id) or room != int(game.native_room.room_id) or not Ui.current(content):return
	if result.has("error"):feedback.text = message(str(result.error));return
	if action == "clothing":feedback.text = "Este mueble desbloquea su conjunto original de ropa. Si ya lo tienes, conservarás el mueble."
	elif action == "paint":feedback.text = "Aplicar el revestimiento a esta sala consume una unidad."
	else:feedback.text = "Canjear este mueble consume el objeto y entrega %d %s." % [int(result.get("amount",0)),"créditos" if int(result.get("currencyId",-1)) == -1 else "puntos"]
	var submit = game.services.button(content,"Confirmar",func():pass)
	submit.pressed.connect(func():
		submit.disabled = true
		var payload := params.duplicate(true);payload.request = "item-"+Crypto.new().generate_random_bytes(16).hex_encode()
		var response: Dictionary = await game.native_economy.purchase("clothing" if action == "clothing" else "item",payload)
		if token != generation or uid != int(game.self_id) or not Ui.current(feedback):return
		last_result = response.duplicate(true)
		feedback.text = message(str(response.error)) if response.has("error") else ("Ya tenías este conjunto. Conservas el mueble." if action == "clothing" and not response.get("redeemed",response.get("purchase",{}).get("redeemed",true)) else "Acción completada.")
		if Ui.current(submit):submit.disabled = false)
	game.services.button(content,"Reintentar acción pendiente",func():
		var response: Dictionary = await game.native_economy.retry_pending()
		if token != generation or uid != int(game.self_id) or not Ui.current(feedback):return
		last_result = response.duplicate(true);feedback.text = message(str(response.error)) if response.has("error") else "Acción confirmada.")
	game.services.button(content,"Mis cosas",game.services.show_inventory)
func receive(topic: String,data: Dictionary):
	if not game.native_room.enabled:return
	if topic=="inventory.changed" and int(data.get("userId",0))==int(game.self_id):game.native_room.load_inventory()
	if topic == "inventory.removed" and int(data.get("userId",0)) == int(game.self_id):
		for id in data.get("itemIds",[data.get("itemId",0)]):game.services.inventory.erase(int(id))
		game.services.refresh_inventory()
	if topic == "clothing.changed":
		game.native_room.load_inventory()
		game.services.notify("Tu guardarropa se ha actualizado.")
