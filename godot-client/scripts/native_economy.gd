extends Node
const OPERATIONS := {"equipment":"economy.equipment.buy","catalog":"economy.catalog.buy","item":"economy.items.redeem","clothing":"economy.clothing.redeem","target":"economy.target.buy","camera_frame":"camera.buy","camera_gallery":"camera.publish"}
const FIELDS := {"equipment":["key","color","hex"],"catalog":["pageId","offerId","quantity","groupId","extraData"],"item":["itemId","roomId","action"],"clothing":["itemId"],"target":["offerId","quantity"],"camera_frame":["captureId"],"camera_gallery":["captureId"]}
var game
var backend
var generation := 0
var sequence := 0
var pending_purchase: Dictionary = {}
var buying := false
var refreshing := false
var clock := 0.0
var pending_owner := 0

func _ready() -> void: backend.event_received.connect(receive)

func reset() -> void:
	generation += 1; sequence = 0; pending_purchase.clear(); pending_owner = 0; buying = false; refreshing = false; clock = 0.0
	game.hud.balances = ["",""]
	game.services.refresh_catalog_wallet()
	game.equipment.reset()
	game.services.native_catalog_generation += 1; game.services.native_offer_generation += 1; game.services.native_offer_cursor = 0
	game.services.catalog_pages.clear(); game.services.offers.clear(); game.services.catalog_page = -1
	for key in ["equipment","equipment_shop","appearance","catalog","purchase","item_use","target_offer"]:
		if is_instance_valid(game.services.windows.get(key)): game.services.windows[key].queue_free()

func activate() -> void:
	restore_pending(); refresh()

func pending_path() -> String: return "user://native-purchase-%d.json" % game.self_id

func restore_pending() -> void:
	if pending_owner != int(game.self_id): pending_purchase.clear()
	pending_owner = int(game.self_id)
	if pending_owner <= 0 or not pending_purchase.is_empty() or not FileAccess.file_exists(pending_path()): return
	var cached = JSON.parse_string(FileAccess.get_file_as_string(pending_path()))
	if not cached is Dictionary or int(cached.get("userId",0)) != pending_owner or not cached.get("params") is Dictionary: return
	var params: Dictionary = cached.params
	if not params.get("request") is String: return
	var kind := str(params.get("kind","equipment"))
	if kind == "equipment" and not params.get("key") is String: return
	if not OPERATIONS.has(kind): return
	if kind in ["item","clothing"]:
		if not positive_id(params.get("itemId")):return
		if kind == "item" and (not positive_id(params.get("roomId")) or params.get("action") not in ["paint","exchange"]):return
	if kind == "catalog":
		if params.has("extraData") and not params.extraData is String:return
		for key in ["pageId","offerId","quantity"]:
			if not (params.get(key) is int or params.get(key) is float) or float(params[key]) != floorf(float(params[key])) or int(params[key]) <= 0: return
		if params.has("groupId") and (not (params.groupId is int or params.groupId is float) or float(params.groupId) != floorf(float(params.groupId)) or int(params.groupId) < 0):return
	if kind=="target" and (not positive_id(params.get("offerId")) or not positive_id(params.get("quantity"))):return
	if kind in ["camera_frame","camera_gallery"]:
		var capture: Variant = params.get("captureId")
		if not capture is String or capture.length()!=32 or not capture.is_valid_hex_number():return
	var pattern := RegEx.new(); pattern.compile("^[a-zA-Z0-9-]{16,80}$")
	if pattern.search(params.request) != null: pending_purchase = params.duplicate(true)

static func positive_id(value: Variant) -> bool:
	return (value is int or value is float) and is_finite(float(value)) and float(value) == floorf(float(value)) and value > 0 and value < 2147483647

func save_pending() -> bool:
	# No password, ticket or wallet value is written here. Save the requested
	# operation before sending it so a process crash can recover the same key.
	var path := ProjectSettings.globalize_path(pending_path())
	var temporary := path+".tmp-"+str(OS.get_process_id())
	var file := FileAccess.open(temporary,FileAccess.WRITE)
	if file == null: return false
	file.store_string(JSON.stringify({"userId":pending_owner,"params":pending_purchase})); file.flush()
	var saved := file.get_error() == OK; file.close()
	if saved and DirAccess.rename_absolute(temporary,path) == OK: return true
	DirAccess.remove_absolute(temporary); return false

