extends Node
## Original monthly catalog gifts with an account-owned recoverable claim.
const Ui = preload("res://scripts/ui_lifecycle.gd")
var game
var generation := 0;var busy := false;var pending_owner := 0
var pending := {};var last_result := {};var view
func _ready():
	game.cms.session_reset.connect(func():generation += 1;busy = false;pending_owner = 0;pending.clear())
	game.cms.native.event_received.connect(func(topic,data):
		if topic == "club.gift_claimed":game.native_room.load_inventory())
func path(uid: int) -> String:return "user://native-club-gift-%d.json" % uid
func restore():
	var uid := int(game.self_id)
	if pending_owner == uid:return
	pending_owner = uid;pending.clear()
	if uid<=0 or not FileAccess.file_exists(path(uid)):return
	var cached: Variant = JSON.parse_string(FileAccess.get_file_as_string(path(uid)))
	if cached is Dictionary and int(cached.get("owner",0)) == uid and cached.get("params") is Dictionary and cached.params.get("name") is String and cached.params.get("request") is String:
		var expression := RegEx.new();expression.compile("^[a-zA-Z0-9-]{16,80}$")
		if expression.search(str(cached.params.request)) != null:pending = cached
func save() -> bool:
	var destination := ProjectSettings.globalize_path(path(pending_owner));var temporary := destination+".tmp-"+str(OS.get_process_id());var file := FileAccess.open(temporary,FileAccess.WRITE)
	if file == null:return false
	file.store_string(JSON.stringify(pending));file.flush();var okay := file.get_error() == OK;file.close()
	if okay and DirAccess.rename_absolute(temporary,destination) == OK:return true
	DirAccess.remove_absolute(temporary);return false
func forget(uid: int,key: String):
	var cached: Variant = JSON.parse_string(FileAccess.get_file_as_string(path(uid))) if FileAccess.file_exists(path(uid)) else null
	if cached is Dictionary and int(cached.get("owner",0)) == uid and cached.get("params") is Dictionary and str(cached.params.get("request","")) == key:DirAccess.remove_absolute(ProjectSettings.globalize_path(path(uid)))
	pending.clear()
func show():
	restore();var content = game.moderation_windows.dialog("Regalos mensuales de club",Vector2i(620,550));view = content
	var token := generation;var state: Dictionary = await game.cms.native.request("club.gifts")
	if token != generation or not Ui.current(content):return
	last_result = state
	if state.has("error"):game.services.note(content,"No se pudieron consultar los regalos del club.");return
	game.services.note(content,"Regalos pendientes: %d · Días como miembro: %d\nPróximo regalo en %d días." % [maxi(0,int(state.remainingGifts)),int(state.pastDays),maxi(0,int(state.daysTillNext))])
	var choices := ItemList.new();choices.custom_minimum_size.y = 260;choices.size_flags_vertical = Control.SIZE_EXPAND_FILL;content.add_child(choices)
	for offer in state.offers:
		choices.add_item("%s · %d días%s" % [str(offer.name),int(offer.daysRequired),"" if offer.available else " · No disponible"]);choices.set_item_metadata(choices.item_count-1,str(offer.name));choices.set_item_disabled(choices.item_count-1,not offer.available)
	if state.offers.is_empty():game.services.note(content,"Actualmente no hay regalos mensuales disponibles en el catálogo.")
	game.add_button(content,"Elegir regalo",func():
		if Ui.current(choices) and not choices.get_selected_items().is_empty() and not choices.is_item_disabled(choices.get_selected_items()[0]):claim(str(choices.get_item_metadata(choices.get_selected_items()[0])),content))
	if not pending.is_empty():game.add_button(content,"Comprobar regalo pendiente",func():retry(content))
	game.add_button(content,"Actualizar regalos",show)
func claim(name: String,origin = null):
	if busy:return
	restore()
	if not pending.is_empty():game.status.text = "Primero comprueba el regalo pendiente.";return
	pending = {"owner":pending_owner,"params":{"name":name,"request":"clubgift-"+Crypto.new().generate_random_bytes(16).hex_encode()}}
	if not save():pending.clear();game.status.text = "No se pudo guardar la solicitud del regalo. No se ha enviado.";return
	await retry(origin)
func retry(origin = null):
	restore()
	if busy or pending.is_empty() or pending_owner != int(game.self_id):return
	var token := generation;var uid := pending_owner;var key := str(pending.params.request);busy = true
	var result: Dictionary = await game.cms.native.request("club.claim_gift",pending.params.duplicate(true))
	if token != generation or uid != int(game.self_id):return
	busy = false;last_result = result
	if result.get("success",false):
		forget(uid,key);game.status.text = "Regalo recibido. Revisa tus cosas.";game.native_room.load_inventory()
		if Ui.current(origin):show()
	else:
		var error := str(result.get("error",""))
		game.status.text = {"club_gift_none_remaining":"No tienes regalos mensuales pendientes.","club_gift_days_required":"Todavía no llevas suficientes días de club para ese regalo.","club_gift_not_found":"Ese regalo ya no está disponible.","database_commit_uncertain":"Falta confirmar el regalo. Comprueba la misma solicitud pendiente para evitar duplicados.","native_club_not_enabled":"El club no está disponible en esta sesión."}.get(error,"No se pudo confirmar el regalo. Comprueba la solicitud pendiente.")
		if error in ["invalid_club_gift_request","club_gift_none_remaining","club_gift_days_required","club_gift_not_found","ambiguous_club_gift_name","ambiguous_club_gift_page","invalid_catalog_bundle","furniture_graphic_unavailable","reward_special_delivery_pending"]:forget(uid,key)
