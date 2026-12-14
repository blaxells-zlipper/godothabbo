extends Node
const Ui = preload("res://scripts/ui_lifecycle.gd")
var game
var busy := false
var generation := 0
var tour: Dictionary = {};var review: Dictionary = {};var last_result: Dictionary = {}
var messages: Array = [];var invitation := 0
var tour_events := 0;var review_events := 0
var session_content;var session_note: Label;var session_history: ItemList;var session_message: LineEdit;var session_complaint: LineEdit;var session_typing: Label;var session_actions
var review_content;var review_note: Label;var review_history: ItemList;var review_actions
var session_serial := 0;var review_serial := 0;var session_loading := false
func _ready():
	game.cms.session_reset.connect(func():
		generation += 1;busy = false;tour.clear();review.clear();messages.clear();invitation = 0
		tour_events += 1;review_events += 1;session_serial += 1;review_serial += 1;session_loading = false)
	game.cms.native.event_received.connect(receive)
func receive(topic: String,data: Dictionary):
	match topic:
		"guides.state":
			var previous_id := int(tour.get("id",0));var previous_state := str(tour.get("state",""))
			tour_events += 1;tour = data.duplicate(true);messages = tour.get("messages",[]).duplicate(true)
			if previous_id != int(tour.get("id",0)):invitation = 0
			render_session()
			if str(tour.get("state","")) == "offered" and int(tour.get("helper",0)) == int(game.self_id) and (previous_id != int(tour.get("id",0)) or previous_state != "offered") and not Ui.current(session_content):
				var notice: VBoxContainer = game.services.notify("Un jugador solicita tu ayuda.");game.add_button(notice,"Ver solicitud de ayuda",show_session)
		"guides.message":
			tour_events += 1
			# Each event represents one real message. Identical messages in the same
			# second are legitimate, so do not deduplicate their text/timestamp.
			if not tour.is_empty():
				if not tour.has("messages"):tour.messages = []
				tour.messages.append(data.duplicate(true));messages = tour.messages.duplicate(true);render_session()
			elif Ui.current(session_content) and not session_loading:refresh_session(session_content)
			if Ui.current(session_typing):session_typing.text = ""
		"guides.typing":
			if Ui.current(session_typing):session_typing.text = "La otra persona está escribiendo…" if data.get("typing",false) else ""
		"guides.invitation":
			tour_events += 1;invitation = int(data.get("roomId",0));render_session()
			if not Ui.current(session_content) and int(tour.get("requester",0)) == int(game.self_id):
				var notice: VBoxContainer = game.services.notify("Tu guía te invita a su sala.");game.add_button(notice,"Ver invitación del guía",show_session)
		"guardians.state":
			var previous_id := int(review.get("id",0));review_events += 1;review = data.duplicate(true);render_review()
			if int(review.get("id",0)) != previous_id and str(review.get("state","")) == "open" and not Ui.current(review_content):
				var notice: VBoxContainer = game.services.notify("Tienes una conversación pendiente de revisión.");game.add_button(notice,"Ver revisión de conversación",show_review)
func send(method: String,params: Dictionary = {}) -> Dictionary:
	if busy:return {"error":"request_in_progress"}
	var token := generation;busy = true;var result: Dictionary = await game.cms.native.request(method,params)
	if token != generation:return {"cancelled":true,"error":"native_help_session_changed"}
	busy = false;last_result = result
	if result.has("error"):game.status.text = {"guide_permission_required":"Tu cuenta no tiene permisos para estar de guardia.","guardian_report_cooldown":"Espera antes de enviar otra revisión.","guide_session_active":"Ya estás atendiendo o esperando una ayuda.","guardian_acceptance_required":"Primero acepta la revisión."}.get(str(result.error),"No se pudo completar la solicitud de ayuda.")
	return result
func dialog(title: String,size: Vector2i) -> VBoxContainer:return game.moderation_windows.dialog(title,size)
func show_help():
	var content = dialog("Ayuda de un guía",Vector2i(560,460));var message = game.services.input(content,"En qué necesitas ayuda")
	game.add_button(content,"Solicitar guía",func():
		var sequence := tour_events;var result := await send("guides.request",{"message":message.text})
		if result.has("tour") and not result.get("cancelled",false):
			if sequence == tour_events:tour = result.tour;messages = tour.get("messages",[]).duplicate(true)
			if Ui.current(content):show_session())
	game.add_button(content,"Ver mi sesión",show_session)
	game.add_button(content,"Estar de guardia",show_duty)
	game.add_button(content,"Revisar conversación",show_review)
