extends Node
## Original uniform-gate owner controls reuse native saved outfits; no figure
## codes or implementation fields are exposed in the player's window.
const Ui = preload("res://scripts/ui_lifecycle.gd")
var game
var current: Dictionary = {}
var last_result: Dictionary = {}
var busy := false
var generation := 0
var room_generation := -1
func _ready():game.cms.session_reset.connect(reset)
func reset():
	generation += 1;busy = false;current.clear();room_generation = -1
	var window = game.services.windows.get("football_gate")
	if is_instance_valid(window):Ui.retire(window)
	game.services.windows.erase("football_gate")
func add_option(control: OptionButton,label: String,figure: String):
	control.add_item(label);control.set_item_metadata(control.item_count-1,figure)
func show(data: Dictionary):
	generation += 1;var token := generation;room_generation = int(game.native_room.generation)
	current = data.duplicate(true);last_result = data;busy = false
	var content: VBoxContainer = game.services.window("football_gate","Uniformes de fútbol",Vector2i(500,330))
	game.services.note(content,"El uniforme se usa dentro de la sala. Al salir recuperas tu ropa.")
	if not data.get("canEdit",false):game.services.note(content,"Solo el dueño de la sala puede guardar los uniformes.");return
	var saved: Dictionary = await game.cms.native.request("profile.wardrobe",{})
	if token != generation or not Ui.current(content) or room_generation != int(game.native_room.generation):return
	var actor = game.units.get(int(game.self_id));var look := "";var gender := "M"
	if is_instance_valid(actor):look = str(actor.figure);gender = str(actor.get_meta("unit",{}).get("gender","M"))
	for variant in [["M","Masculino","maleFigure"],["F","Femenino","femaleFigure"]]:
		game.services.note(content,str(variant[1]))
		var options := OptionButton.new();content.add_child(options)
		add_option(options,"Uniforme guardado",str(data.get(variant[2],"")))
		if gender == str(variant[0]) and not look.is_empty():add_option(options,"Mi ropa actual",look)
		add_option(options,"Sin uniforme","")
		for entry in saved.get("looks",[]):
			if str(entry.gender).to_upper() == str(variant[0]):add_option(options,"Conjunto "+str(int(entry.slot_id)),str(entry.look))
		var feedback := Label.new();feedback.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART;content.add_child(feedback)
		game.services.button(content,"Guardar "+str(variant[1]).to_lower(),save.bind(int(data.itemId),str(variant[0]),options,feedback,token,room_generation))
func save(id: int,gender: String,options: OptionButton,feedback: Label,token: int,room_token: int):
	if busy or token != generation or not Ui.current(options):return
	if room_token != int(game.native_room.generation) or not game.native_room.active:reset();return
	busy = true;var figure := str(options.get_item_metadata(options.selected))
	last_result = await game.cms.native.request("rooms.football_gate.save",{"itemId":id,"gender":gender,"figure":figure})
	if token != generation or room_token != int(game.native_room.generation):return
	busy = false
	if not Ui.current(feedback):return
	if last_result.has("error"):
		feedback.text = {"room_owner_required":"Solo el dueño de la sala puede guardar un uniforme.","invalid_football_uniform":"Ese conjunto no se pudo guardar.","database_commit_uncertain":"Entra de nuevo a la sala para comprobar el uniforme guardado."}.get(str(last_result.error),"No se pudo guardar el uniforme. Vuelve a intentarlo.")
	else:feedback.text = "Uniforme guardado."