func forget_pending() -> void:
	var path := pending_path()
	if FileAccess.file_exists(path):
		var cached = JSON.parse_string(FileAccess.get_file_as_string(path))
		# An older response must never delete a different process's newer key.
		if cached is Dictionary and cached.get("params") is Dictionary and cached.params.get("request") == pending_purchase.get("request"): DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
	pending_purchase.clear()

func _process(delta: float) -> void:
	if not game.native_room.active or not backend.online: return
	clock += delta
	if clock >= 5.0 and not refreshing: refresh()

func accept_wallet(data: Dictionary) -> void:
	if not game.native_room.enabled or int(data.get("userId",0)) != game.self_id or int(data.get("sequence",0)) < sequence: return
	sequence = int(data.sequence)
	game.hud.balances[0] = str(int(data.credits)); game.hud.balances[1] = str(int(data.currencies.get("5",0)))
	game.services.refresh_catalog_wallet()

func refresh() -> Dictionary:
	var token := generation
	while refreshing and token == generation: await get_tree().process_frame
	if token != generation or not game.native_room.enabled: return {"error":"La sesión cambió.","cancelled":true}
	refreshing = true; clock = 0.0
	var result: Dictionary = await backend.request("economy.wallet")
	if token != generation or not game.native_room.enabled: return {"error":"La sesión cambió.","cancelled":true}
	refreshing = false
	if not result.has("error"): accept_wallet(result)
	return result

func receive(topic: String, data: Dictionary) -> void:
	if topic == "economy.wallet": accept_wallet(data)

static func message(error: String) -> String:
	if error == "furniture_graphic_unavailable":return "Este objeto no está disponible porque sus gráficos originales no se pudieron recuperar. No se ha realizado ningún cobro."
	if error.begins_with("catalog_"):
		if error.begins_with("catalog_limited_"):
			return {"catalog_limited_sold_out":"Este mueble limitado está agotado.","catalog_limited_daily_total":"Alcanzaste el límite diario de compras de muebles limitados.","catalog_limited_daily_item":"Alcanzaste el límite diario de este mueble limitado.","catalog_limited_storage_pending":"El almacenamiento de números limitados necesita preparación.","catalog_limited_generation_pending":"Esta edición necesita preparar sus números antes de venderse."}.get(error,"No se pudo comprar este mueble limitado.")
		return {"catalog_group_required":"Selecciona un grupo al que pertenezcas para comprar este mueble.","catalog_special_delivery_pending":"Ese artículo todavía no está disponible en esta tienda.","catalog_multibuy_unavailable":"Este artículo se compra de uno en uno.","catalog_page_unavailable":"Esa sección no está disponible para tu cuenta.","catalog_offer_unavailable":"La oferta ya no está disponible.","catalog_insufficient_balance":"No tienes saldo suficiente para esta compra.","catalog_inventory_full":"Tu inventario está lleno.","catalog_club_required":"Necesitas una suscripción de club activa.","catalog_purchase_rate_limited":"Espera un segundo antes de volver a comprar."}.get(error,"No se pudo cargar la oferta.")
	return {"database_commit_uncertain":"No se confirmó la compra. Reintenta la compra pendiente para consultar el resultado sin volver a cobrar.","database_unavailable":"No se pudo consultar la compra. Conservamos la solicitud para reintentar.","purchase_committed_refresh_required":"La compra se guardó. Actualiza el monedero para ver el saldo.","purchase_request_conflict":"Esa solicitud corresponde a otra compra.","pending_purchase_required":"Resuelve primero la compra pendiente antes de empezar otra compra.","native_economy_session_required":"Entra a una sala nativa para consultar el monedero.","account_owned_by_legacy_service":"Cierra la sesión del emulador antes de usar esta tienda."}.get(error,error)

