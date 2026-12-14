extends Node
const Ui = preload("res://scripts/ui_lifecycle.gd")
const Journal = preload("res://scripts/gift_journal.gd")
var host
var game
var journal = Journal.new()
var busy := false
var generation := 0
var last_result: Dictionary = {}
var last_method := ""
func _ready():game.cms.native.event_received.connect(receive)
func reset():generation += 1;busy = false;journal.reset();last_result.clear();last_method = ""
static func error(code: String) -> String:
	return {"gift_recipient_not_found":"No se encontró ese destinatario.","gift_badge_already_owned":"El destinatario ya tiene esta placa.","gift_not_allowed":"Este artículo no se puede regalar.","gift_owner_required":"Solo el dueño de la sala puede abrir este regalo.","gift_room_owner_required":"Solo el dueño de la sala puede abrir este regalo.","gift_invalid_contents":"La caja original no tiene datos válidos. Se conserva sin modificar.","gift_session_changed":"La sala cambió; el regalo permanece sin abrir.","database_commit_uncertain":"Falta confirmar el regalo. Pulsa Reintentar; no crees otra compra.","database_unavailable":"No se pudo consultar el regalo. Conservamos la solicitud para reintentar.","pending_gift_required":"Confirma primero el regalo pendiente."}.get(code,game_error(code))
static func game_error(code: String) -> String:return preload("res://scripts/native_economy.gd").message(code)
func current(token: int,uid: int) -> bool:return token == generation and game.native_room.enabled and int(game.self_id) == uid
func compose(page: int,offer: Dictionary):
	var token := generation;var uid := int(game.self_id)
	host.serial += 1;var view_serial := int(host.serial)
	var config: Dictionary = await game.cms.native.request("economy.gifts.configuration",{})
	if not current(token,uid) or view_serial != int(host.serial):return
	if config.has("error"):game.services.notify(error(str(config.error)));return
	if not config.get("enabled",false):game.services.notify("Los regalos no están disponibles.");return
	var content = host.window("Enviar regalo");game.services.windows.gift.size = Vector2i(360,560)
	var recipient = game.services.input(content,"Nombre del destinatario")
	recipient.name = "GiftRecipient"
	var friends := OptionButton.new();friends.name = "GiftFriends";friends.add_item("Elegir un amigo");content.add_child(friends)
	for friend in game.services.friends.values():friends.add_item(str(friend.name))
	friends.item_selected.connect(func(index):
		if index > 0:recipient.text = friends.get_item_text(index))
	var card = host.card(content,"",game.local_avatar.actor_name if is_instance_valid(game.local_avatar) else "",game.local_avatar.figure if is_instance_valid(game.local_avatar) else "",true)
	card.name = "GiftMessage"
	card.text_changed.connect(func():
		var limited: String = host.limited_message(card.text)
		if card.text != limited:card.text = limited;card.set_caret_column(limited.length()))
	var wrapper := OptionButton.new();wrapper.name = "GiftWrapper";content.add_child(wrapper)
	for raw in config.get("wrappers",[])+config.get("giftFurnis",[]):
		var id := int(raw.get("spriteId",0)) if raw is Dictionary else int(raw)
		wrapper.add_item(game.services.item_name({"type":"S","sprite_id":id}),id)
	var shape := OptionButton.new();shape.name = "GiftColor";content.add_child(shape)
	for id in config.get("shapes",config.get("boxes",[])):shape.add_item("Color "+str(int(id)),int(id))
	var ribbon := OptionButton.new();ribbon.name = "GiftRibbon";content.add_child(ribbon)
	for id in config.get("ribbons",[]):ribbon.add_item("Lazo "+str(int(id)),int(id))
	var face := CheckBox.new();face.name = "GiftShowSender";face.text = "Mostrar mi nombre y mi avatar";face.button_pressed = true;content.add_child(face)
	var product_extra = game.services.input(content,"Texto del objeto o grupo, si corresponde",str(offer.get("extraData","")))
	product_extra.name = "GiftProductExtra";product_extra.visible = str(offer.get("dataKind","")) in ["trophy","badge_display"] or bool(offer.get("requiresData",false)) or bool(offer.get("requiresText",false)) or bool(offer.get("requiresGroup",false))
	var group := OptionButton.new();group.name = "GiftGroup";group.visible = bool(offer.get("requiresGroup",false));content.add_child(group)
	if group.visible:product_extra.visible = false
	var feedback = game.services.note(content,"Regalo para una persona, aunque esté desconectada.")
	var params: Callable = func():return {"pageId":page,"offerId":int(offer.id),"extraData":str(group.get_selected_id()) if group.visible else product_extra.text,"receiver":recipient.text.strip_edges(),"message":host.limited_message(card.text),"spriteId":wrapper.get_selected_id(),"shape":shape.get_selected_id(),"ribbon":ribbon.get_selected_id(),"showSender":face.button_pressed}
	game.services.button(content,"Consultar precio",func():
		var result: Dictionary = await game.cms.native.request("economy.gifts.quote",params.call())
		if not current(token,uid) or not Ui.current(feedback):return
		feedback.text = error(str(result.error)) if result.has("error") else "%d créditos · %d puntos" % [int(result.get("credits",0)),int(result.get("points",0))])
	var send = game.services.button(content,"Comprar y enviar",func():pass);send.name = "GiftSend"
	send.disabled = wrapper.item_count == 0 or shape.item_count == 0 or ribbon.item_count == 0 or group.visible
	send.pressed.connect(func():
		if busy or recipient.text.strip_edges().is_empty():return
		send.disabled = true
		var result: Dictionary = await perform("send",params.call())
		if current(token,uid) and Ui.current(feedback):feedback.text = error(str(result.error)) if result.has("error") else "El regalo se ha enviado."
		if current(token,uid) and Ui.current(send):send.disabled = false)
	game.services.button(content,"Reintentar regalo pendiente",retry)
	if group.visible:
		var memberships: Dictionary = await game.cms.native.request("groups.list",{"mode":"mine"})
		if not current(token,uid) or not Ui.current(group):return
		if memberships.has("error"):feedback.text = game.group_windows.error(str(memberships.error));return
		for entry in memberships.groups:group.add_item(str(entry.name),int(entry.id))
		send.disabled = wrapper.item_count == 0 or shape.item_count == 0 or ribbon.item_count == 0 or group.item_count == 0
