extends Node
var game
var backend
var state: Dictionary = {}
var generation := 0
var busy := false
var refreshing := false
var cancelling := false
var retired_keys: Dictionary = {}
var retired_order: Array[String] = []

func _ready() -> void: backend.event_received.connect(receive)

func retire(key: String) -> void:
	if key.is_empty() or retired_keys.has(key): return
	retired_keys[key] = true; retired_order.append(key)
	if retired_order.size() > 512: retired_keys.erase(retired_order.pop_front())

func reset(preserve_retired := false) -> void:
	if preserve_retired: retire(str(state.get("key","")))
	generation += 1; state.clear(); busy = false; refreshing = false; cancelling = false
	if not preserve_retired: retired_keys.clear(); retired_order.clear()
	game.services.trade.clear()
	if is_instance_valid(game.services.windows.get("trade")): game.services.windows.trade.queue_free()

static func message(error: String) -> String:
	return {"trade_not_allowed_here":"Los intercambios no están permitidos aquí.","trade_start_rate_limited":"Espera unos segundos antes de iniciar otro intercambio.","trade_account_disabled":"Una de las cuentas no tiene habilitados los intercambios.","trade_already_open":"Uno de los jugadores ya está intercambiando.","trade_target_unavailable":"Ese jugador no está disponible para intercambiar.","trade_target_not_in_room":"Ese jugador ya no está en esta sala.","trade_item_not_available":"Ese objeto no está disponible para intercambiar.","trade_offer_locked":"Retira tu aceptación antes de quitar objetos.","trade_offer_changed":"La oferta cambió. Revísala antes de aceptar.","trade_both_accept_required":"Ambos deben aceptar la oferta antes de confirmar.","trade_item_changed":"Un objeto cambió. Cancela y revisa el intercambio.","furniture_reserved_for_trade":"Ese objeto está reservado en un intercambio.","database_commit_uncertain":"No se confirmó el guardado. Consulta el intercambio para recuperar su resultado.","trade_participant_left":"Un participante salió de la sala.","native_trade_session_required":"Entra a una sala nativa para intercambiar."}.get(error,"No se pudo completar el intercambio.")

func activate() -> void: reload()

func request_cancel() -> void:
	cancelling = true; var token := generation
	while busy and token == generation: await get_tree().process_frame
	if token != generation or not game.native_room.enabled: return
	var result := await action("cancel")
	if result.has("error") and token == generation:
		cancelling = false
		if state.get("status") == "active" and not is_instance_valid(game.services.windows.get("trade")): game.services.show_trade()

func reload() -> Dictionary:
	if refreshing: return {"pending":true}
	refreshing = true; var token := generation; var previous_key := str(state.get("key",""))
	var result: Dictionary = await backend.request("trade.current")
	if token != generation or not game.native_room.enabled: return {"cancelled":true}
	refreshing = false
	if not result.has("error") and not result.get("empty",false): apply_reply(result,previous_key)
	return result

func action(method: String, params: Dictionary = {}) -> Dictionary:
	if busy: return {"error":"Espera a que termine la acción."}
	busy = true; var token := generation; var fields := params.duplicate(true); var previous_key := str(state.get("key",""))
	if method != "start":
		if state.is_empty(): busy = false; return {"error":"No hay un intercambio abierto."}
		fields.key = state.key; fields.revision = int(state.revision)
	var result: Dictionary = await backend.request("trade."+method,fields)
	if token != generation or not game.native_room.enabled: return {"cancelled":true}
	busy = false
	if result.has("error"):
		game.services.notify(message(str(result.error)))
		if result.error in ["database_commit_uncertain","trade_offer_changed"]: reload()
	elif result.has("key"): apply_reply(result,previous_key)
	return result

func apply_reply(data: Dictionary, previous_key: String) -> void:
	# Events can arrive while an older request awaits its reply. That reply
	# must not replace a newer trade opened by the other participant.
	var current_key := str(state.get("key",""))
	if current_key != previous_key and str(data.get("key","")) != current_key: return
	apply(data)

func receive(topic: String, data: Dictionary) -> void:
	if topic == "trade.state" and game.native_room.enabled: apply(data)

func apply(data: Dictionary) -> void:
	if not data.get("members") is Array or not data.members.any(func(entry):return int(entry.id) == game.self_id): return
	if retired_keys.has(str(data.key)): return
	if not game.native_room.active or int(data.get("roomId",0)) != int(game.native_room.room_id): return
	if str(state.get("key","")) == str(data.key):
		if int(data.sequence) < int(state.get("sequence",0)): return
		# Restart recovery can mark a durable active state cancelled without
		# increasing its JSON sequence. Terminal states never become active.
		if int(data.sequence) == int(state.get("sequence",0)) and (state.get("status") != "active" or data.status == "active"): return
	var was_active: bool = state.get("status") == "active"
	var inventory_changed: bool = state.get("key") != data.key or int(state.get("revision",-1)) != int(data.revision)
	if not state.is_empty() and str(state.key) != str(data.key):
		# A receipt read can broadcast an older terminal trade after the next
		# trade has opened. Keep enough retired keys for all in-flight replies
		# under the transport's 30 requests/second and 12-second timeout.
		retire(str(state.key))
	state = data.duplicate(true)
	if str(state.status) != "active":
		cancelling = false
		game.services.trade.clear()
		if is_instance_valid(game.services.windows.get("trade")): game.services.windows.trade.queue_free()
		game.native_room.load_inventory(); game.native_economy.refresh()
		if was_active: game.status.text = "Intercambio completado." if state.status == "completed" else "El intercambio se canceló. Tus objetos siguen en el inventario."
		return
	var trade := {"other":0,"accepted":{},"confirmed":{},"items":{},"confirmation":state.phase == "confirm"}
	for entry in state.members:
		var uid := int(entry.id)
		if uid != game.self_id: trade.other = uid
		trade.accepted[uid] = bool(entry.accepted); trade.confirmed[uid] = bool(entry.confirmed); trade.items[uid] = entry.items
	game.services.trade = trade
	if not cancelling and not is_instance_valid(game.services.windows.get("trade")): game.services.show_trade()
	else: game.services.refresh_trade()
	# Reserved rows remain owned in SQL, but leave the usable inventory just
	# as the original trade window removes them from ItemsComponent.
	for entry in state.members:
		if int(entry.id) == game.self_id:
			for item in entry.items: game.services.inventory.erase(int(item.id))
	if inventory_changed: game.native_room.load_inventory()
