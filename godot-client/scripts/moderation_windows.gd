extends Node
const Ui = preload("res://scripts/ui_lifecycle.gd")
var game
var busy := false
var generation := 0
var last_result: Dictionary = {}
var ticket_rows: Array = []
var topics: Array = []
var ticket_list: ItemList
var selected: Dictionary = {}
func _ready():
	game.cms.session_reset.connect(func():generation += 1;busy = false;selected.clear();ticket_rows.clear())
	game.cms.native.event_received.connect(func(topic,data):
		if topic == "moderation.alert":game.services.notify(str(data.message)))
func dialog(caption: String,size: Vector2i) -> VBoxContainer:
	var outer: VBoxContainer = game.make_dialog(caption,size);var scroll := ScrollContainer.new();scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL;scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED;outer.add_child(scroll)
	var content := VBoxContainer.new();content.size_flags_horizontal = Control.SIZE_EXPAND_FILL;scroll.add_child(content);return content
func send(method: String,params: Dictionary = {}) -> Dictionary:
	var reading := method in ["moderation.topics","moderation.sanctions.mine","moderation.tickets.mine","moderation.tickets","moderation.user","moderation.logs","moderation.ticket.logs","moderation.room","moderation.visits"]
	if busy and not reading:return {"error":"request_in_progress"}
	var token := generation
	if not reading:busy = true
	var result: Dictionary = await game.cms.native.request(method,params)
	if token != generation:return {"cancelled":true,"error":"native_moderation_session_changed"}
	if not reading:busy = false
	last_result = result
	if result.has("error"):game.status.text = {"moderator_required":"Esta acción requiere permisos del equipo.","support_revision_conflict":"El reporte cambió. Actualiza la lista.","reported_user_not_in_room":"Selecciona a alguien que esté contigo en la sala.","support_ticket_already_picked":"Otro moderador ya está atendiendo el reporte.","support_ticket_owner_required":"Necesitas tomar el reporte antes de resolverlo.","account_muted":"No puedes enviar reportes mientras estés silenciado.","native_moderation_not_enabled":"La asistencia nativa todavía no está habilitada."}.get(str(result.error),"No se pudo completar la acción de asistencia.")
	return result
func show_report(context: Dictionary = {}):
	var content = dialog("Pedir ayuda",Vector2i(540,460));var target := OptionButton.new();content.add_child(target)
	target.add_item("Esta sala",0)
	for id in game.units:
		var actor = game.units[id]
		if int(id) != int(game.self_id) and int(actor.unit_type) == 1:target.add_item(str(actor.actor_name),int(id))
	if not context.is_empty():target.hide()
	var message = game.services.input(content,"Qué ocurrió");message.max_length = 500
	var selector := OptionButton.new();content.add_child(selector)
	var result := await send("moderation.topics")
	if result.has("error") or not preload("res://scripts/ui_lifecycle.gd").current(content):return
	topics = result.topics
	for topic in topics:selector.add_item(str(topic.name_external),int(topic.id))
	game.add_button(content,"Enviar reporte",func():
		var id := target.get_selected_id();var values := {"kind":"room" if id == 0 else "user","userId":id,"topicId":selector.get_selected_id(),"message":message.text};values.merge(context,true)
		var receipt := await send("moderation.report",values)
		if Ui.current(content) and (receipt.get("created",false) or receipt.get("existing",false)):show_tickets(false))
	game.add_button(content,"Mis reportes",func():show_tickets(false));game.add_button(content,"Mis sanciones",show_sanctions)
func show_sanctions():
	var content = dialog("Mis sanciones",Vector2i(580,430));var list := ItemList.new();list.custom_minimum_size.y = 300;content.add_child(list)
	var result := await send("moderation.sanctions.mine")
	if result.has("error") or not Ui.current(list):return
	for row in result.sanctions:list.add_item("Nivel %d · %s" % [int(row.sanction_level),str(row.reason)])
