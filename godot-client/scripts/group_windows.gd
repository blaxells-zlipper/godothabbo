extends Node
const Ui = preload("res://scripts/ui_lifecycle.gd")
var game
var selected := 0
var current: Dictionary = {}
var last_result: Dictionary = {}
var last_method := ""
var busy := false
var generation := 0
var list_control: ItemList
var members_control: ItemList
var thread_control: ItemList
var comment_control: ItemList
var rows: Array = [];var member_rows: Array = [];var threads: Array = [];var comments: Array = []
var parts: Array = []
var furniture_offers: Array = []
var furniture_control: ItemList
func dialog(caption: String,size: Vector2i) -> VBoxContainer:
	var outer: VBoxContainer = game.make_dialog(caption,size)
	var scroll := ScrollContainer.new();scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL;scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED;outer.add_child(scroll)
	var content := VBoxContainer.new();content.size_flags_horizontal = Control.SIZE_EXPAND_FILL;content.add_theme_constant_override("separation",8);scroll.add_child(content)
	return content
func reset() -> void:generation += 1;selected = 0;current.clear();busy = false
func _ready() -> void:
	game.cms.session_reset.connect(reset)
	game.cms.native.event_received.connect(func(topic,data):
		if topic == "groups.inventory":game.services.refresh_inventory()
		if topic == "groups.changed" and int(data.groupId) == selected:
			if data.get("deleted",false):current.clear()
			else:refresh_info())
func call_native(method: String,values: Dictionary = {}) -> Dictionary:
	var token := generation
	var result: Dictionary = await game.cms.native.request(method,values)
	if token != generation:return {"cancelled":true,"error":"native_group_session_changed"}
	last_result = result;last_method = method
	if result.has("error"):game.status.text = error(str(result.error))
	return result
static func error(code: String) -> String:
	return {"group_owner_required":"Solo el propietario puede hacer ese cambio.","group_admin_required":"Necesitas ser administrador del grupo.","group_revision_conflict":"El grupo cambió. Actualiza antes de repetir la acción.","group_closed":"El grupo está cerrado.","group_member_required":"Necesitas ser miembro de este grupo.","group_request_required":"Esa solicitud ya no está pendiente.","group_owner_cannot_leave":"El propietario debe eliminar el grupo para salir.","group_insufficient_credits":"No tienes créditos suficientes.","forum_read_denied":"No tienes permiso para leer este foro.","forum_post_denied":"No tienes permiso para publicar aquí.","forum_thread_locked":"Este hilo está cerrado.","forum_moderator_required":"No tienes permiso para moderar este foro.","forum_staff_required":"Esa moderación requiere permisos del equipo.","native_groups_not_enabled":"Los grupos todavía no están disponibles.","room_already_has_group":"Esa sala ya pertenece a un grupo.","invalid_group_details":"Revisa el nombre y la descripción del grupo.","database_commit_uncertain":"No se confirmó el cambio. Actualiza el estado antes de repetirlo."}.get(code,"No se pudo completar la acción del grupo.")
func refresh_info() -> Dictionary:
	if selected <= 0:return {}
	var id := selected;var result := await call_native("groups.info",{"groupId":id})
	if selected != id:return {"cancelled":true}
	if result.has("group") and (int(current.get("id",0)) != id or int(result.group.get("revision",0)) >= int(current.get("revision",0))):current = result.group
	return result
func change(method: String,values: Dictionary = {}) -> Dictionary:
	if busy:return {"error":"request_in_progress"}
	var token := generation;var group_id := selected
	busy = true;values = values.duplicate(true);values.groupId = group_id;values.revision = int(current.get("revision",-1))
	var result := await call_native(method,values)
	if token != generation:return {"cancelled":true,"error":"native_group_session_changed"}
	if result.get("success",false) and selected == group_id:await refresh_info()
	if token != generation:return {"cancelled":true,"error":"native_group_session_changed"}
	busy = false;last_result = result;last_method = method;return result
