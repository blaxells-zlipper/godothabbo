extends RefCounted
## Original core-only adapters. Registry/aliases remain in Commands; this module
## never registers a plugin command or publishes a mutation before its commit.
const Mysql=preload("res://mysql.gd")
const Receipts=preload("res://native_receipts.gd")
const Numeric=preload("res://clothing_validation.gd")
const Grants=preload("res://p10_command_grants.gd")
const Actors=preload("res://p10_actor_commands.gd")
const Inventories=preload("res://p10_inventory_commands.gd")
const RoomCommands=preload("res://p10_room_commands.gd")
const RewardCommands=preload("res://p10_rewards_commands.gd")
const SystemCommands=preload("res://p10_system_commands.gd")
const BundleCommand=preload("res://p10_room_bundle_command.gd")
const Shutdown=preload("res://p10_shutdown.gd")
var owner_ref: WeakRef
var commands:
	get:return owner_ref.get_ref()
var database;var rooms;var moderation;var social;var receipts;var grants;var actors;var inventories;var room_commands;var reward_commands;var system_commands;var bundle_command
var rewards;var progression;var economy;var activity;var chat;var club;var calendar;var trading
var wallet_changed: Callable
var shutdown
var KINDS: Array=[]
var busy:=false
func _init(owner):
	owner_ref=weakref(owner);database=owner.database;rooms=owner.rooms;moderation=owner.moderation;social=owner.social;receipts=Receipts.new(database)
	grants=Grants.new(self);KINDS.append_array(Grants.KINDS)
	actors=Actors.new(self);KINDS.append_array(Actors.KINDS)
	inventories=Inventories.new(self);KINDS.append_array(Inventories.KINDS)
	room_commands=RoomCommands.new(self);KINDS.append_array(RoomCommands.KINDS)
	reward_commands=RewardCommands.new(self);KINDS.append_array(RewardCommands.KINDS)
	system_commands=SystemCommands.new(self);KINDS.append_array(SystemCommands.KINDS)
	bundle_command=BundleCommand.new(self);KINDS.append_array(BundleCommand.KINDS)
	shutdown=Shutdown.new(self)
	system_commands.feature_handlers.ShutdownCommand=shutdown.schedule
func frame(uid: int,peer: int,rid: int) -> Dictionary:
	var member: Dictionary=rooms.runtime.membership.get(uid,{})
	var room: Dictionary=rooms.runtime.rooms.get(rid,{})
	if social.peer(uid)!=peer or int(member.get("peer",0))!=peer or int(member.get("room",0))!=rid or room.is_empty() or not room.actors.has(uid):return {"error":"room_session_required"}
	return {"uid":uid,"peer":peer,"roomId":rid,"member":member.duplicate(true),"room":room,"actor":room.actors[uid]}
func current(f: Dictionary) -> bool:
	return social.peer(int(f.uid))==int(f.peer) and rooms.runtime.membership.get(int(f.uid),{})==f.member and is_same(rooms.runtime.rooms.get(int(f.roomId)),f.room) and is_same(f.room.actors.get(int(f.uid)),f.actor)
func definition(kind: String) -> Dictionary:
	for value in commands.definitions:
		if str(value.get("class",""))==kind and not value.has("qualified_class"):return value
	return {}
func permission(f: Dictionary,kind: String) -> Dictionary:
	var d:=definition(kind)
	if d.is_empty():return {"error":"invalid_command_definition"}
	var p: Dictionary=await commands.permission(int(f.uid),int(f.roomId),d)
	if p.has("error"):return p
	return {} if p.get("allowed",false) else {"error":"command_permission_denied"}
func nonce(key: String) -> String:return key if not key.is_empty() else "core-"+Crypto.new().generate_random_bytes(16).hex_encode()
func identity(kind: String,args: PackedStringArray) -> Dictionary:return {"command":kind,"args":Array(args.slice(1))}
func abort(code: String="database_unavailable") -> Dictionary:
	await database.rollback();return {"error":code}
