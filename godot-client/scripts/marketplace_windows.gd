extends Node
const Ui = preload("res://scripts/ui_lifecycle.gd")
var game
var busy := false;var generation := 0;var view_generation := 0
var read_sequence := 0
var last_method := "";var last_result: Dictionary = {};var last_receipt: Dictionary = {}
var pending := {};var pending_owner := 0
var offers: ItemList;var own_offers: ItemList;var inventory: ItemList;var more_button: Button
var cursor := 0;var search: LineEdit;var sort: OptionButton;var minimum: SpinBox;var maximum: SpinBox
var last_sale_notice := {};var notice_count := 0
func _ready():
	game.cms.session_reset.connect(func():generation += 1;view_generation += 1;busy = false;pending.clear();pending_owner = 0;last_receipt.clear();last_sale_notice.clear();notice_count = 0)
	game.cms.native.event_received.connect(func(topic: String,data: Dictionary):
		if topic != "marketplace.sold" or not game.native_room.enabled or str(data.get("message","")).is_empty():return
		last_sale_notice = data;notice_count += 1;var content = game.services.notify(str(data.message));game.add_button(content,"Ver mis ventas",show_own))
static func currency_name(value: int) -> String:return {0:"créditos",5:"diamantes"}.get(value,"puntos de tipo %d" % value)
func dialog(title: String) -> VBoxContainer:return game.moderation_windows.dialog(title,Vector2i(680,650))
func note(parent: Node,message: String):game.services.note(parent,message)
func send(method: String,params: Dictionary = {}) -> Dictionary:
	if busy:return {"error":"request_in_progress"}
	var token := generation;busy = true;var result: Dictionary = await game.cms.native.request(method,params)
	if token != generation:return {"cancelled":true}
	busy = false;last_method = method;last_result = result
	if result.has("error"):game.status.text = {"native_marketplace_not_enabled":"El mercadillo nativo todavía no está habilitado.","marketplace_disabled":"El mercadillo no admite publicaciones ni compras ahora.","marketplace_item_not_owned":"Ese objeto ya no está disponible en tu inventario.","marketplace_item_forbidden":"Ese objeto no se puede vender en el mercadillo.","marketplace_item_reserved":"El objeto está reservado en un intercambio.","marketplace_offer_unavailable":"Esa oferta ya no está disponible. Actualiza el mercado.","marketplace_offer_expired":"La oferta ha vencido.","marketplace_offer_not_returnable":"Esa oferta no se puede retirar de tu cuenta.","marketplace_insufficient_balance":"No tienes suficiente saldo para el precio total.","database_commit_uncertain":"Falta confirmar la operación. Comprueba la misma solicitud pendiente.","invalid_marketplace_price_or_item":"Revisa el objeto y su precio.","marketplace_escrow_inconsistent":"La publicación necesita revisión. No se ha confirmado ningún cobro.","marketplace_search_streaming_required":"Acota la búsqueda para ver las ofertas."}.get(str(result.error),"No se pudo completar la operación del mercadillo. Actualiza su estado.")
	return result
func read_view(method: String,params: Dictionary,view,view_token: int) -> Dictionary:
	read_sequence += 1;var request_token := read_sequence;var token := generation
	while busy and token == generation and view_token == view_generation and request_token == read_sequence and Ui.current(view):await get_tree().process_frame
	if token != generation or view_token != view_generation or request_token != read_sequence or not Ui.current(view):return {"cancelled":true,"error":"view_changed"}
	var result := await send(method,params)
	if token != generation or view_token != view_generation or request_token != read_sequence or not Ui.current(view) or result.get("cancelled",false):return {"cancelled":true,"error":"view_changed"}
	return result
func path(uid: int) -> String:return "user://native-marketplace-%d.json" % uid
func restore():
	var uid := int(game.self_id)
	if pending_owner == uid:return
	pending_owner = uid;pending.clear()
	if uid <= 0 or not FileAccess.file_exists(path(uid)):return
	var value: Variant = JSON.parse_string(FileAccess.get_file_as_string(path(uid)))
	if value is Dictionary and int(value.get("owner",0)) == uid and value.get("params") is Dictionary and str(value.get("method","")) in ["marketplace.sell","marketplace.buy","marketplace.cancel","marketplace.collect"]:pending = value