func show_list(mode := "mine") -> void:
	var content = dialog("Grupos",Vector2i(570,530));var controls := HBoxContainer.new();content.add_child(controls)
	game.services.tab(controls,"Mis grupos",func():show_list("mine"),mode == "mine")
	game.services.tab(controls,"Todos los grupos",func():show_list("all"),mode == "all")
	game.services.tab(controls,"Foros",show_forums)
	list_control = ItemList.new();list_control.custom_minimum_size.y = 260;list_control.size_flags_vertical = Control.SIZE_EXPAND_FILL;content.add_child(list_control)
	var control := list_control
	control.item_activated.connect(func(index):if Ui.current(control):show_group(int(control.get_item_metadata(index))))
	game.add_button(content,"Abrir grupo",func():
		if Ui.current(control) and not control.get_selected_items().is_empty():show_group(int(control.get_item_metadata(control.get_selected_items()[0]))))
	game.add_button(content,"Crear grupo",show_create)
	var result := await call_native("groups.list",{"mode":mode})
	if not Ui.current(control) or result.has("error"):return
	rows = result.groups
	for entry in rows:
		control.add_item(str(entry.name),preload("res://scripts/group_badge.gd").texture(game.bank,str(entry.badge)));control.set_item_metadata(control.item_count-1,int(entry.id))
func show_forums(mode := 0,offset := 0) -> void:
	var content = dialog("Foros de grupos",Vector2i(570,520));var controls := HBoxContainer.new();content.add_child(controls)
	for entry in [["Activos",0],["Visitados",1],["Mis foros",2]]:
		game.services.tab(controls,entry[0],func():show_forums(int(entry[1]),0),mode == int(entry[1]))
	var list := ItemList.new();list.custom_minimum_size.y = 260;list.size_flags_vertical = Control.SIZE_EXPAND_FILL;content.add_child(list)
	var result := await call_native("groups.forum.list",{"mode":mode,"offset":offset})
	if result.has("error") or not Ui.current(list):return
	var forums: Array = result.forums
	for forum in forums:list.add_item(str(forum.name),preload("res://scripts/group_badge.gd").texture(game.bank,str(forum.badge)))
	game.add_button(content,"Abrir foro",func():
		if list.get_selected_items().is_empty():return
		selected = int(forums[list.get_selected_items()[0]].id)
		var group_id := selected;var refreshed := await refresh_info()
		if Ui.current(content) and selected == group_id and not refreshed.has("error"):show_forum())
	game.add_button(content,"Anteriores",func():show_forums(mode,maxi(0,offset-20)));game.add_button(content,"Más foros",func():show_forums(mode,offset+20))
func selector(parent: Node,type: String) -> OptionButton:
	var control := OptionButton.new();parent.add_child(control)
	for entry in parts:
		if str(entry.type).to_lower() == type:control.add_item(str(entry.firstvalue) if type.ends_with("color") else "#"+str(int(entry.id)),int(entry.id))
	return control
func badge_editor(parent: Node,code := "") -> Array:
	var scroll := ScrollContainer.new();scroll.custom_minimum_size = Vector2(0,185);parent.add_child(scroll)
	var grid := GridContainer.new();grid.columns = 4;grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL;scroll.add_child(grid)
	var saved: Array = [];var expression := RegEx.new();expression.compile("[bs][0-9]{6}")
	for match in expression.search_all(code):
		var text: String = match.get_string();saved.append({"id":int(text.substr(1,3)),"color":int(text.substr(4,2)),"position":int(text.substr(6,1))})
	var controls: Array = []
	for index in range(5):
		var label := Label.new();label.text = "Base" if index == 0 else "Símbolo "+str(index);grid.add_child(label)
		var shape := selector(grid,"base" if index == 0 else "symbol")
		if index > 0:shape.add_item("Ninguno",0);shape.select(shape.item_count-1 if index > 1 else 0)
		var color := selector(grid,"base_color");var position := OptionButton.new();grid.add_child(position)
		for caption in ["Superior izquierda","Superior centro","Superior derecha","Centro izquierda","Centro","Centro derecha","Inferior izquierda","Inferior centro","Inferior derecha"]:position.add_item(caption)
		position.select(4)
		if index < saved.size():
			var shape_index := shape.get_item_index(int(saved[index].id));var color_index := color.get_item_index(int(saved[index].color))
			if shape_index >= 0:shape.select(shape_index)
			if color_index >= 0:color.select(color_index)
			position.select(int(saved[index].position))
		controls.append({"shape":shape,"color":color,"position":position})
	return controls
