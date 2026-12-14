extends Node
var game
var busy := false;var generation := 0
var last_result: Dictionary = {}
var pending: Dictionary = {};var pending_owner := 0
func _ready():game.cms.session_reset.connect(func():generation += 1;busy = false;pending.clear();pending_owner = 0)
func path(uid: int) -> String:return "user://native-voucher-%d.json" % uid
func restore():
	var uid := int(game.self_id)
	if pending_owner == uid:return
	pending_owner = uid;pending.clear()
	if uid <= 0 or not FileAccess.file_exists(path(uid)):return
	var value: Variant = JSON.parse_string(FileAccess.get_file_as_string(path(uid)))
	if value is Dictionary and int(value.get("owner",0)) == uid and value.get("params") is Dictionary:pending = value
func save() -> bool:
	var destination := ProjectSettings.globalize_path(path(pending_owner));var temporary := destination+".tmp-"+str(OS.get_process_id());var file := FileAccess.open(temporary,FileAccess.WRITE)
	if file == null:return false
	file.store_string(JSON.stringify(pending));file.flush();var okay := file.get_error() == OK;file.close()
	if okay and DirAccess.rename_absolute(temporary,destination) == OK:return true
	DirAccess.remove_absolute(temporary);return false
func show():
	restore();var content = game.moderation_windows.dialog("Canjear código",Vector2i(440,260));game.services.note(content,"Escribe el código tal como lo recibiste.")
	var code: LineEdit = game.services.input(content,"Código de cupón");code.max_length = 10
	game.add_button(content,"Canjear",func():redeem(code.text))
	if not pending.is_empty():game.add_button(content,"Comprobar canje pendiente",retry)
func redeem(code: String):
	if busy:return
	restore()
	if not pending.is_empty():game.status.text = "Primero comprueba el canje pendiente.";return
	pending = {"owner":pending_owner,"params":{"code":code,"request":"voucher-"+Crypto.new().generate_random_bytes(16).hex_encode()}}
	if not save():pending.clear();game.status.text = "No se pudo guardar la solicitud de canje.";return
	await retry()
func retry():
	if busy or pending.is_empty() or pending_owner != int(game.self_id):return
	# The transport erases transient top-level codes after sending (including
	# TOTP codes). Preserve the immutable recovery request owned by this view.
	var token := generation;var uid := pending_owner;busy = true;var result: Dictionary = await game.cms.native.request("vouchers.redeem",pending.params.duplicate(true))
	if token != generation or uid != int(game.self_id):return
	busy = false;last_result = result
	if result.get("success",false):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path(uid)));pending.clear();game.status.text = "Código canjeado. Revisa tus monedas y objetos."
		game.native_economy.refresh();game.native_room.load_inventory()
		if game.companions != null and is_instance_valid(game.services.windows.get("companions")):game.companions.load_native_inventory()
	else:
		var error := str(result.get("error",""))
		game.status.text = {"invalid_voucher_code":"Revisa el código. No debe incluir espacios.","voucher_not_found":"No se encontró ese código. Comprueba las mayúsculas y minúsculas.","voucher_exhausted":"Este código ya alcanzó su límite de canjes.","voucher_user_limit":"Ya alcanzaste el límite de este código para tu cuenta.","database_commit_uncertain":"Falta confirmar el canje. Comprueba el mismo canje pendiente antes de enviarlo de nuevo.","native_vouchers_not_enabled":"El canje de códigos todavía no está habilitado.","catalog_reward_offer_missing":"El premio de este código necesita completar su configuración. No se ha gastado el canje.","catalog_special_delivery_pending":"El premio de este código todavía no está disponible.","reward_special_delivery_pending":"El premio de este código todavía no está disponible.","catalog_limited_sold_out":"El objeto limitado de este código se ha agotado."}.get(error,"No se pudo completar el canje. Comprueba su estado antes de repetir.")
		if error in ["invalid_voucher_code","voucher_not_found","voucher_exhausted","voucher_user_limit","catalog_reward_offer_missing","catalog_reward_definition_missing","catalog_special_delivery_pending","reward_special_delivery_pending","catalog_limited_sold_out","ambiguous_voucher_code","reward_balance_overflow"]:
			DirAccess.remove_absolute(ProjectSettings.globalize_path(path(uid)));pending.clear()