func save() -> bool:
	var destination := ProjectSettings.globalize_path(path(pending_owner));var temporary := destination+".tmp-"+str(OS.get_process_id());var file := FileAccess.open(temporary,FileAccess.WRITE)
	if file == null:return false
	file.store_string(JSON.stringify(pending));file.flush();var okay := file.get_error() == OK;file.close()
	if okay and DirAccess.rename_absolute(temporary,destination) == OK:return true
	DirAccess.remove_absolute(temporary);return false
func navigation(content: Node):
	restore();var row := HBoxContainer.new();content.add_child(row)
	game.add_button(row,"Mercado",show);game.add_button(row,"Mis publicaciones",show_own);game.add_button(row,"Publicar un objeto",show_inventory)
	if not pending.is_empty():game.add_button(content,"Comprobar operación pendiente",retry)
func show():
	view_generation += 1;var content = dialog("Mercadillo");navigation(content)
	search = game.services.input(content,"Buscar objeto")
	var prices := HBoxContainer.new();content.add_child(prices)
	minimum = SpinBox.new();minimum.min_value = 0;minimum.max_value = 2147483647;minimum.prefix = "Desde ";prices.add_child(minimum)
	maximum = SpinBox.new();maximum.min_value = 0;maximum.max_value = 2147483647;maximum.prefix = "Hasta ";prices.add_child(maximum)
	sort = OptionButton.new()
	for entry in [["Precio más alto",1],["Precio más bajo",2],["Más vendidos hoy",3],["Menos vendidos hoy",4],["Más unidades",5],["Menos unidades",6]]:sort.add_item(str(entry[0]),int(entry[1]))
	sort.select(1);content.add_child(sort);game.add_button(content,"Buscar ofertas",load_offers)
	offers = ItemList.new();offers.custom_minimum_size.y = 280;content.add_child(offers)
	game.add_button(content,"Ver historial del objeto",show_info);game.add_button(content,"Comprar selección",confirm_buy)
	await load_offers()
func load_offers():
	if not is_instance_valid(search) or not is_instance_valid(sort):return
	var view := view_generation;var target = offers
	var result := await read_view("marketplace.offers",{"search":search.text,"sort":sort.get_selected_id(),"minimum":int(minimum.value),"maximum":int(maximum.value)},target,view)
	if result.has("error") or view != view_generation or not is_instance_valid(offers):return
	offers.clear()
	for row in result.offers:offers.add_item("%s · %d %s · %d en venta" % [str(row.name),int(row.buyerPrice),currency_name(int(row.currency)),int(row.count)]);offers.set_item_metadata(offers.item_count-1,row)
	if not result.enabled:game.status.text = "El mercadillo está cerrado para nuevas compras. Puedes revisar tus publicaciones."
func selected(control: ItemList) -> Dictionary:
	if not is_instance_valid(control) or control.get_selected_items().is_empty():return {}
	return control.get_item_metadata(control.get_selected_items()[0])
func confirm_buy():
	var row := selected(offers)
	if row.is_empty():return
	var content = dialog("Confirmar compra");note(content,"%s\nPrecio total: %d %s, incluida la comisión." % [str(row.name),int(row.buyerPrice),currency_name(int(row.currency))])
	game.add_button(content,"Confirmar compra",func():perform("marketplace.buy",{"offerId":int(row.id)}));game.add_button(content,"Volver al mercado",show)
func show_info():
	var row := selected(offers)
	if row.is_empty():return
	var content = dialog("Historial del objeto");var result := await read_view("marketplace.info",{"spriteId":int(row.spriteId),"currency":int(row.currency)},content,view_generation)
	if result.has("error") or not preload("res://scripts/ui_lifecycle.gd").current(content):return
	note(content,"Media de siete días: %d %s\nUnidades en venta: %d" % [int(result.average),currency_name(int(result.currency)),int(result.onSale)])
	for day in result.daily:note(content,"Hace %d días · %d ventas · Media %d" % [-int(day.days),int(day.sold),int(day.price)])
	game.add_button(content,"Volver al mercado",show)
