extends Node
const Ui = preload("res://scripts/ui_lifecycle.gd")
var game
var busy := false;var generation := 0;var view_generation := 0
var read_sequence := 0
var last_method := "";var last_result: Dictionary = {}
var current: Dictionary = {}
var pending := {};var pending_owner := 0
var altar := 0;var materials: ItemList;var more_button: Button;var cursor := 0
func _ready():
	game.cms.session_reset.connect(func():generation += 1;view_generation += 1;busy = false;pending.clear();pending_owner = 0;current.clear())
func dialog(title: String) -> VBoxContainer:return game.moderation_windows.dialog(title,Vector2i(660,650))
func note(parent: Node,message: String):game.services.note(parent,message)
func send(method: String,params: Dictionary = {}) -> Dictionary:
	if busy:return {"error":"request_in_progress"}
	var token := generation;busy = true;var result: Dictionary = await game.cms.native.request(method,params)
	if token != generation:return {"cancelled":true}
	busy = false;last_method = method;last_result = result
	if result.has("error"):game.status.text = {"crafting_ingredients_missing":"No tienes todos los ingredientes disponibles.","crafting_ingredient_reserved":"Un ingrediente está reservado en un intercambio.","crafting_ingredient_not_owned":"Revisa los objetos seleccionados de tu inventario.","crafting_recipe_not_found":"Esa combinación no forma una receta de esta mesa.","crafting_definition_missing":"Esta receta tiene objetos sin configurar. No se han gastado ingredientes.","crafting_recipe_sold_out":"Se han agotado las unidades de esta receta.","crafting_altar_not_in_room":"Entra en la sala donde está la mesa de fabricación.","database_commit_uncertain":"Falta confirmar la fabricación. Usa el mismo reintento para consultar el resultado.","native_crafting_not_enabled":"La fabricación todavía no está habilitada.","room_session_required":"Entra en una sala para buscar sus mesas de fabricación."}.get(str(result.error),"No se pudo completar la fabricación. Actualiza para revisar el estado.")
	return result
func read_view(method: String,params: Dictionary,view,view_token: int) -> Dictionary:
	read_sequence += 1;var request_token := read_sequence;var token := generation
	while busy and token == generation and view_token == view_generation and request_token == read_sequence and Ui.current(view):await get_tree().process_frame
	if token != generation or view_token != view_generation or request_token != read_sequence or not Ui.current(view):return {"cancelled":true,"error":"view_changed"}
	var result := await send(method,params)
	if token != generation or view_token != view_generation or request_token != read_sequence or not Ui.current(view) or result.get("cancelled",false):return {"cancelled":true,"error":"view_changed"}
	return result
func path(uid: int) -> String:return "user://native-crafting-%d.json" % uid
func restore():
	var uid := int(game.self_id)
	if pending_owner == uid:return
	pending_owner = uid;pending.clear()
	if uid <= 0 or not FileAccess.file_exists(path(uid)):return
	var value: Variant = JSON.parse_string(FileAccess.get_file_as_string(path(uid)))
	if value is Dictionary and int(value.get("owner",0)) == uid and value.get("params") is Dictionary and str(value.get("method","")) in ["crafting.craft","crafting.secret","crafting.web.craft"]:pending = value
func save() -> bool:
	var destination := ProjectSettings.globalize_path(path(pending_owner));var temporary := destination+".tmp-"+str(OS.get_process_id())
	var file := FileAccess.open(temporary,FileAccess.WRITE)
	if file == null:return false
	file.store_string(JSON.stringify(pending));file.flush();var okay := file.get_error() == OK;file.close()
	if okay and DirAccess.rename_absolute(temporary,destination) == OK:return true
	DirAccess.remove_absolute(temporary);return false
func show(id := 0):
	view_generation += 1;var view := view_generation;restore();var content = dialog("Fabricación de objetos")
	if not pending.is_empty():game.add_button(content,"Reintentar fabricación pendiente",commit_pending)
	if id <= 0:
		game.add_button(content,"Recetas del sitio",show_web)
		var found := await read_view("crafting.altars",{},content,view)
		if found.has("error") or view != view_generation or not preload("res://scripts/ui_lifecycle.gd").current(content):return
		for item in found.altars:game.add_button(content,"Mesa: "+str(item.public_name),func():show(int(item.id)))
		if found.altars.is_empty():note(content,"No hay mesas de fabricación configuradas en esta sala.")
		return
	altar = id;var result := await read_view("crafting.state",{"altarId":id},content,view)
	if result.has("error") or view != view_generation or not preload("res://scripts/ui_lifecycle.gd").current(content):return
	current = result
	var owned := {}
	for row in result.inventory:owned[int(row.item_id)] = int(row.amount)
	for recipe in result.recipes:
		note(content,str(recipe.product_name))
		for base_id in recipe.ingredients:note(content,"Objeto %d: %d/%d" % [int(base_id),int(owned.get(int(base_id),0)),int(recipe.ingredients[base_id])])
		var control: Button = game.add_button(content,"Fabricar "+str(recipe.product_name),func():begin_craft("crafting.craft",{"altarId":id,"name":str(recipe.product_name)}))
		control.disabled = not recipe.get("available",true) or str(recipe.limited) == "1" and int(recipe.remaining) <= 0
		if not recipe.get("available",true):note(content,"Esta receta necesita completar su configuración de objetos.")
	note(content,"Combina ingredientes de tu inventario para descubrir recetas.")
	materials = ItemList.new();materials.select_mode = ItemList.SELECT_MULTI;materials.custom_minimum_size.y = 220;content.add_child(materials)
	more_button = game.add_button(content,"Más ingredientes",load_materials);cursor = 0
	game.add_button(content,"Comprobar combinación",preview)
	game.add_button(content,"Fabricar combinación",func():begin_craft("crafting.secret",{"altarId":id,"items":selected()}))
	game.add_button(content,"Actualizar fabricación",func():show(id))
	await load_materials()
