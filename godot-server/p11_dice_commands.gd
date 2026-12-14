extends RefCounted
## Original nearby/all dice selectors, backed by the existing durable roller.
const Receipt = preload("res://native_receipts.gd")
const Rules = preload("res://room_furniture.gd")
const Geometry = preload("res://room_geometry.gd")
const Actors = preload("res://p10_actor_commands.gd")
var registry_ref: WeakRef
var registry:
	get:return registry_ref.get_ref()
var receipts
func _init(owner):
	registry_ref = weakref(owner)
	receipts = Receipt.new(owner.database)

static func action(kind: String,args: PackedStringArray) -> Dictionary:
	var roll := kind.begins_with("Roll")
	var all_room := kind == "CloseAllDiceCommand"
	if kind != "RollDiceCommand" and args.size() != 1:return {}
	return {"roll":roll,"all":all_room,"limit":(int(args[1]) if args.size()>1 and Rules.java_integer(args[1]) else 1) if kind=="RollDiceCommand" else 2147483647}

static func selected(room: Dictionary,center: Vector2i,rows: Array,plan: Dictionary) -> Array:
	if plan.limit<=0:return []
	var by_tile := {}
	for row in rows:
		var closed := str(row.extra_data) in ["0",""]
		if closed!=bool(plan.roll):continue
		var point := Vector2i(int(row.x),int(row.y))
		if not by_tile.has(point):by_tile[point] = []
		by_tile[point].append(row)
	if plan.all:return by_tile.values().reduce(func(items,at):return items+at,[])
	var ordered: Array = []
	for offset in Geometry.DIRECTIONS:
		var point: Vector2i = center+offset
		if not room.geometry.tiles.has(point):continue
		for row in by_tile.get(point,[]):
			ordered.append(row)
			if ordered.size()>=int(plan.limit):return ordered
	return ordered

func execute(f: Dictionary,definition: Dictionary,args: PackedStringArray,key: String) -> Dictionary:
	var kind := str(definition["class"])
	if kind=="RigCommand":return await rig(f,definition,args,key)
	var plan := action(kind,args)
	if plan.is_empty():return {"success":true,"unchanged":true}
	var owner = registry.commands
	var rid := int(f.roomId);var uid := int(f.uid);var peer := int(f.peer)
	if f.room.get("mutating",false):return {"error":"furniture_busy"}
	if key.is_empty():key = owner.p10.nonce(key)
	if not Receipt.valid(key):return {"error":"invalid_operation_request"}
	var identity := {"room":rid,"command":str(definition.qualified_class),"args":Array(args.slice(1))}
	var result := await transact(owner,f,definition,identity,key,plan)
	if result.has("error") or result.get("replayed",false):return result
	var count := int(result.count)
	var label := {"RollDiceCommand":"rolldice","RollAllDiceCommand":"rollalldice","CloseDiceCommand":"closedice","CloseAllDiceCommand":"closealldice"}
	var suffix := "no_dice" if kind=="RollDiceCommand" and count==0 else ("rolled" if plan.roll else "closed")
	if count>0 or kind in ["CloseAllDiceCommand","RollDiceCommand"]:
		var names := {"closed":"Se cerraron %count% dados.","rolled":"Se lanzaron los dados.","no_dice":"No hay dados cerrados a tu alrededor."}
		var line: String = await owner.p10.text("dice.cmd_%s.%s" % [label[kind],suffix],names[suffix],{"count":count})
		if owner.p10.current(f):
			if suffix=="no_dice" or owner.p10.chat==null:owner.bank.whisper(uid,peer,rid,line,34)
			else:await owner.p10.chat.execute(uid,peer,{"kind":"shout","message":line,"bubble":34},true,true)
	return result