func badge_values(controls: Array) -> Array:
	var result: Array = []
	for entry in controls:
		if entry.shape.get_selected_id() == 0:continue
		result.append({"id":entry.shape.get_selected_id(),"color":entry.color.get_selected_id(),"position":entry.position.selected})
	return result
func show_create() -> void:
	var content = dialog("Crear grupo",Vector2i(540,590));var feedback := Label.new();content.add_child(feedback)
	var name = game.services.input(content,"Nombre del grupo");var description = game.services.input(content,"Descripción del grupo")
	var room := OptionButton.new();content.add_child(room)
	var definitions := await call_native("groups.parts")
	if not preload("res://scripts/ui_lifecycle.gd").current(content) or definitions.has("error"):return
	parts = definitions.parts
	var badge_controls := badge_editor(content);var first := selector(content,"symbol_color");var second := selector(content,"background_color")
	var available := await call_native("groups.rooms")
	if not preload("res://scripts/ui_lifecycle.gd").current(content) or available.has("error"):return
	feedback.text = "Precio: %d créditos" % int(available.price)
	for entry in available.rooms:room.add_item(str(entry.name),int(entry.id))
	game.add_button(content,"Comprar grupo",func():
		if busy or room.item_count == 0:return
		var token := generation
		busy = true;var result := await call_native("groups.create",{"roomId":room.get_selected_id(),"name":name.text,"description":description.text,"colorOne":first.get_selected_id(),"colorTwo":second.get_selected_id(),"parts":badge_values(badge_controls)})
		if token != generation:return
		busy = false
		if not Ui.current(content):return
		if result.get("created",false):show_group(int(result.groupId))
		else:feedback.text = error(str(result.get("error",""))))
func show_group(id: int) -> void:
	selected = id;var content = dialog("Grupo",Vector2i(620,680));var title := Label.new();content.add_child(title)
	var badge := TextureRect.new();badge.custom_minimum_size = Vector2(78,78);badge.expand_mode = TextureRect.EXPAND_IGNORE_SIZE;badge.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED;content.add_child(badge)
	var result := await refresh_info()
	if not preload("res://scripts/ui_lifecycle.gd").current(content) or result.has("error"):return
	title.text = "%s\n%s\nMiembros: %d" % [current.name,current.description,int(current.members)];badge.texture = preload("res://scripts/group_badge.gd").texture(game.bank,str(current.badge))
	var row := HBoxContainer.new();content.add_child(row)
	game.add_button(row,"Unirme",func():
		var receipt := await change("groups.join")
		if Ui.current(content) and not receipt.has("error"):show_group(id))
	game.add_button(row,"Grupo favorito",func():await change("groups.favorite.set"))
	game.add_button(row,"Quitar favorito",func():await change("groups.favorite.remove"))
	game.add_button(row,"Salir del grupo",func():await change("groups.remove",{"userId":int(game.self_id) if game.self_id > 0 else int(game.services.identity.get("userId",0))}))
	game.add_button(content,"Miembros",func():show_members(0,0))
	if current.canAccept:game.add_button(content,"Solicitudes",func():show_members(0,2))
	if int(current.forum) == 1:game.add_button(content,"Foro del grupo",show_forum)
	if int(current.myRank) in [0,1,2]:game.add_button(content,"Comprar muebles del grupo",show_furniture)
	if current.canManage:
		game.add_button(content,"Ajustes del grupo",show_settings)
		game.add_button(content,"Eliminar grupo",func():
			var confirm = dialog("Eliminar grupo",Vector2i(440,210));var text := Label.new();text.text = "Se eliminarán el grupo y su foro. La sala y los muebles se conservan.";text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART;confirm.add_child(text)
			game.add_button(confirm,"Confirmar eliminación",func():var deleted := await change("groups.delete");if Ui.current(confirm) and deleted.get("deleted",false):show_list()))
