extends RefCounted
## Original wallet and badge families, including their asymmetric online scope.
const Mysql=preload("res://mysql.gd")
const Numeric=preload("res://clothing_validation.gd")
const KINDS=["CreditsCommand","PixelCommand","PointsCommand","MassCreditsCommand","MassPixelsCommand","MassPointsCommand","RoomCreditsCommand","RoomPixelsCommand","RoomPointsCommand","BadgeCommand","TakeBadgeCommand","MassBadgeCommand","RoomBadgeCommand"]
var owner_ref: WeakRef
var owner:
	get:return owner_ref.get_ref()
func _init(parent):owner_ref=weakref(parent)
static func scope(kind: String) -> String:return "mass" if kind.begins_with("Mass") else ("room" if kind.begins_with("Room") else "single")
static func currency(kind: String) -> String:return "credits" if kind.contains("Credits") else ("pixels" if kind.contains("Pixel") else "points")
func config() -> Dictionary:
	var rows: Dictionary=await owner.database.query("SELECT `key`,`value` FROM emulator_settings WHERE `key` IN('seasonal.primary.type','seasonal.types')")
	if rows.has("error"):return {"error":"database_unavailable"}
	var result: Dictionary={"primary":5,"types":[]}
	for row in rows.rows:
		if str(row.key)=="seasonal.primary.type":result.primary=int(row.value)
		else:result.types=Array(str(row.value).split(";",false))
	return result
func plan(kind: String,args: PackedStringArray) -> Dictionary:
	var family:=currency(kind);var single:=scope(kind)=="single";var badge:=kind.contains("Badge")
	if badge:
		if args.size()!=(3 if single else 2):return {"invalid":true}
		return {"badge":args[2] if single else args[1],"scope":scope(kind),"single":single,"remove":kind=="TakeBadgeCommand"}
	if single and (args.size()<3 or kind!="PointsCommand" and args.size()!=3):return {"invalid":true}
	if not single and (args.size()<2 or args.size()>3 or family!="points" and args.size()!=2):return {"invalid":true}
	var amount: Variant=Numeric.integer(args[2] if single else args[1])
	if amount==null:return {"invalid":true}
	var type: int=-1 if family=="credits" else 0
	if family=="points":
		var settings: Dictionary=await config()
		if settings.has("error"):return settings
		type=int(settings.primary)
		if args.size()==(4 if single else 3):
			var number: Variant=Numeric.integer(args[3] if single else args[2])
			if number==null:return {"invalid":true}
			type=int(number)
		if not single and not settings.types.has(str(type)):return {"invalid":true}
	return {"amount":int(amount),"type":type,"family":family,"scope":scope(kind),"single":single}
func targets(f: Dictionary,kind: String,args: PackedStringArray,operation: Dictionary) -> Dictionary:
	if operation.single:
		var person: Dictionary=await owner.commands.find_user(args[1])
		if person.has("error"):return {"invalid":true}
		if kind in ["PixelCommand","PointsCommand"] and owner.social.peer(int(person.id))<=0:return {"invalid":true}
		return {"ids":[int(person.id)]}
	var ids: Array=[]
	var collection: Array=owner.social.sessions.keys() if str(operation.scope)=="mass" else f.room.actors.keys()
	for id in collection:
		if int(id)>0 and owner.social.peer(int(id))>0:ids.append(int(id))
	ids.sort();return {"ids":ids}
func execute(f: Dictionary,kind: String,args: PackedStringArray,key: String) -> Dictionary:
	if owner.rewards==null:return {"error":"core_reward_authority_required"}
	var operation: Dictionary=await plan(kind,args)
	if operation.has("error"):return operation
	if operation.get("invalid",false):return await owner.unchanged(f,"commands.error.cmd_credits.invalid_amount","Indica un usuario y un valor válidos.")
	var selected: Dictionary=await targets(f,kind,args,operation)
	if selected.get("invalid",false):return await owner.unchanged(f,"commands.error.cmd_credits.user_not_found","No se encontró ese usuario.",{"user":args[1] if args.size()>1 else ""})
	var begun: Dictionary=await owner.begin(f,kind,args,key,selected.ids)
	if begun.has("error"):return begun
	if begun.has("receipt"):
		for change in begun.receipt.get("changes",[]):
			if not change.has("badge"):await owner.publish_wallet(int(change.userId))
		return begun.receipt
	var changes: Array=[]
	for uid in selected.ids:
		if operation.has("badge"):
			var code:=str(operation.badge)
			if code.is_empty() or code.length()>32 or code.to_utf8_buffer().has(0):return await owner.abort("invalid_reward_badge")
			if operation.remove:
				var removed: Dictionary=await owner.database.query("DELETE FROM users_badges WHERE user_id=%d AND LOWER(badge_code)=%s" % [int(uid),Mysql.sql_text(code.to_lower())])
				if removed.has("error"):return await owner.abort()
				if int(removed.get("affected",0))>0:changes.append({"userId":int(uid),"badge":code,"removed":true})
			else:
				var granted: Dictionary=await owner.rewards.badge(int(uid),code)
				if granted.has("error"):return await owner.abort(str(granted.error))
				if granted.get("granted",false):changes.append({"userId":int(uid),"badge":code,"removed":false})
		else:
			if int(operation.amount)==0:continue
			var granted: Dictionary=await owner.rewards.credits(int(uid),int(operation.amount)) if str(operation.family)=="credits" else await owner.rewards.points(int(uid),int(operation.type),int(operation.amount))
			if granted.has("error"):return await owner.abort(str(granted.error))
			changes.append({"userId":int(uid),"amount":int(operation.amount),"type":int(operation.type),"family":str(operation.family)})
	var result: Dictionary=await owner.commit(f,kind,args,key,{"changes":changes,"count":changes.size()})
	if result.has("error"):return result
	for change in changes:
		var recipient: int=owner.social.peer(int(change.userId))
		if change.has("badge"):
			if recipient>0:owner.commands.event.emit([recipient],"commands.badge",change.duplicate(true))
			var member: Dictionary=owner.rooms.runtime.membership.get(int(change.userId),{}).duplicate(true)
			if change.removed and not member.is_empty() and owner.progression!=null:
				var worn: Dictionary=await owner.progression.worn(int(change.userId))
				if not worn.has("error") and owner.rooms.runtime.membership.get(int(change.userId),{})==member:owner.rooms.runtime.emit_room(int(member.room),"profile.badges",{"userId":int(change.userId),"badges":worn.badges})
		else:
			await owner.publish_wallet(int(change.userId))
			if recipient>0:
				var message: String=await owner.text("commands.generic.cmd_"+("duckets" if str(change.family)=="pixels" else str(change.family))+".received","Has recibido %amount%.",{"amount":int(change.amount),"type":await owner.text("seasonal.name."+str(int(change.type)),str(int(change.type)))})
				owner.commands.notice(recipient,message)
	return result