func rig(f: Dictionary,definition: Dictionary,args: PackedStringArray,key: String) -> Dictionary:
	var owner = registry.commands
	if args.size()!=3 or not Rules.java_integer(args[2]) or int(args[2])<0 or int(args[2])>6:
		return await owner.p10.unchanged(f,"rigging.cmd_rig.wrong","Usa :rig <jugador> <0–6>.")
	var actor := Actors.actor_named(f.room,args[1])
	if actor.is_empty():return await owner.p10.unchanged(f,"rigging.cmd_rig.notfound","%user% no está en la sala.",{"user":args[1]})
	var target: Dictionary = owner.p10.actors.target_frame(actor)
	var request: String = owner.p10.nonce(key)
	var stage: Dictionary = await registry.transactions.begin(f,definition,args,request,[])
	if stage.has("error"):return stage
	if stage.has("receipt"):return stage.receipt
	if not owner.p10.actors.target_current(target,f.room):return await owner.p10.abort("command_target_not_online")
	var result: Dictionary = await registry.transactions.commit(f,definition,stage,request,int(actor.id),{"armed":true,"targetId":int(actor.id)})
	if result.has("error"):return result
	if owner.p10.actors.target_current(target,f.room):owner.rooms.dice.rig(int(actor.id),int(actor.peer),int(args[2]))
	if owner.p10.current(f):
		owner.bank.whisper(int(f.uid),int(f.peer),int(f.roomId),await owner.p10.text("rigging.cmd_rig.success","Se preparó la siguiente tirada de %user%.",{"user":str(actor.name)}),0)
	return result

func transact(owner,f: Dictionary,definition: Dictionary,identity: Dictionary,key: String,plan: Dictionary) -> Dictionary:
	var database = owner.database
	var dice = owner.rooms.dice
	var rid := int(f.roomId);var uid := int(f.uid)
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var account: Dictionary = await owner.moderation.account(uid,true)
	if account.has("error"):return await dice.rollback(str(account.error))
	var p: Dictionary = await owner.permission(uid,rid,definition)
	if p.has("error") or not p.get("allowed",false):return await dice.rollback(str(p.get("error","command_permission_denied")))
	var old: Dictionary = await receipts.lookup(uid,key,"plugin-dice",identity)
	if old.has("error"):return await dice.rollback(str(old.error))
	if old.has("receipt"):
		await database.rollback()
		return old.receipt
	var room: Dictionary = await database.query("SELECT users FROM rooms WHERE id=%d FOR UPDATE" % rid)
	if room.has("error"):return await dice.rollback()
	if room.rows.is_empty() or int(room.rows[0].users)>0 or not owner.p10.current(f):return await dice.rollback("room_session_required")
	var rows: Dictionary = await database.query("SELECT i.id,i.item_id,i.x,i.y,i.extra_data,b.interaction_modes_count FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.room_id=%d AND b.interaction_type='dice' AND b.type='s' ORDER BY i.id FOR UPDATE OF i" % rid)
	if rows.has("error"):return await dice.rollback()
	var changes: Array = []
	var pending: Variant = dice.rigged_face(uid,int(f.peer)) if plan.roll else null
	for row in selected(f.room,f.actor.at,rows.rows,plan):
		var installed: Dictionary = owner.rooms.cached_item(f.room,int(row.id))
		if installed.is_empty() or str(installed.get("interaction_type",""))!="dice":continue
		var forced := 0
		if plan.roll and dice.before_roll.is_valid():
			var effect: Dictionary = dice.before_roll.call(uid,row)
			if effect.get("cancelled",false):continue
			if not owner.rooms.actions.integer(effect.get("result",0)):return await dice.rollback("invalid_dice_override")
			forced = int(effect.get("result",0))
		if pending!=null and changes.is_empty():forced=int(pending)
		var operation: Dictionary = await dice.stage_roll(rid,row,"roll" if plan.roll else "close",forced,changes.size()*100)
		if operation.has("error"):return await dice.rollback(str(operation.error))
		changes.append(operation)
	var result := {"success":true,"count":changes.size(),"itemIds":changes.map(func(entry):return int(entry.itemId))}
	var stored: Dictionary = await receipts.save(uid,key,"plugin-dice",identity,result)
	if stored.has("error") or not await owner.moderation.audit(uid,0,rid,"plugin."+str(definition["class"]),str(result.count)):return await dice.rollback()
	if not owner.p10.current(f):return await dice.rollback("room_session_required")
	if (await database.commit()).has("error"):
		if pending!=null and not changes.is_empty():dice.clear_rig(uid,int(f.peer))
		dice.scan_at = 0;owner.rooms.invalidate(rid)
		return {"error":"database_commit_uncertain","request":key}
	if pending!=null and not changes.is_empty():dice.clear_rig(uid,int(f.peer))
	if owner.p10.current(f):dice.publish_rolls(rid,changes)
	return result