func show_members(page: int,mode: int) -> void:
	var content = dialog("Miembros del grupo",Vector2i(660,550));var search = game.services.input(content,"Buscar miembro")
	members_control = ItemList.new();members_control.custom_minimum_size.y = 250;members_control.size_flags_vertical = Control.SIZE_EXPAND_FILL;content.add_child(members_control)
	var control := members_control;var group_id := selected
	game.add_button(content,"Buscar",func():load_members(page,mode,search.text,control,group_id))
	var row := HBoxContainer.new();content.add_child(row)
	for action in [["Aceptar","groups.accept"],["Rechazar","groups.decline"],["Hacer administrador","groups.admin.set"],["Quitar administrador","groups.admin.remove"],["Expulsar","groups.remove"]]:
		game.add_button(row,action[0],func():
			if not Ui.current(control) or control.get_selected_items().is_empty():return
			var user := int(control.get_item_metadata(control.get_selected_items()[0]))
			var receipt := await change(action[1],{"userId":user})
			if Ui.current(content) and selected == group_id and not receipt.has("error"):load_members(page,mode,search.text,control,group_id))
	game.add_button(content,"Anterior",func():show_members(maxi(0,page-1),mode));game.add_button(content,"Siguiente",func():show_members(page+1,mode));game.add_button(content,"Volver al grupo",func():show_group(selected))
	await load_members(page,mode,"",control,group_id)
func load_members(page: int,mode: int,search: String,control = null,group_id := 0) -> void:
	if control == null:control = members_control
	if group_id == 0:group_id = selected
	if not Ui.current(control):return
	var serial := int(control.get_meta("request_serial",0))+1;control.set_meta("request_serial",serial)
	var result := await call_native("groups.members",{"groupId":group_id,"page":page,"mode":mode,"search":search})
	if result.has("error") or not Ui.current(control) or selected != group_id or int(control.get_meta("request_serial",0)) != serial:return
	current = result.group;member_rows = result.members;control.clear()
	for member in member_rows:
		control.add_item("%s · %s" % [member.username,["Propietario","Administrador","Miembro","Solicitud"][clampi(int(member.level_id),0,3)]]);control.set_item_metadata(control.item_count-1,int(member.user_id))
func show_settings() -> void:
	var content = dialog("Ajustes del grupo",Vector2i(580,660));var name = game.services.input(content,"Nombre del grupo",str(current.name));var description = game.services.input(content,"Descripción del grupo",str(current.description))
	game.add_button(content,"Guardar nombre y descripción",func():await change("groups.text",{"name":name.text,"description":description.text}))
	var state := OptionButton.new();content.add_child(state)
	for caption in ["Abierto","Con solicitudes","Cerrado","Grande abierto","Grande cerrado"]:state.add_item(caption)
	state.select(int(current.state));var rights := CheckBox.new();rights.text = "Permitir construir a los miembros";rights.button_pressed = str(current.rights) == "1";content.add_child(rights)
	game.add_button(content,"Guardar permisos",func():await change("groups.settings",{"state":state.selected,"sharedRights":rights.button_pressed}))
	var definitions := await call_native("groups.parts")
	if not preload("res://scripts/ui_lifecycle.gd").current(content) or definitions.has("error"):return
	parts = definitions.parts
	var first := selector(content,"symbol_color");var second := selector(content,"background_color")
	first.select(first.get_item_index(int(current.color_one)));second.select(second.get_item_index(int(current.color_two)))
	game.add_button(content,"Guardar colores",func():await change("groups.colors",{"colorOne":first.get_selected_id(),"colorTwo":second.get_selected_id()}))
	var badge_controls := badge_editor(content,str(current.badge))
	game.add_button(content,"Guardar placa",func():await change("groups.badge",{"parts":badge_values(badge_controls)}))
	game.add_button(content,"Volver al grupo",func():show_group(selected))
