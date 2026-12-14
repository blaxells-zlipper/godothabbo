extends Node
const Ui = preload("res://scripts/ui_lifecycle.gd")
var game
var busy := false;var generation := 0
var last_method := "";var last_result: Dictionary = {}
var poll_fields: Array = []
var ring_window
func _ready():
	game.cms.session_reset.connect(func():generation += 1;busy = false;poll_fields.clear())
	game.cms.native.event_received.connect(func(topic,data):
		if topic == "admission.requested":
			var content: VBoxContainer = game.services.notify(str(data.username)+" solicita entrar en tu sala.")
			game.add_button(content,"Revisar solicitudes",show_doorbell_queue)
		elif topic == "admission.accepted":
			if is_instance_valid(ring_window):ring_window.queue_free()
			game.native_room.generation += 1;game.native_room.apply_open(data.room);game.status.text = "Entrada aceptada."
		elif topic == "admission.denied":game.services.notify("La solicitud de entrada no ha sido aceptada.")
		if topic in ["calendar.claimed","polls.answered","reception.badge.claimed","club.changed"]:
			game.native_economy.refresh()
			if topic == "calendar.claimed":game.native_room.load_inventory()
			if topic == "polls.answered" and data.get("completed",false):game.services.notify(str(data.get("message","Gracias por participar."))))
func dialog(title: String) -> VBoxContainer:return game.moderation_windows.dialog(title,Vector2i(640,620))
func note(parent: Node,message: String):game.services.note(parent,message)
func send(method: String,params: Dictionary = {}) -> Dictionary:
	var reading := method in ["admission.queue","calendar.state","polls.state","reception.state","club.state"]
	if busy and not reading:return {"error":"request_in_progress"}
	var token := generation
	if not reading:busy = true
	var result: Dictionary = await game.cms.native.request(method,params)
	if token != generation:return {"cancelled":true,"error":"native_activity_session_changed"}
	if not reading:busy = false
	last_method = method;last_result = result
	if result.has("error"):
		game.status.text = {"calendar_day_unavailable":"Ese regalo todavía no está disponible o ya venció.","calendar_campaign_unavailable":"Este calendario ya no está disponible.","poll_required_answers_missing":"Completa todas las preguntas obligatorias.","invalid_poll_selection_count":"Revisa cuántas opciones pide cada pregunta.","poll_answer_encoding_unsupported":"Esa respuesta contiene caracteres que esta encuesta no admite.","room_session_required":"Entra en una sala para ver esta actividad.","database_commit_uncertain":"No se confirmó el guardado. Actualiza antes de repetir.","reception_campaign_unavailable":"Esta campaña ya no está disponible.","club_creation_authority_pending":"Este premio de club todavía no está disponible.","doorbell_no_rights_holder":"No hay nadie con derechos para abrirte en esa sala.","doorbell_request_expired":"La solicitud ya no está vigente. Actualiza la lista.","room_rights_required":"Necesitas derechos en esta sala para decidir las entradas.","doorbell_unavailable":"El timbre de esta sala no está disponible."}.get(str(result.error),"No se pudo completar la actividad. Vuelve a actualizar.")
	return result
func show_doorbell(id: int):
	var content = dialog("Sala cerrada");ring_window = game.dialog;var window = ring_window;note(content,"Pide a alguien con derechos que te abra la puerta.")
	game.add_button(content,"Solicitar entrada",func():
		var result := await send("admission.ring",{"roomId":id})
		if Ui.current(content) and result.get("waiting",false):game.status.text = "Esperando respuesta al timbre.")
	game.add_button(content,"Cancelar solicitud",func():
		var result := await send("admission.cancel")
		if result.get("cancelled",false):
			game.status.text = "Solicitud cancelada."
			if is_instance_valid(window):window.queue_free())
func show_doorbell_queue():
	var room_token: int = game.native_room.generation
	var content = dialog("Solicitudes de entrada");var result := await send("admission.queue")
	if result.has("error") or not Ui.current(content) or room_token != game.native_room.generation:return
	if result.requests.is_empty():note(content,"No hay solicitudes pendientes.")
	for request in result.requests:
		note(content,str(request.username))
		game.add_button(content,"Aceptar a "+str(request.username),func():decide_entry(request,true))
		game.add_button(content,"Rechazar a "+str(request.username),func():decide_entry(request,false))
	game.add_button(content,"Actualizar solicitudes",show_doorbell_queue)