func show_own():
	view_generation += 1;var view := view_generation;var content = dialog("Mis publicaciones");navigation(content)
	var result := await read_view("marketplace.own",{},content,view)
	if result.has("error") or view != view_generation or not preload("res://scripts/ui_lifecycle.gd").current(content):return
	for payment in result.payments:note(content,"Por cobrar: %d %s" % [int(payment.amount),currency_name(int(payment.currency))])
	if int(result.get("unmanagedOffers",0)) > 0:note(content,"Hay publicaciones anteriores que necesitan completar su migración.")
	own_offers = ItemList.new();own_offers.custom_minimum_size.y = 300;content.add_child(own_offers)
	for row in result.offers:
		own_offers.add_item("%s · %d %s · %s" % [str(row.name),int(row.price),currency_name(int(row.currency)),{1:"En venta",2:"Vendido",3:"Vencido"}.get(int(row.state),"Pendiente")]);own_offers.set_item_metadata(own_offers.item_count-1,row)
	game.add_button(content,"Retirar selección",func():
		var row := selected(own_offers)
		if not row.is_empty():perform("marketplace.cancel",{"offerId":int(row.id)}))
	var collect: Button = game.add_button(content,"Cobrar ventas",func():perform("marketplace.collect",{}));collect.disabled = result.payments.is_empty()
	game.add_button(content,"Actualizar publicaciones",show_own)
func show_inventory():
	view_generation += 1;var content = dialog("Publicar un objeto");navigation(content)
	note(content,"La publicación dura 48 horas. El comprador paga además una comisión del 1 % redondeada hacia arriba.")
	inventory = ItemList.new();inventory.custom_minimum_size.y = 320;content.add_child(inventory)
	more_button = game.add_button(content,"Más objetos",load_inventory);cursor = 0
	var price := SpinBox.new();price.min_value = 0;price.max_value = 1000000;price.value = 10;content.add_child(price)
	game.add_button(content,"Publicar objeto",func():
		var item := selected(inventory)
		if not item.is_empty():perform("marketplace.sell",{"itemId":int(item.id),"price":int(price.value)}))
	await load_inventory()
func load_inventory():
	var view := view_generation;var target = inventory
	var result := await read_view("marketplace.inventory",{"after":cursor},target,view)
	if result.has("error") or view != view_generation or not is_instance_valid(inventory):return
	for item in result.items:inventory.add_item(str(item.public_name)+" (#%d)" % int(item.id));inventory.set_item_metadata(inventory.item_count-1,item)
	cursor = int(result.next)
	if is_instance_valid(more_button):more_button.disabled = not result.more
	game.status.text = "Precio de venta en "+currency_name(int(result.currency))+"."
func perform(method: String,params: Dictionary):
	if busy:return
	restore()
	if not pending.is_empty():game.status.text = "Primero comprueba la operación pendiente del mercadillo.";return
	params.request = "market-"+Crypto.new().generate_random_bytes(16).hex_encode();pending = {"owner":pending_owner,"method":method,"params":params}
	if not save():pending.clear();game.status.text = "No se pudo guardar la solicitud del mercadillo.";return
	await retry()
func retry():
	if pending.is_empty() or busy or pending_owner != int(game.self_id):return
	var operation := pending.duplicate(true);var uid := pending_owner;var result := await send(str(operation.method),operation.params)
	if result.get("cancelled",false) or uid != int(game.self_id):return
	if result.get("success",false):
		last_receipt = result;pending.clear();DirAccess.remove_absolute(ProjectSettings.globalize_path(path(uid)))
		game.native_economy.refresh();game.native_room.load_inventory();game.status.text = "Operación del mercadillo confirmada."
	elif str(result.get("error","")) in ["marketplace_item_not_owned","marketplace_item_forbidden","marketplace_item_reserved","marketplace_offer_unavailable","marketplace_offer_expired","marketplace_offer_not_returnable","marketplace_insufficient_balance","marketplace_disabled","invalid_marketplace_price_or_item"]:
		pending.clear();DirAccess.remove_absolute(ProjectSettings.globalize_path(path(uid)))
