extends RefCounted
## A virtual-bank movement is never resubmitted with a new identity merely
## because its acknowledgement was lost. Only these numeric commands persist.
var owner := 0
var pending: Dictionary = {}
var aliases := {}
func _init():
	var definitions: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://data/bank-commands.json"))
	for row in definitions.commands:
		if str(row["class"]) == "BankBalanceCommand":continue
		for alias in row.aliases:aliases[str(alias).to_lower()] = str(row["class"])
static func path(uid: int) -> String:return "user://native-bank-%d.json" % uid
func identify(message: String) -> Dictionary:
	if not message.begins_with(":"):return {}
	var parts := message.substr(1).split(" ",true)
	while not parts.is_empty() and parts[-1].is_empty():parts.remove_at(parts.size()-1)
	if parts.size() != 2 or not aliases.has(parts[0].to_lower()) or not parts[1].is_valid_int() or parts[1] != parts[1].strip_edges():return {}
	var amount := int(parts[1])
	if amount <= 0 or amount > 2147483647:return {}
	return {"command":str(aliases[parts[0].to_lower()]),"amount":amount}
func reset():owner = 0;pending.clear()
func restore(uid: int) -> Dictionary:
	if uid <= 0:return {"error":"native_bank_session_required"}
	if owner == uid and not pending.is_empty():return {}
	owner = uid;pending.clear()
	if not FileAccess.file_exists(path(uid)):return {}
	var parser := JSON.new()
	if parser.parse(FileAccess.get_file_as_string(path(uid))) != OK:return {"error":"bank_journal_invalid"}
	var value: Variant = parser.data
	var pattern := RegEx.new();pattern.compile("^[a-zA-Z0-9-]{16,80}$")
	if not value is Dictionary or int(value.get("owner",0)) != uid or str(value.get("command","")) not in ["BankDepositCommand","BankWithdrawCommand"] or not (value.get("amount") is int or value.get("amount") is float) or float(value.amount) != floorf(float(value.amount)) or int(value.amount) <= 0 or int(value.amount) > 2147483647 or pattern.search(str(value.get("request",""))) == null:return {"error":"bank_journal_invalid"}
	pending = {"owner":uid,"request":str(value.request),"command":str(value.command),"amount":int(value.amount)};return {}
func begin(uid: int,identity: Dictionary) -> Dictionary:
	var restored := restore(uid)
	if restored.has("error"):return restored
	if not pending.is_empty():return {"error":"bank_confirmation_required"}
	var value := {"owner":uid,"request":"bank-"+Crypto.new().generate_random_bytes(16).hex_encode(),"command":str(identity.command),"amount":int(identity.amount)}
	var destination := ProjectSettings.globalize_path(path(uid));var temporary := destination+".tmp-"+str(OS.get_process_id())
	var file := FileAccess.open(temporary,FileAccess.WRITE)
	if file == null:return {"error":"bank_journal_unwritable"}
	file.store_string(JSON.stringify(value));file.flush();var okay := file.get_error() == OK;file.close()
	if not okay or DirAccess.rename_absolute(temporary,destination) != OK:
		DirAccess.remove_absolute(temporary);return {"error":"bank_journal_unwritable"}
	pending = value;return value
func clear():
	if owner <= 0 or pending.is_empty():return
	var destination := path(owner)
	if FileAccess.file_exists(destination):
		var parser := JSON.new()
		var value: Variant = parser.data if parser.parse(FileAccess.get_file_as_string(destination)) == OK else null
		if value is Dictionary and int(value.get("owner",0)) == owner and str(value.get("request","")) == str(pending.request):DirAccess.remove_absolute(ProjectSettings.globalize_path(destination))
	pending.clear()