func perform(kind: String,params: Dictionary,retry_pending := false) -> Dictionary:
	if busy:return {"error":"Espera a que termine la solicitud."}
	var uid := int(game.self_id);var token := generation
	var prepared: Dictionary = journal.restore(uid) if retry_pending else journal.begin(uid,kind,params)
	if prepared.has("error"):return prepared
	if journal.pending.is_empty():return {"error":"No hay un regalo pendiente."}
	var stored: Dictionary = journal.pending.duplicate(true);var payload: Dictionary = stored.params.duplicate(true);payload.request = stored.request
	busy = true
	var result: Dictionary = await game.cms.native.request("economy.gifts."+str(stored.kind),payload)
	if not current(token,uid):return {"error":"La sesión cambió.","cancelled":true}
	busy = false
	last_result = result.duplicate(true);last_method = str(stored.kind)
	if result.has("wallet"):game.native_economy.accept_wallet(result.wallet)
	var code := str(result.get("error",""))
	# Transport errors are deliberately conservative: an acknowledgement can be
	# lost after COMMIT. Only a definitive domain rejection releases the key.
	var definitive := code.begins_with("gift_") or code.begins_with("invalid_") or code.begins_with("catalog_") or code in ["purchase_request_conflict","operation_request_conflict","room_owner_required","insufficient_funds"]
	var uncertain: bool = result.has("error") and not definitive or result.get("cancelled",false)
	if result.get("error") == "gift_open_cancelled" or not uncertain and not result.get("pending",false):journal.clear()
	if not result.has("error"):
		if stored.kind == "open" and not result.get("pending",false):opened(result)
		elif stored.kind == "open":game.services.notify("Abriendo el regalo…")
		else:game.native_economy.refresh()
	return result
func open(id: int):
	var result: Dictionary = await perform("open",{"itemId":id})
	if result.has("error"):game.services.notify(error(str(result.error)))
func retry():
	var result: Dictionary = await perform("",{},true)
	game.services.notify(error(str(result.error)) if result.has("error") else ("Abriendo el regalo…" if result.get("pending",false) else "Regalo confirmado."))
func receive(topic: String,data: Dictionary):
	if not game.native_room.enabled:return
	if topic == "gifts.warning":game.services.notify("El destinatario no posee esa placa; el expositor conserva el sustituto original.")
	if topic == "profile.badges.changed" and int(data.get("userId",0)) == int(game.self_id):
		game.services.notify("Has recibido la placa "+str(data.get("badge",""))+".")
		if is_instance_valid(game.services.windows.get("badges")):game.profile_windows.show_badges()
	if topic == "gifts.received":game.services.notify("Has recibido un regalo. Está en Mis cosas.")
	if topic == "gifts.opened":
		journal.restore(int(game.self_id))
		if journal.pending.get("kind") == "open" and int(journal.pending.params.get("itemId",0)) == int(data.get("itemId",0)):journal.clear()
		opened(data)
func opened(data: Dictionary):
	host.pending_open = 0;host.item_id = 0;host.opened_result = data.duplicate(true)
	if not data.get("products",[]).is_empty():
		var product: Dictionary = data.products[0]
		var view := data.duplicate(true);view.merge({"type":str(product.get("type","s")).to_upper(),"sprite_id":int(product.get("sprite_id",0)),"id":int(product.id),"placed":false},true)
		host.present(view);game.native_room.load_inventory();return
	var content = host.window("Has abierto tu regalo")
	game.services.note(content,"Tus objetos están en Mis cosas.")
	for product in data.get("products",[]):game.services.note(content,game.services.item_name(product))
	game.services.button(content,"Ver mis cosas",game.services.show_inventory)
	game.native_room.load_inventory()