func show_furniture() -> void:
	var content = dialog("Muebles del grupo",Vector2i(600,520));var list := ItemList.new();list.custom_minimum_size.y = 260;list.size_flags_vertical = Control.SIZE_EXPAND_FILL;content.add_child(list)
	furniture_control = list;var group_id := selected
	var result := await call_native("groups.furniture.offers",{"groupId":group_id})
	if result.has("error") or not Ui.current(list) or selected != group_id:return
	var offers: Array = result.offers
	furniture_offers = offers
	for offer in offers:list.add_item("%s · %d créditos · %d puntos" % [offer.name,int(offer.credits),int(offer.points)])
	game.add_button(content,"Comprar mueble",func():
		if not Ui.current(list) or list.get_selected_items().is_empty():return
		var offer: Dictionary = offers[list.get_selected_items()[0]]
		var receipt: Dictionary = await game.native_economy.purchase("catalog",{"pageId":int(offer.pageId),"offerId":int(offer.id),"quantity":1,"groupId":group_id,"request":Crypto.new().generate_random_bytes(16).hex_encode()})
		if Ui.current(content) and not receipt.get("cancelled",false):game.status.text = str(receipt.error) if receipt.has("error") else "Mueble del grupo comprado.")
	game.add_button(content,"Reintentar compra pendiente",func():
		var receipt: Dictionary = await game.native_economy.retry_pending()
		if Ui.current(content) and not receipt.get("cancelled",false):game.status.text = str(receipt.error) if receipt.has("error") else "Compra confirmada.")
func show_forum(offset := 0) -> void:
	var content = dialog("Foro del grupo",Vector2i(650,650));thread_control = ItemList.new();thread_control.custom_minimum_size.y = 240;thread_control.size_flags_vertical = Control.SIZE_EXPAND_FILL;content.add_child(thread_control)
	var control := thread_control;var group_id := selected
	var data := await call_native("groups.forum.data",{"groupId":group_id})
	if data.has("error") or not Ui.current(content) or selected != group_id:return
	current.merge(data.group,true)
	var subject = game.services.input(content,"Título del hilo");var message = game.services.input(content,"Mensaje del foro")
	game.add_button(content,"Crear hilo",func():
		var receipt := await change("groups.forum.post",{"threadId":0,"subject":subject.text,"message":message.text})
		if Ui.current(content) and selected == group_id and not receipt.has("error"):show_forum())
	game.add_button(content,"Abrir hilo",func():if Ui.current(control) and not control.get_selected_items().is_empty():show_thread(int(control.get_item_metadata(control.get_selected_items()[0]))))
	if current.canManage:game.add_button(content,"Permisos del foro",show_forum_settings)
	var pages := HBoxContainer.new();content.add_child(pages);game.add_button(pages,"Hilos anteriores",func():show_forum(maxi(0,offset-20)));game.add_button(pages,"Más hilos",func():show_forum(offset+20))
	game.add_button(content,"Volver al grupo",func():show_group(selected))
	var result := await call_native("groups.forum.threads",{"groupId":group_id,"offset":offset})
	if result.has("error") or not Ui.current(control) or selected != group_id:return
	threads = result.threads
	for thread in threads:
		control.add_item(("★ " if int(thread.pinned) == 1 else "")+str(thread.subject if not thread.get("hidden",false) else "Hilo oculto"));control.set_item_metadata(control.item_count-1,int(thread.id))
func update_thread(method: String,values: Dictionary,id: int,offset: int,origin = null) -> void:
	if origin == null:origin = game.dialog
	var group_id := selected
	var result := await change(method,values)
	if Ui.current(origin) and selected == group_id and result.get("success",false):show_thread(id,offset)