func decide_entry(request: Dictionary,accept: bool,origin = null):
	if origin == null:origin = game.dialog
	var room_token: int = game.native_room.generation
	var result := await send("admission.decide",{"userId":int(request.userId),"request":str(request.request),"accept":accept})
	if Ui.current(origin) and room_token == game.native_room.generation and not result.has("error"):show_doorbell_queue()
func show_calendar(state: Dictionary = {}):
	var content = dialog("Calendario de regalos")
	var result: Dictionary = await send("calendar.state") if state.is_empty() else state
	if result.has("error") or not preload("res://scripts/ui_lifecycle.gd").current(content):return
	if result.campaigns.is_empty():note(content,"No hay calendarios activos.");return
	for campaign in result.campaigns:
		note(content,str(campaign.name))
		for day in range(int(campaign.total_days)):
			var taken: bool = result.claims.any(func(row):return int(row.campaign_id) == int(campaign.id) and int(row.day) == day)
			var available: bool = campaign.availableDays.any(func(value):return int(value) == day)
			var control: Button = game.add_button(content,"Día %d%s" % [day+1," · Recogido" if taken else ""],func():claim_day(str(campaign.name),day,false))
			control.disabled = taken or not available
		if result.get("canForce",false):
			var force_day := SpinBox.new();force_day.min_value = 1;force_day.max_value = int(campaign.total_days);content.add_child(force_day)
			game.add_button(content,"Recoger día con permiso especial",func():claim_day(str(campaign.name),int(force_day.value)-1,true))
	game.add_button(content,"Actualizar calendario",show_calendar)
func claim_day(campaign: String,day: int,force := false,origin = null):
	if origin == null:origin = game.dialog
	var result := await send("calendar.claim",{"campaign":campaign,"day":day,"force":force})
	if result.get("claimed",false):game.services.notify("Regalo recibido: "+str(result.get("name","")))
	if Ui.current(origin) and not result.has("error"):show_calendar()
func show_poll():
	var room_token: int = game.native_room.generation
	var content = dialog("Encuesta de la sala");var origin = game.dialog;poll_fields.clear();var result := await send("polls.state")
	if result.has("error") or not Ui.current(content) or room_token != game.native_room.generation:return
	if not result.get("active",false):note(content,"Esta sala no tiene una encuesta activa.");return
	note(content,str(result.poll.title));var previous := {}
	for row in result.answers:previous[int(row.question_id)] = str(row.answer)
	for question in result.questions:
		note(content,str(question.question)+(" · Obligatoria" if int(question.min_selections) > 0 else ""))
		var entry := {"questionId":int(question.id),"type":int(question.type),"controls":[]}
		if int(question.type) in [1,2]:
			var group: ButtonGroup = ButtonGroup.new() if int(question.type) == 1 else null
			for choice in question.choices:
				var control := CheckBox.new();control.text = str(choice.label);control.button_group = group;control.set_meta("poll_value",str(choice.value));content.add_child(control)
				control.button_pressed = str(previous.get(int(question.id),"")).split(":").has(str(choice.value));entry.controls.append(control)
		else:
			var control := LineEdit.new();control.max_length = 255;control.placeholder_text = "Tu respuesta";control.text = str(previous.get(int(question.id),""));content.add_child(control);entry.controls.append(control)
		poll_fields.append(entry)
	game.add_button(content,"Enviar respuestas",func():
		if room_token == game.native_room.generation:submit_poll(int(result.poll.id),origin))
	game.add_button(content,"No participar",func():
		if room_token != game.native_room.generation:return
		var receipt := await send("polls.cancel",{"pollId":int(result.poll.id)})
		if receipt.get("success",false):
			game.status.text = "Encuesta descartada."
			if preload("res://scripts/ui_lifecycle.gd").current(origin):preload("res://scripts/ui_lifecycle.gd").retire(origin))
func submit_poll(id: int,origin = null):
	if origin == null:origin = game.dialog
	var answers: Array = []
	for entry in poll_fields:
		var values: Array = []
		for control in entry.controls:
			if not is_instance_valid(control):return
			if int(entry.type) in [1,2]:
				if control.button_pressed:values.append(str(control.get_meta("poll_value")))
			else:values.append(str(control.text))
		answers.append({"questionId":int(entry.questionId),"values":values})
	var result := await send("polls.submit",{"pollId":id,"answers":answers})
	if result.get("completed",false) and preload("res://scripts/ui_lifecycle.gd").current(origin):preload("res://scripts/ui_lifecycle.gd").retire(origin)