func show_tickets(staff := true):
	var content = dialog("Asistencia" if staff else "Mis reportes",Vector2i(650,560));ticket_list = ItemList.new();ticket_list.custom_minimum_size.y = 300;content.add_child(ticket_list)
	var control := ticket_list
	game.add_button(content,"Actualizar",func():show_tickets(staff))
	if staff:game.add_button(content,"Consultar jugadores y salas",show_tools)
	if staff:game.add_button(content,"Atender reporte",func():
		if not Ui.current(control) or control.get_selected_items().is_empty():return
		selected = control.get_item_metadata(control.get_selected_items()[0]).duplicate(true);show_ticket())
	var result := await send("moderation.tickets" if staff else "moderation.tickets.mine")
	if result.has("error") or not Ui.current(control):return
	ticket_rows = result.tickets
	for row in ticket_rows:
		control.add_item("#%d · %s · %s" % [int(row.id),["Cerrado","Abierto","Asignado"][int(row.state)],str(row.issue)]);control.set_item_metadata(control.item_count-1,row.duplicate(true))
func mutate_ticket(method: String,extra: Dictionary = {},origin = null):
	if origin == null:origin = game.dialog
	extra.ticketId = int(selected.id);extra.revision = int(selected.revision)
	var result := await send(method,extra)
	if Ui.current(origin) and result.get("success",false):show_tickets()
func show_ticket():
	var content = dialog("Reporte #"+str(int(selected.id)),Vector2i(600,620));var detail := Label.new();detail.text = str(selected.issue);detail.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART;content.add_child(detail)
	game.add_button(content,"Tomar reporte",func():await mutate_ticket("moderation.ticket.pick"))
	game.add_button(content,"Liberar reporte",func():await mutate_ticket("moderation.ticket.release"))
	game.add_button(content,"Aplicar medida del motivo y resolver",func():await mutate_ticket("moderation.ticket.default"))
	game.add_button(content,"Cambiar motivo del reporte",show_topic)
	for entry in [["Marcar sin motivo",1],["Marcar abusivo",2],["Marcar resuelto",3]]:game.add_button(content,entry[0],func():await mutate_ticket("moderation.ticket.close",{"outcome":int(entry[1])}))
	var target = game.services.input(content,"ID del jugador",str(int(selected.reported_id)));var message = game.services.input(content,"Mensaje del equipo")
	for entry in [["Avisar al jugador","moderation.alert"],["Aplicar siguiente sanción","moderation.sanction"],["Expulsar de la sala","moderation.kick"]]:game.add_button(content,entry[0],func():await send(entry[1],{"userId":int(target.text),"message":message.text}))
	game.add_button(content,"Información del jugador",func():show_user(int(target.text)))
	game.add_button(content,"Pruebas del reporte",func():show_records("moderation.ticket.logs",{"ticketId":int(selected.id)},"Pruebas del reporte"))
	game.add_button(content,"Información de la sala",func():show_room(int(selected.room_id)))
	for entry in [["Sanción desde silencio","mute"],["Sanción desde bloqueo","ban"],["Sanción desde comercio","trade"]]:game.add_button(content,entry[0],func():await send("moderation.sanction",{"userId":int(target.text),"message":message.text,"mode":entry[1],"duration":3600,"banType":3}))
	game.add_button(content,"Volver a reportes",func():show_tickets())
func show_topic():
	var content = dialog("Motivo del reporte",Vector2i(540,350));var result := await send("moderation.topics")
	if result.has("error") or not preload("res://scripts/ui_lifecycle.gd").current(content):return
	var options := OptionButton.new();content.add_child(options)
	for row in result.topics:options.add_item(str(row.name_external),int(row.id))
	game.add_button(content,"Guardar motivo",func():await mutate_ticket("moderation.ticket.topic",{"topicId":options.get_selected_id()}))
func show_tools():
	var content = dialog("Herramientas de asistencia",Vector2i(580,540));var user = game.services.input(content,"ID del jugador");var room = game.services.input(content,"ID de la sala")
	game.add_button(content,"Consultar jugador",func():show_user(int(user.text)))
	game.add_button(content,"Consultar sala",func():show_room(int(room.text)))
	game.add_button(content,"Conversaciones del jugador",func():show_records("moderation.logs",{"userId":int(user.text)},"Conversaciones del jugador"))
	game.add_button(content,"Visitas del jugador",func():show_records("moderation.visits",{"userId":int(user.text)},"Visitas del jugador"))
	var name = game.services.input(content,"Nombre para visita de embajador")
	game.add_button(content,"Visitar como embajador",func():
		var result := await send("moderation.ambassador.visit",{"username":name.text})
		if result.has("roomId"):await game.native_room.open(int(result.roomId)))
	game.add_button(content,"Recordatorio de embajador",func():await send("moderation.ambassador.alert",{"userId":int(user.text)}))