func show_duty():
	var content = dialog("Guardia de ayuda",Vector2i(480,360));var guide := CheckBox.new();guide.text = "Atender solicitudes de ayuda";guide.button_pressed = true;content.add_child(guide)
	var guardian := CheckBox.new();guardian.text = "Revisar reportes de conversación";guardian.button_pressed = true;content.add_child(guardian)
	game.add_button(content,"Activar guardia",func():await send("guides.duty",{"active":true,"guide":guide.button_pressed,"guardian":guardian.button_pressed}))
	game.add_button(content,"Desactivar guardia",func():await send("guides.duty",{"active":false}))
	game.add_button(content,"Ver mi sesión",show_session)
	game.add_button(content,"Ver revisión",show_review)
func clear_actions(parent):
	for child in parent.get_children():parent.remove_child(child);child.queue_free()
func show_session():
	var content = dialog("Sesión de ayuda",Vector2i(600,650));session_content = content;session_serial += 1;session_loading = false
	session_note = Label.new();session_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART;content.add_child(session_note)
	session_history = ItemList.new();session_history.custom_minimum_size.y = 180;content.add_child(session_history)
	session_message = game.services.input(content,"Mensaje de ayuda")
	session_message.text_changed.connect(func(text):
		if Ui.current(content) and str(tour.get("state","")) == "active":game.cms.native.request("guides.typing",{"typing":not text.is_empty()}))
	session_typing = Label.new();content.add_child(session_typing)
	session_complaint = game.services.input(content,"Motivo para reportar esta ayuda");session_complaint.max_length = 500
	session_actions = VBoxContainer.new();content.add_child(session_actions)
	render_session();await refresh_session(content)
func refresh_session(origin = null):
	if origin == null:origin = session_content
	if not Ui.current(origin) or origin != session_content or session_loading:return
	session_loading = true;session_serial += 1
	var serial := session_serial;var token := generation;var sequence := tour_events
	var result: Dictionary = await game.cms.native.request("guides.state")
	if token != generation or serial != session_serial:return
	session_loading = false
	if not Ui.current(origin) or origin != session_content:return
	last_result = result
	if result.has("error"):session_note.text = "No se pudo actualizar la sesión de ayuda.";return
	if sequence == tour_events:
		tour = result.get("tour",{}).duplicate(true);messages = tour.get("messages",[]).duplicate(true)
	elif tour.is_empty():
		# A line arriving before the initial snapshot has no tour id. Fetch a
		# fresh authoritative history rather than guessing or losing that line.
		call_deferred("refresh_session",origin);return
	render_session()
func render_session():
	if not Ui.current(session_content) or not Ui.current(session_actions):return
	var content = session_content;var active := str(tour.get("state","")) == "active"
	session_note.text = "No tienes una sesión de ayuda activa." if tour.is_empty() else str({"offered":"Esperando aceptación","active":"Ayuda en curso","ended":"Ayuda finalizada","reported":"Se ha enviado el reporte al equipo","unavailable":"No hay guías disponibles","disconnected":"La otra persona se desconectó"}.get(str(tour.get("state","")),"Buscando ayuda"))+" · "+str(tour.get("message",""))
	session_history.clear()
	for line in tour.get("messages",[]):session_history.add_item(("Tú" if int(line.userId) == int(game.self_id) else "Guía" if int(line.userId) == int(tour.get("helper",0)) else "Solicitante")+": "+str(line.message))
	session_message.visible = active;session_complaint.visible = active;session_typing.visible = active
	clear_actions(session_actions)
	game.add_button(session_actions,"Actualizar sesión",func():refresh_session(content))
	if tour.is_empty():return
	var helper := int(tour.get("helper",0)) == int(game.self_id)
	if str(tour.get("state","")) == "offered" and helper:
		game.add_button(session_actions,"Aceptar ayuda",func():session_action("guides.handle",{"accept":true},content))
		game.add_button(session_actions,"Rechazar ayuda",func():session_action("guides.handle",{"accept":false},content))
	if str(tour.get("state","")) == "ended":
		if not helper:
			for entry in [["Recomendar guía",true],["No recomendar",false]]:game.add_button(session_actions,entry[0],func():session_action("guides.recommend",{"recommend":entry[1]},content))
		return
	if not active:
		if not helper:game.add_button(session_actions,"Cancelar ayuda",func():session_action("guides.cancel",{},content))
		return
	game.add_button(session_actions,"Enviar mensaje de ayuda",func():
		var text := session_message.text;var result := await session_action("guides.message",{"message":text},content)
		if Ui.current(content) and not result.has("error") and session_message.text == text:session_message.clear())
	if helper:
		game.add_button(session_actions,"Invitar a mi sala",func():session_action("guides.invite",{},content))
		game.add_button(session_actions,"Visitar al solicitante",func():
			var room_token: int = game.native_room.generation;var visit := await send("guides.visit")
			if Ui.current(content) and room_token == game.native_room.generation and visit.has("roomId"):await game.native_room.open(int(visit.roomId)))
	elif invitation > 0:
		var destination := invitation
		game.add_button(session_actions,"Aceptar invitación",func():game.native_room.open(destination))
	game.add_button(session_actions,"Cerrar ayuda",func():session_action("guides.close",{},content))
	if not helper:game.add_button(session_actions,"Cancelar ayuda",func():session_action("guides.cancel",{},content))
	game.add_button(session_actions,"Reportar a la otra persona",func():session_action("guides.report",{"message":session_complaint.text},content))
