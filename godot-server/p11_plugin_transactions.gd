extends RefCounted
const Receipt = preload("res://native_receipts.gd")
var owner_ref: WeakRef
var owner:
	get:return owner_ref.get_ref()
var database
var receipts
func _init(commands):
	owner_ref = weakref(commands);database = commands.database;receipts = Receipt.new(database)

func begin(f: Dictionary,definition: Dictionary,args: PackedStringArray,key: String,uids: Array) -> Dictionary:
	if not Receipt.valid(key):return {"error":"invalid_operation_request"}
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var targets: Array = [int(f.uid)]
	for uid in uids:
		if not targets.has(int(uid)):targets.append(int(uid))
	targets.sort()
	for id in targets:
		var account: Dictionary = await owner.moderation.account(int(id),true)
		if account.has("error"):return await owner.p10.abort(str(account.error))
	var role: Dictionary = await owner.permission(int(f.uid),int(f.roomId),definition)
	if not role.get("allowed",false):return await owner.p10.abort(str(role.get("error","command_permission_denied")))
	if not owner.p10.current(f):return await owner.p10.abort("native_command_session_required")
	var identity := {"command":str(definition.qualified_class),"args":Array(args.slice(1))}
	var previous: Dictionary = await receipts.lookup(int(f.uid),key,"plugin-command",identity)
	if previous.has("error"):return await owner.p10.abort(str(previous.error))
	if previous.has("receipt"):
		await database.rollback()
		return previous
	return {"identity":identity}

func commit(f: Dictionary,definition: Dictionary,stage: Dictionary,key: String,target: int,result: Dictionary) -> Dictionary:
	result.backend = "godot"
	result.handled = true
	result.success = true
	if (await receipts.save(int(f.uid),key,"plugin-command",stage.identity,result)).has("error"):return await owner.p10.abort()
	if not await owner.moderation.audit(int(f.uid),target,int(f.roomId),"plugin."+str(definition["class"]),JSON.stringify(stage.identity.args)):return await owner.p10.abort()
	if not owner.p10.current(f):return await owner.p10.abort("native_command_session_required")
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain","request":key}
	return result