func show_user(id: int):
	var content = dialog("Información del jugador",Vector2i(620,650));var result := await send("moderation.user",{"userId":id})
	if result.has("error") or not preload("res://scripts/ui_lifecycle.gd").current(content):return
	var user: Dictionary = result.user;var detail := Label.new();detail.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART;detail.text = "%s · %s\n%s\n%s\nReportes: %d · Abusivos: %d · Bloqueos: %d\nCuenta: %d minutos · Sin conexión: %d minutos" % [str(user.username),"Conectado" if user.online else "Desconectado",str(user.rank_name),str(user.mail),int(user.reports),int(user.abusive),int(user.bans),int(user.accountMinutes),int(user.offlineMinutes)];content.add_child(detail)
	for row in result.sanctions:
		var note := Label.new();note.text = "Sanción nivel %d · %s" % [int(row.sanction_level),str(row.reason)];note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART;content.add_child(note)
	var options := OptionButton.new();content.add_child(options)
	for row in result.bans:
		if int(row.revoked) == 0:options.add_item("#%d · %s · %s" % [int(row.id),str(row.type),str(row.ban_reason)],int(row.id))
	var reason = game.services.input(content,"Motivo del desbloqueo");reason.max_length = 200
	game.add_button(content,"Revocar bloqueo seleccionado",func():
		if options.item_count == 0:return
		var receipt := await send("moderation.unban",{"userId":id,"banId":options.get_selected_id(),"message":reason.text})
		if Ui.current(content) and receipt.get("success",false):show_user(id))
	game.add_button(content,"Ver conversaciones",func():show_records("moderation.logs",{"userId":id},"Conversaciones del jugador"))
	game.add_button(content,"Ver visitas",func():show_records("moderation.visits",{"userId":id},"Visitas del jugador"))
func show_room(id: int):
	var content = dialog("Información de la sala",Vector2i(620,560));var result := await send("moderation.room",{"roomId":id})
	if result.has("error") or not preload("res://scripts/ui_lifecycle.gd").current(content):return
	var room: Dictionary = result.room;var detail := Label.new();detail.text = "%s\n%s\nPropietario: %s · Personas: %d\n%s" % [str(room.name),str(room.description),str(room.owner_name),int(room.users),"Propietario presente" if room.ownerInRoom else "Propietario ausente"];detail.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART;content.add_child(detail)
	var lock_door := CheckBox.new();lock_door.text = "Cerrar la puerta";content.add_child(lock_door)
	var change_title := CheckBox.new();change_title.text = "Cambiar título inapropiado";content.add_child(change_title)
	var kick_users := CheckBox.new();kick_users.text = "Expulsar visitantes";content.add_child(kick_users)
	game.add_button(content,"Aplicar acciones de sala",func():await send("moderation.room.action",{"roomId":id,"lockDoor":lock_door.button_pressed,"changeTitle":change_title.button_pressed,"kickUsers":kick_users.button_pressed}))
	game.add_button(content,"Ver conversaciones de sala",func():show_records("moderation.logs",{"roomId":id},"Conversaciones de sala"))
func show_records(method: String,params: Dictionary,caption: String):
	var content = dialog(caption,Vector2i(700,540));var list := ItemList.new();list.custom_minimum_size.y = 400;content.add_child(list)
	var result := await send(method,params)
	if result.has("error") or not Ui.current(list):return
	for row in result.get("logs",result.get("visits",[])):
		if row.has("message"):list.add_item("%s: %s" % [str(row.get("username",row.get("user_from_id",row.get("user_id","")))),str(row.message)])
		else:list.add_item("%s · %s · %s" % [str(row.get("username","")),str(row.get("name","")),Time.get_datetime_string_from_unix_time(int(row.timestamp))])