func equipment_request(action: String, params: Dictionary) -> Dictionary:
	if action == "buy": return await purchase("equipment",params)
	var token := generation
	var result: Dictionary = await backend.request("economy.equipment."+action,params)
	if token != generation or not game.native_room.enabled: return {"error":"La sesión cambió.","cancelled":true}
	if str(result.get("error","")) in ["catalog_reward_definition_missing","invalid_catalog_bundle","catalog_delivery_streaming_required"]:forget_pending()
	if result.has("error"): result.error = message(str(result.error))
	return result

func retry_pending() -> Dictionary:
	restore_pending()
	if pending_purchase.is_empty(): return {"error":"No hay una compra pendiente."}
	return await purchase(str(pending_purchase.get("kind","equipment")),pending_purchase)

func purchase(kind: String, params: Dictionary) -> Dictionary:
	if not OPERATIONS.has(kind): return {"error":"Tipo de operación no disponible."}
	if buying: return {"error":"Espera a que termine la compra."}
	var token := generation
	var fields := params.duplicate(true)
	var keys: Array = FIELDS[kind]
	for key in fields.keys():
		if key not in keys and key != "request": fields.erase(key)
	fields.kind = kind; restore_pending()
	if not pending_purchase.is_empty():
		if str(pending_purchase.get("kind","equipment")) != kind: return {"error":message("pending_purchase_required")}
		for key in keys:
			if fields.get(key,0 if key == "groupId" else ("" if key == "extraData" else null)) != pending_purchase.get(key,0 if key == "groupId" else ("" if key == "extraData" else null)): return {"error":message("pending_purchase_required")}
		fields = pending_purchase.duplicate(true)
	else: pending_purchase = fields.duplicate(true)
	if not save_pending(): return {"error":"No se pudo guardar la solicitud pendiente. La compra no se envió."}
	buying = true
	var payload := fields.duplicate(true); payload.erase("kind")
	var result: Dictionary = await backend.request(OPERATIONS[kind],payload)
	if token != generation or not game.native_room.enabled: return {"error":"La sesión cambió.","cancelled":true}
	buying = false
	if result.has("wallet") and not result.wallet.has("error"): accept_wallet(result.wallet)
	if result.get("error") == "furniture_graphic_unavailable":forget_pending()
	if str(result.get("error","")) in ["catalog_group_required","group_member_required","group_not_found"]:forget_pending()
	if kind in ["item","clothing"] and str(result.get("error","")) in ["invalid_item_use","invalid_clothing_request","invalid_operation_request","operation_request_conflict","item_use_missing","item_use_unavailable","item_action_mismatch","item_owner_required","currency_furniture_missing","clothing_item_missing","clothing_definition_missing","clothing_owner_required","room_rights_required","room_session_required","room_authority_not_migrated"]:forget_pending()
	if not result.has("error") or result.has("purchase") or str(result.error) in ["No tienes suficientes créditos.","Tu inventario está lleno (1000 objetos).","Prenda incompatible con tu personaje.","Prenda no disponible.","Color no válido.","purchase_request_conflict","invalid_purchase_request","invalid_purchase_parameters","invalid_catalog_purchase","catalog_special_delivery_pending","catalog_multibuy_unavailable","catalog_page_unavailable","catalog_offer_unavailable","catalog_insufficient_balance","catalog_inventory_full","catalog_club_required","catalog_limited_sold_out","catalog_limited_daily_total","catalog_limited_daily_item"]: forget_pending()
	if kind=="target" and str(result.get("error","")) in ["invalid_target_offer_purchase","target_offer_unavailable","target_offer_limit_reached","target_offer_definition_missing","target_offer_price_changed"]:forget_pending()
	if kind in ["camera_frame","camera_gallery"] and str(result.get("error","")) in ["camera_invalid_purchase","camera_insufficient_balance","camera_capture_not_found","camera_permission","camera_disabled","camera_original_item_missing","camera_original_item_configuration_invalid","camera_publish_wait","operation_request_conflict"]:forget_pending()
	if kind in ["catalog","item","clothing","target"] and (not result.has("error") or result.has("purchase")): game.native_room.load_inventory()
	if kind in ["catalog","target"] and (not result.has("error") or result.has("purchase")) and game.companions != null and is_instance_valid(game.services.windows.get("companions")):game.companions.load_native_inventory()
	if result.has("error"): result.error = message(str(result.error))
	return result