func begin(f: Dictionary,kind: String,args: PackedStringArray,key: String,targets: Array) -> Dictionary:
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var ids: Array=targets.duplicate()
	if not ids.has(int(f.uid)):ids.append(int(f.uid))
	ids.sort();var accounts: Dictionary={}
	for id in ids:
		var user: Dictionary=await moderation.account(int(id),true)
		if user.has("error"):return await abort(str(user.error))
		accounts[int(id)]=user
	var allowed: Dictionary=await permission(f,kind)
	if allowed.has("error"):return await abort(str(allowed.error))
	if not current(f):return await abort("native_command_session_required")
	var previous: Dictionary=await receipts.lookup(int(f.uid),key,"core-command",identity(kind,args))
	if previous.has("error"):return await abort(str(previous.error))
	if previous.has("receipt"):await database.rollback();return previous
	return {"accounts":accounts}
func commit(f: Dictionary,kind: String,args: PackedStringArray,key: String,result: Dictionary) -> Dictionary:
	result.backend="godot";result.success=true;result.handled=true
	var saved: Dictionary=await receipts.save(int(f.uid),key,"core-command",identity(kind,args),result)
	if saved.has("error"):return await abort(str(saved.error))
	if not await moderation.audit(int(f.uid),0,int(f.roomId),"command."+kind," ".join(args)):return await abort()
	if not current(f):return await abort("native_command_session_required")
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain","request":key}
	return result
func text(key: String,fallback: String,values: Dictionary={}) -> String:
	var message: String=await commands.bank.text(key,fallback)
	for field in values:message=message.replace("%"+str(field)+"%",str(values[field]))
	return message
func unchanged(f: Dictionary,key: String="",fallback: String="",values: Dictionary={}) -> Dictionary:
	if not key.is_empty() and current(f):commands.bank.whisper(int(f.uid),int(f.peer),int(f.roomId),await text(key,fallback,values),34)
	return {"handled":true,"success":false,"unchanged":true}
func publish_wallet(uid: int):
	if wallet_changed.is_valid():await wallet_changed.call(uid)
	elif economy!=null:
		var balance: Dictionary=await economy.wallet(uid)
		if not balance.has("error") and social.peer(uid)>0:economy.event.emit([social.peer(uid)],"economy.wallet",balance)
func execute(uid: int,peer: int,rid: int,kind: String,args: PackedStringArray,request: String="") -> Dictionary:
	if not KINDS.has(kind):return {"error":"unknown_core_command"}
	var f:=frame(uid,peer,rid)
	if f.has("error"):return f
	var allowed: Dictionary=await permission(f,kind)
	if allowed.has("error"):return allowed
	if busy:return {"error":"core_command_busy"}
	var key:=nonce(request)
	if not Receipts.valid(key):return {"error":"invalid_operation_request"}
	var previous: Dictionary=await receipts.lookup(uid,key,"core-command",identity(kind,args))
	if previous.has("error"):return previous
	if previous.has("receipt"):
		if previous.receipt.get("adapter",false):return await system_commands.invoke_handler(f,kind,args,key)
		for change in previous.receipt.get("changes",[]):
			if not change.has("badge"):await publish_wallet(int(change.userId))
		return previous.receipt
	busy=true
	var result: Dictionary
	if Actors.KINDS.has(kind):result=await actors.execute(f,kind,args,key)
	elif Inventories.KINDS.has(kind):result=await inventories.execute(f,kind,args,key)
	elif RoomCommands.KINDS.has(kind):result=await room_commands.execute(f,kind,args,key)
	elif RewardCommands.KINDS.has(kind):result=await reward_commands.execute(f,kind,args,key)
	elif SystemCommands.KINDS.has(kind):result=await system_commands.execute(f,kind,args,key)
	elif BundleCommand.KINDS.has(kind):result=await bundle_command.execute(f,kind,args,key)
	else:result=await grants.execute(f,kind,args,key)
	busy=false;return result
func walk_override(uid: int,peer: int,params: Dictionary) -> Dictionary:return actors.walk_override(uid,peer,params)