func session_action(method: String,params: Dictionary,origin) -> Dictionary:
	var result := await send(method,params)
	if Ui.current(origin) and origin == session_content and not result.has("error"):await refresh_session(origin)
	return result
func request_review(target: int):
	var result := await send("guardians.request",{"userId":target})
	if result.get("created",false):game.status.text = "La conversación se ha enviado a revisión."
func show_review():
	var content = dialog("Revisión de conversación",Vector2i(620,600));review_content = content;review_serial += 1
	review_history = ItemList.new();review_history.custom_minimum_size.y = 240;content.add_child(review_history)
	review_note = Label.new();content.add_child(review_note)
	review_actions = VBoxContainer.new();content.add_child(review_actions)
	render_review();await refresh_review(content)
func refresh_review(origin = null):
	if origin == null:origin = review_content
	if not Ui.current(origin) or origin != review_content:return
	review_serial += 1;var serial := review_serial;var token := generation;var sequence := review_events
	var result: Dictionary = await game.cms.native.request("guardians.state")
	if token != generation or serial != review_serial or not Ui.current(origin) or origin != review_content:return
	last_result = result
	if result.has("error"):
		if str(result.error) == "guardian_review_required":review.clear();render_review()
		else:review_note.text = "No se pudo actualizar la revisión."
		return
	if sequence == review_events:review = result.get("review",{}).duplicate(true)
	render_review()
func render_review():
	if not Ui.current(review_content) or not Ui.current(review_actions):return
	var content = review_content;review_history.clear()
	for line in review.get("chat",[]):review_history.add_item("Participante %d: %s" % [int(line.speaker)+1,str(line.message)])
	review_note.text = "No tienes una conversación pendiente de revisión." if review.is_empty() else str({"open":"Revisión en curso","expired":"La invitación ha caducado","forwarded":"Derivada al equipo de asistencia","closed":"Revisión finalizada"}.get(str(review.get("state","")),"Revisión finalizada"))
	clear_actions(review_actions);game.add_button(review_actions,"Actualizar revisión",func():refresh_review(content))
	if str(review.get("state","")) != "open":return
	if not review.get("accepted",false):
		game.add_button(review_actions,"Aceptar revisión",func():review_action("guardians.accept",{"accept":true},content))
		game.add_button(review_actions,"Rechazar revisión",func():review_action("guardians.accept",{"accept":false},content))
	elif not review.get("voted",false):
		for entry in [["Aceptable",0],["Inapropiado",1],["Muy inapropiado",2]]:game.add_button(review_actions,entry[0],func():review_action("guardians.vote",{"vote":int(entry[1])},content))
	game.add_button(review_actions,"Dejar revisión",func():review_action("guardians.withdraw",{},content))
func review_action(method: String,params: Dictionary,origin):
	var result := await send(method,params)
	if Ui.current(origin) and origin == review_content and not result.has("error"):await refresh_review(origin)