func show_thread(id: int,offset := 0) -> void:
	var content = dialog("Hilo del grupo",Vector2i(680,680));comment_control = ItemList.new();comment_control.custom_minimum_size.y = 220;comment_control.size_flags_vertical = Control.SIZE_EXPAND_FILL;content.add_child(comment_control)
	var control := comment_control;var group_id := selected
	var result := await call_native("groups.forum.comments",{"groupId":group_id,"threadId":id,"offset":offset})
	if result.has("error") or not Ui.current(content) or selected != group_id:return
	comments = result.comments
	for comment in comments:
		control.add_item(str(comment.username)+": "+str(comment.message if not comment.get("hidden",false) else "Mensaje oculto"));control.set_item_metadata(control.item_count-1,int(comment.id))
	var message = game.services.input(content,"Respuesta del foro")
	game.add_button(content,"Reportar hilo",func():game.moderation_windows.show_report({"kind":"thread","groupId":group_id,"threadId":id}))
	game.add_button(content,"Reportar mensaje",func():
		if Ui.current(control) and not control.get_selected_items().is_empty():game.moderation_windows.show_report({"kind":"comment","groupId":group_id,"threadId":id,"commentId":int(control.get_item_metadata(control.get_selected_items()[0]))}))
	game.add_button(content,"Responder",func():
		var receipt := await change("groups.forum.post",{"threadId":id,"message":message.text})
		if Ui.current(content) and selected == group_id and not receipt.has("error"):show_thread(id))
	if current.canAccept:
		game.add_button(content,"Fijar hilo",func():await update_thread("groups.forum.thread.update",{"threadId":id,"pinned":true,"locked":bool(int(result.thread.locked))},id,offset))
		game.add_button(content,"Desfijar hilo",func():await update_thread("groups.forum.thread.update",{"threadId":id,"pinned":false,"locked":bool(int(result.thread.locked))},id,offset))
		game.add_button(content,"Cerrar hilo",func():await update_thread("groups.forum.thread.update",{"threadId":id,"pinned":bool(int(result.thread.pinned)),"locked":true},id,offset))
		game.add_button(content,"Reabrir hilo",func():await update_thread("groups.forum.thread.update",{"threadId":id,"pinned":bool(int(result.thread.pinned)),"locked":false},id,offset))
		game.add_button(content,"Ocultar hilo",func():await update_thread("groups.forum.thread.moderate",{"threadId":id,"state":20},id,offset))
		game.add_button(content,"Restaurar hilo",func():await update_thread("groups.forum.thread.moderate",{"threadId":id,"state":1},id,offset))
		for entry in [["Ocultar mensaje",20],["Restaurar mensaje",1]]:
			game.add_button(content,entry[0],func():if Ui.current(control) and not control.get_selected_items().is_empty():await update_thread("groups.forum.comment.moderate",{"threadId":id,"commentId":int(control.get_item_metadata(control.get_selected_items()[0])),"state":int(entry[1])},id,offset,content))
	game.add_button(content,"Volver al foro",show_forum)
	var pages := HBoxContainer.new();content.add_child(pages);game.add_button(pages,"Mensajes anteriores",func():show_thread(id,maxi(0,offset-20)));game.add_button(pages,"Más mensajes",func():show_thread(id,offset+20))
func show_forum_settings() -> void:
	var content = dialog("Permisos del foro",Vector2i(500,400));var selectors := {}
	for entry in [["read","Lectura"],["messages","Respuestas"],["threads","Nuevos hilos"],["moderation","Moderación"]]:
		var label := Label.new();label.text = entry[1];content.add_child(label);var option := OptionButton.new();content.add_child(option);selectors[entry[0]] = option
		for choice in (["ADMINS","OWNER"] if entry[0] == "moderation" else ["EVERYONE","MEMBERS","ADMINS"] if entry[0] == "read" else ["EVERYONE","MEMBERS","ADMINS","OWNER"]):option.add_item(choice)
		var column: String = {"read":"read_forum","messages":"post_messages","threads":"post_threads","moderation":"mod_forum"}[entry[0]]
		for index in range(option.item_count):
			if option.get_item_text(index) == str(current.get(column,"")):option.select(index)
	game.add_button(content,"Guardar permisos del foro",func():
		var values := {}
		for key in selectors:values[key] = selectors[key].get_item_text(selectors[key].selected)
		await change("groups.forum.settings",values))