func show_web(after := 0):
	view_generation += 1;var view := view_generation;restore();var content = dialog("Fabricación · Recetas del sitio")
	if not pending.is_empty():game.add_button(content,"Reintentar fabricación pendiente",commit_pending)
	game.add_button(content,"Mesas de fabricación",func():show())
	var result := await read_view("crafting.web.list",{"after":after},content,view)
	if result.has("error") or view != view_generation or not preload("res://scripts/ui_lifecycle.gd").current(content):return
	var owned := {}
	for row in result.inventory:owned[int(row.item_id)] = int(row.amount)
	if result.recipes.is_empty():note(content,"No hay más recetas configuradas en el sitio.")
	for recipe in result.recipes:
		note(content,str(recipe.name));var enough: bool = recipe.available
		for base_id in recipe.ingredients:
			var quantity := int(recipe.ingredients[base_id]);var amount := int(owned.get(int(base_id),0))
			var base: Dictionary = recipe.definitions.get(str(base_id),{})
			note(content,"%s: %d/%d" % [str(base.get("public_name","Objeto "+str(base_id))),amount,quantity]);enough = enough and amount >= quantity
		var control: Button = game.add_button(content,"Fabricar "+str(recipe.name),func():begin_craft("crafting.web.craft",{"recipeId":int(recipe.id)}))
		control.disabled = not enough
		if not recipe.available:note(content,"Esta receta tiene referencias sin configurar; conserva tus materiales.")
	if result.more:game.add_button(content,"Más recetas",func():show_web(int(result.next)))
	game.add_button(content,"Actualizar recetas",func():show_web(after))
func load_materials():
	var view := view_generation;var target = materials;var more = more_button
	var result := await read_view("crafting.materials",{"altarId":altar,"after":cursor},target,view)
	if result.has("error") or view != view_generation or not is_instance_valid(materials):return
	for item in result.materials:target.add_item(str(item.public_name)+" (#%d)" % int(item.id));target.set_item_metadata(target.item_count-1,int(item.id))
	cursor = int(result.next)
	if Ui.current(more):more.disabled = not result.more
func selected() -> Array:
	var ids: Array = []
	if is_instance_valid(materials):
		for index in materials.get_selected_items():ids.append(int(materials.get_item_metadata(index)))
	return ids
func preview():
	var result := await read_view("crafting.preview",{"altarId":altar,"items":selected()},materials,view_generation)
	if not result.has("error"):game.status.text = "Combinación ya descubierta." if result.get("alreadyKnown",false) else ("¡Has encontrado una receta!" if result.found else "Posibles recetas: %d" % int(result.possible))
func begin_craft(method: String,params: Dictionary):
	if busy:return
	restore()
	if not pending.is_empty():game.status.text = "Primero comprueba la fabricación pendiente.";return
	params.request = "craft-"+Crypto.new().generate_random_bytes(16).hex_encode();pending = {"owner":int(game.self_id),"method":method,"params":params};pending_owner = int(game.self_id)
	if not save():pending.clear();game.status.text = "No se pudo guardar la solicitud de fabricación. Inténtalo de nuevo.";return
	await commit_pending()
func commit_pending():
	if pending.is_empty() or busy or pending_owner != int(game.self_id):return
	var operation := pending.duplicate(true);var owner := pending_owner;var receipt := await send(str(operation.method),operation.params)
	if receipt.get("cancelled",false) or owner != int(game.self_id):return
	if receipt.get("success",false):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path(owner)));pending.clear();game.status.text = "Fabricación completada: "+str(receipt.name)
		game.native_room.load_inventory();game.native_economy.refresh()
	elif str(receipt.get("error","")) in ["crafting_ingredients_missing","crafting_ingredient_not_owned","crafting_ingredient_reserved","crafting_recipe_not_found","crafting_definition_missing","crafting_recipe_sold_out","invalid_crafting_selection","invalid_crafting_configuration","reward_special_delivery_pending","crafting_reward_unavailable"]:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path(owner)));pending.clear()
