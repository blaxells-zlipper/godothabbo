extends Node
var game
var busy := false;var generation := 0;var voted := false
var current := {};var last_result := {};var last_method := "";var last_event := ""
var panel;var summary: Label;var yes: Button;var no: Button;var deadline := 0
func _ready():
	game.cms.session_reset.connect(reset)
	game.cms.native.event_received.connect(receive)
func reset():
	generation += 1;busy = false;voted = false;current.clear();last_result.clear();last_event = ""
	if is_instance_valid(panel):preload("res://scripts/ui_lifecycle.gd").retire(panel)
func receive(topic: String,data: Dictionary):
	if not game.native_room.enabled or int(data.get("roomId",0)) != int(game.current_room):return
	if topic == "polls.quick.started":last_event = topic;show(data);return
	if topic not in ["polls.quick.answered","polls.quick.closed"] or str(data.get("quizId","")) != str(current.get("quizId","")):return
	last_event = topic
	if int(data.get("voterId",0)) == int(game.self_id):voted = true
	var result := data.duplicate(true);result.voted = voted;render(result)
func _process(_delta: float):
	if not is_instance_valid(panel) or not is_instance_valid(summary):return
	if int(current.get("roomId",0)) != int(game.current_room):reset();return
	update_controls()
func update_controls():
	if not is_instance_valid(summary):return
	var remaining := maxi(0,int(ceil(float(deadline-Time.get_ticks_msec())/1000.0)))
	var active := bool(current.get("active",false)) and remaining > 0
	summary.text = "%s\nSí: %d · No: %d\n%s" % [str(current.get("question","No hay una encuesta de sala activa.")),int(current.get("yes",0)),int(current.get("no",0)),("Quedan %d segundos." % remaining) if active else "Encuesta cerrada."]
	if is_instance_valid(yes):yes.disabled = busy or voted or not active
	if is_instance_valid(no):no.disabled = busy or voted or not active
func render(data: Dictionary):
	current = data.duplicate(true);voted = bool(data.get("voted",voted));deadline = Time.get_ticks_msec()+int(data.get("remaining",0))*1000;update_controls()
func show(data: Dictionary):
	if str(data.get("quizId","")) != str(current.get("quizId","")):
		generation += 1;busy = false;voted = false
	var content = game.services.window("quick_poll","Encuesta de sala",Vector2i(460,320));panel = game.services.windows.quick_poll
	summary = game.services.note(content,"");yes = game.add_button(content,"Sí",func():vote("1"));no = game.add_button(content,"No",func():vote("0"));game.add_button(content,"Actualizar encuesta",show_state)
	render(data)
func show_state():
	if busy:return
	var token := generation;var room := int(game.current_room);busy = true
	var result: Dictionary = await game.cms.native.request("polls.quick_state")
	if token != generation:return
	busy = false
	if room != int(game.current_room):return
	last_method = "polls.quick_state";last_result = result
	if result.has("error"):game.status.text = "Entra en una sala para consultar su encuesta.";return
	show(result)
func vote(answer: String):
	if busy or voted or not current.get("active",false):return
	var token := generation;var id := str(current.get("quizId",""));busy = true;update_controls()
	var result: Dictionary = await game.cms.native.request("polls.quick_vote",{"quizId":id,"answer":answer})
	if token != generation:return
	busy = false
	if id != str(current.get("quizId","")):return
	last_method = "polls.quick_vote";last_result = result
	if not result.has("error"):render(result)
	else:
		game.status.text = {"quick_poll_expired":"La encuesta ya terminó.","quick_poll_not_found":"Esta pregunta ya no está activa.","room_session_required":"Entra de nuevo en la sala para participar."}.get(str(result.error),"No se pudo confirmar tu respuesta. Actualiza la encuesta antes de repetir.")
		if str(result.error) in ["quick_poll_expired","quick_poll_not_found","room_session_required"]:current.active = false
		update_controls()
