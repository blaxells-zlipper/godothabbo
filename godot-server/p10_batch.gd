extends RefCounted
## The original :multi editor submits CR-separated command lines. Every line
## goes through the same command dispatcher with the caller's current rights.
const Text = preload("res://room_text.gd")
const Receipts = preload("res://native_receipts.gd")
var owner_ref: WeakRef
var owner:
	get:return owner_ref.get_ref()
var results: Dictionary = {}

func _init(commands):
	owner_ref = weakref(commands)
	commands.system_commands.feature_handlers.MultiCommand = open

func open(frame: Dictionary,_args: PackedStringArray,_key: String) -> Dictionary:
	if not owner.current(frame):return {"error":"room_session_required"}
	owner.commands.event.emit([int(frame.peer)],"commands.multi",{})
	return {"editor":true}

static func lines(text: String) -> Array:
	if text.to_utf8_buffer().size()>4096 or text.to_utf8_buffer().has(0):return []
	var result: Array = []
	for raw in text.replace("\r\n","\n").replace("\r","\n").split("\n",false):
		var line := raw.replace("<br>","\r").strip_edges()
		if line.is_empty():continue
		if not line.begins_with(":") or Text.java_length(line)>500 or result.size()>=32:return []
		result.append(line)
	return result

func run(uid: int,peer: int,params: Dictionary) -> Dictionary:
	if not params.get("text") is String or not Receipts.valid(params.get("request")):return {"error":"invalid_command_batch"}
	var source := lines(str(params.text))
	if source.is_empty():return {"error":"invalid_command_batch"}
	var room := int(owner.rooms.runtime.membership.get(uid,{}).get("room",0))
	var frame: Dictionary = owner.frame(uid,peer,room)
	if frame.has("error"):return frame
	var allowed: Dictionary = await owner.permission(frame,"MultiCommand")
	if allowed.has("error"):return allowed
	if not owner.current(frame):return {"error":"room_session_required"}
	var key := "%d:%s" % [uid,str(params.request)]
	var signature := JSON.stringify(source).sha256_text()
	if results.has(key):
		if results[key].signature!=signature:return {"error":"operation_request_conflict"}
		return results[key].result.duplicate(true)
	var rows: Array = []
	for index in source.size():
		if not owner.current(frame):
			rows.append({"index":index+1,"error":"room_session_required"});break
		var line := str(source[index])
		var alias := line.substr(1).get_slice(" ",0).to_lower()
		if str(owner.commands.aliases.get(alias,{}).get("class",""))=="MultiCommand":
			rows.append({"index":index+1,"error":"nested_command_batch"});continue
		var request := "multi-"+("%s:%d" % [key,index]).sha256_text()
		var result: Dictionary = await owner.commands.execute(uid,peer,line,request)
		rows.append({"index":index+1,"command":str(result.get("command",alias)),"success":not result.has("error") and result.get("success",true),"error":str(result.get("error",""))})
		if str(result.get("error",""))=="database_commit_uncertain":break
	var reply := {"backend":"godot","lines":rows,"success":rows.size()==source.size() and rows.all(func(row):return row.get("success",false))}
	if results.size()>=256:results.erase(results.keys()[0])
	results[key] = {"signature":signature,"result":reply}
	return reply