func show_reception():
	var content = dialog("Recepción");var result := await send("reception.state")
	if result.has("error") or not preload("res://scripts/ui_lifecycle.gd").current(content):return
	game.add_button(content,"Calendario de regalos",show_calendar);game.add_button(content,"Encuesta de mi sala",show_poll)
	game.add_button(content,"Mi club",show_club)
	game.add_button(content,"Fabricar objetos",func():game.crafting_windows.show())
	game.add_button(content,"Canjear código",func():game.voucher_windows.show())
	game.add_button(content,"Mercadillo",func():game.marketplace_windows.show())
	game.add_button(content,"Reciclaje",func():game.recycler_windows.show())
	game.add_button(content,"Encuesta de sala",func():game.quick_poll_windows.show_state())
	for news in result.news:
		note(content,str(news.title));note(content,str(news.text))
		if not str(news.button_text).is_empty():game.add_button(content,str(news.button_text),func():open_news(news))
	if result.news.is_empty():note(content,"No hay noticias publicadas.")
	if result.rankingStatus == "active":
		note(content,"Salón de la fama")
		for row in result.ranking:game.add_button(content,"%s · %d puntos" % [str(row.username),int(row.hof_points)],func():game.profile_windows.show_profile(int(row.id)))
	elif result.rankingStatus != "disabled":note(content,"La clasificación necesita una actualización de configuración.")
	var promotion: Dictionary = result.promotion
	if int(promotion.required) > 0:note(content,"%s · %d/%d puntos · Faltan %d" % [str(promotion.name),int(promotion.points),int(promotion.required),int(promotion.remaining)])
	for campaign in result.badgeCampaigns:
		if campaign.has("error"):note(content,"Campaña no disponible: "+str(campaign.key));continue
		game.add_button(content,"Recoger placa: "+game.profile_windows.badge_name(str(campaign.badge)),func():claim_badge(str(campaign.key)))
	if result.limited.enabled:note(content,"Próximo objeto limitado: %s · %d segundos" % [str(result.limited.name),maxi(0,int(result.limited.seconds))])
func claim_badge(key: String):
	var result := await send("reception.badge.claim",{"key":key})
	if result.get("success",false):game.services.notify("Placa disponible en tu perfil.")
func show_club():
	var content = dialog("Mi club");var result := await send("club.state")
	if result.has("error") or not preload("res://scripts/ui_lifecycle.gd").current(content):return
	var club: Array = result.subscriptions.filter(func(row):return str(row.subscription_type).nocasecmp_to("HABBO_CLUB") == 0)
	if club.is_empty():note(content,"No tienes una suscripción de club vigente.")
	for subscription in club:note(content,"Club vigente · %d días restantes" % maxi(1,int(ceil(float(subscription.remaining)/86400.0))))
	note(content,"Límite de amigos: %d · Límite de salas: %d\nRegalos mensuales pendientes: %d" % [int(result.limits.friends),int(result.limits.rooms),maxi(0,int(result.remainingGifts))])
	game.add_button(content,"Regalos mensuales",show_club_gifts)
	if result.get("payday") is Dictionary:
		var upcoming: Dictionary = result.payday
		note(content,"Racha de club: %d días · Compras del periodo: %d créditos\nPróximo pago: %d por racha + %d por compras · Faltan %d minutos." % [int(upcoming.get("streakDays",0)),int(upcoming.get("spent",0)),int(upcoming.get("streakReward",0)),int(upcoming.get("spendReward",0)),maxi(0,int(upcoming.get("timeUntilPayday",0)))])
	for payday in result.pendingPaydays:note(content,"Pago pendiente: %d %s" % [int(payday.total_payout),str(payday.currency)])
	if not result.pendingPaydays.is_empty():game.add_button(content,"Cobrar pagos pendientes",func():
		var receipt := await send("club.claim_payday")
		if Ui.current(content) and not receipt.has("error"):show_club())
	game.add_button(content,"Actualizar club",show_club)
func show_club_gifts():
	var controller = get_node_or_null("ClubGiftWindows")
	if controller == null:
		controller = preload("res://scripts/club_windows.gd").new();controller.name = "ClubGiftWindows";controller.game = game;add_child(controller)
	controller.show()
func open_news(news: Dictionary):
	var link := str(news.button_link)
	if str(news.button_type) != "client":
		if link.begins_with("https://") or link.begins_with("http://"):OS.shell_open(link)
		else:game.status.text = "El enlace de esta noticia no está disponible."
	elif link.begins_with("navigator/goto/") and link.trim_prefix("navigator/goto/").is_valid_int():game.enter_room(int(link.trim_prefix("navigator/goto/")))
	elif link.begins_with("catalog/"):game.services.show_catalog()
	else:game.status.text = "La acción de esta noticia necesita actualizarse."
