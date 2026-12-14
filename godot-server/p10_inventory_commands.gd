extends RefCounted
## Bulk core inventory operations use one account/room transaction. Original
## ownership is preserved when returning furniture; no privileged confiscation.
const Mysql=preload("res://mysql.gd")
const Inventory=preload("res://room_inventory.gd")
const Furniture=preload("res://room_furniture.gd")
const Mutation=preload("res://p05_room_mutation.gd")
const Currency=preload("res://currency_exchange.gd")
const Numeric=preload("res://clothing_validation.gd")
const KINDS=["PickallCommand","EjectAllCommand","EmptyInventoryCommand","EmptyBotsInventoryCommand","EmptyPetsInventoryCommand","RedeemCommand"]
var owner_ref: WeakRef
var owner:
	get:return owner_ref.get_ref()
func _init(parent):owner_ref=weakref(parent)
static func bulk_currency(name: String) -> Dictionary:
	# RedeemCommand differs from RedeemItemEvent: a malformed CF/PF is
	# deliberately consumed with value0, signed/zero values are permitted.
	# Broken DF/diamond parsing threw before the original deletion loop; native
	# returns an explicit error before modifying any owned item instead.
	var parts:=name.split("_",true);var currency: int=-1;var index:=1;var credit_family:=false
	if (name.begins_with("CF_") or name.begins_with("CFC_")) and not name.contains("_diamond_"):credit_family=true
	elif name.begins_with("PF_"):currency=0
	elif name.begins_with("DF_"):
		if parts.size()<3:return {"error":"invalid_currency_furniture"}
		var type: Variant=Numeric.integer(parts[1])
		if type==null:return {"error":"invalid_currency_furniture"}
		currency=int(type);index=2
	elif name.begins_with("CF_diamond_"):currency=5;index=2
	elif name.begins_with("CFC_") and name.contains("_diamond_"):return {"recognized":true,"currencyId":0,"amount":0,"credits":false,"zeroOnly":true}
	else:return {"recognized":false}
	var amount: Variant=Numeric.integer(parts[index]) if parts.size()>index else null
	if amount==null:
		if index==2:return {"error":"invalid_currency_furniture"}
		amount=0
	return {"recognized":true,"currencyId":currency,"amount":int(amount),"credits":credit_family}
func active_trade(uid: int) -> bool:
	if owner.trading==null:return false
	for state in owner.trading.active.values():
		if not owner.trading.live(state):continue
		for member in state.members:
			if int(member.id)==uid:return true
	return false
func role(f: Dictionary) -> Dictionary:
	var extra: String="p.acc_empty_others" if owner.commands.permission_columns.has("acc_empty_others") else "'0'"
	var rows: Dictionary=await owner.database.query("SELECT r.owner_id,r.guild_id,r.users,p.acc_anyroomowner,%s AS empty_others,EXISTS(SELECT 1 FROM room_rights x WHERE x.room_id=r.id AND x.user_id=u.id) AS room_rights FROM users u JOIN permissions p ON p.id=u.rank JOIN rooms r ON r.id=%d WHERE u.id=%d" % [extra,int(f.roomId),int(f.uid)])
	if rows.has("error"):return {"error":"database_unavailable"}
	if rows.rows.is_empty():return {"error":"room_not_found"}
	var result: Dictionary=rows.rows[0];result.is_owner=int(result.owner_id)==int(f.uid) or str(result.acc_anyroomowner)=="1";result.guild_admin=false
	if int(result.guild_id)>0 and owner.rooms.groups!=null and owner.rooms.groups.enabled:
		var rights: Dictionary=await owner.rooms.groups.rights(int(result.guild_id),int(f.uid))
		if rights.has("error"):return rights
		result.guild_admin=preload("res://group_rules.gd").admin(int(rights.get("rank",-1)))
	result.has_rights=bool(result.is_owner) or int(result.room_rights)>0 or bool(result.guild_admin)
	if int(result.guild_id)>0 and owner.rooms.groups!=null and owner.rooms.groups.enabled:
		var shared: Dictionary=await owner.rooms.groups.rights(int(result.guild_id),int(f.uid))
		if shared.has("error"):return shared
		result.has_rights=result.has_rights or bool(shared.get("allowed",false))
	return result
func target(f: Dictionary,kind: String,args: PackedStringArray) -> Dictionary:
	var uid:=int(f.uid)
	if kind.begins_with("Empty"):
		var yes: String=await owner.text("generic.yes","yes")
		var confirm:=args.size()>=2 and args[1].nocasecmp_to(yes)==0
		var verify: bool=args.size()==1 or args.size()>=2 and args[1]!=yes and (kind!="EmptyInventoryCommand" or args.size()==2)
		if verify or not confirm:return await owner.unchanged(f,"commands.succes.cmd_empty.verify","Escribe el comando con %generic.yes% para confirmar.",{"generic.yes":yes})
		if args.size()==3:
			var permissions: Dictionary=await role(f)
			if permissions.has("error"):return permissions
			if str(permissions.empty_others)=="1":
				var user: Dictionary=await owner.commands.find_user(args[2])
				if user.has("error") or owner.social.peer(int(user.id))<=0:return await owner.unchanged(f)
				uid=int(user.id)
	return {"uid":uid}
func execute(f: Dictionary,kind: String,args: PackedStringArray,key: String,plugin: Dictionary = {}) -> Dictionary:
	if kind=="RedeemCommand" and active_trade(int(f.uid)):return {"handled":false,"success":false,"unchanged":true}
	var selected: Dictionary=await target(f,kind,args)
	if selected.has("error") or selected.has("unchanged"):return selected
	if f.room.get("mutating",false):return {"error":"furniture_busy"}
	f.room.mutating=true
	var result: Dictionary=await transact(f,kind,args,key,int(selected.uid),plugin)
	f.room.mutating=false;return result
func transact(f: Dictionary,kind: String,args: PackedStringArray,key: String,target_uid: int,plugin: Dictionary) -> Dictionary:
	var returning:=kind in ["PickallCommand","EjectAllCommand"]
	var predicates: String="i.room_id=%d" % int(f.roomId) if returning else "i.user_id=%d AND i.room_id=0" % target_uid
	var owners: Array=[target_uid]
	if returning:
		var people: Dictionary=await owner.database.query("SELECT DISTINCT user_id FROM items WHERE room_id=%d AND user_id>0 ORDER BY user_id" % int(f.roomId))
		if people.has("error"):return {"error":"database_unavailable"}
		for person in people.rows:
			if not owners.has(int(person.user_id)):owners.append(int(person.user_id))
	var begun: Dictionary
	if plugin.is_empty():begun=await owner.begin(f,kind,args,key,owners)
	else:begun=await owner.commands.plugins.transactions.begin(f,plugin,args,key,owners)
	if begun.has("error"):return begun
	if begun.has("receipt"):return begun.receipt
	if kind=="RedeemCommand" and active_trade(int(f.uid)):await owner.database.rollback();return {"handled":false,"success":false,"unchanged":true}
	var permissions: Dictionary=await role(f)
	if permissions.has("error"):return await owner.abort(str(permissions.error))
	if returning and int(permissions.users)>0:return await owner.abort("room_owned_by_legacy_service")
	if kind=="EjectAllCommand" and not permissions.is_owner and not permissions.guild_admin:await owner.database.rollback();return {"handled":true,"success":false,"unchanged":true}
	if args.size()==3 and target_uid!=int(f.uid) and str(permissions.empty_others)!="1":return await owner.abort("command_permission_denied")
	if kind=="EmptyBotsInventoryCommand" or kind=="EmptyPetsInventoryCommand":return await empty_companions(f,kind,args,key,target_uid)
	var query: Dictionary=await owner.database.query("SELECT %s,EXISTS(SELECT 1 FROM world_native_trade_items t WHERE t.item_id=i.id) AS trade_reserved FROM items i JOIN items_base b ON b.id=i.item_id WHERE %s ORDER BY i.id FOR UPDATE OF i" % [Inventory.COLUMNS,predicates])
	if query.has("error"):return await owner.abort()
	var removed: Array=[];var retained: Array=[];var credits:=0;var points: Dictionary={}
	for raw in query.rows:
		var item: Dictionary=Mutation.merge_runtime_flags(owner.rooms.decorate(raw,false),owner.rooms.cached_item(f.room,int(raw.id))) if returning else raw
		var selected:=true
		if returning:
			if kind=="EjectAllCommand":selected=int(item.user_id)!=int(f.uid) and not str(item.interaction_type).begins_with("postit")
			elif permissions.is_owner:selected=not str(item.interaction_type).begins_with("postit")
			else:selected=int(item.user_id)==int(f.uid)
		elif kind=="RedeemCommand":
			var value: Dictionary=bulk_currency(str(item.item_name))
			if value.has("error"):return await owner.abort(str(value.error))
			selected=bool(value.get("recognized",false))
			if selected:
				if value.credits:credits+=int(value.amount)
				elif not value.get("zeroOnly",false):points[int(value.currencyId)]=int(points.get(int(value.currencyId),0))+int(value.amount)
		if not selected:retained.append(item);continue
		if int(item.trade_reserved)!=0:return await owner.abort("furniture_reserved_for_trade")
		if returning and int(item.user_id)>0 and not owners.has(int(item.user_id)):return await owner.abort("command_inventory_changed")
		removed.append(item)
	var projection: Dictionary={}
	if returning:
		var visible: Array=[]
		for item in retained:
			if preload("res://furniture_resource_policy.gd").available(item):visible.append(item)
		# Preserved PostIt wall notes are intentionally not consumed by owner
		# pickall/ejectall. They have no floor collision cells; rebuilding floor
		# geometry must not demand an unrelated wall-note interaction adapter.
		var floors: Array=visible.filter(func(item):return str(item.type)=="s")
		var geometry=f.room.geometry.clone_layout();var built: Dictionary=Furniture.rebuild(geometry,floors)
		if built.has("error"):return await owner.abort(str(built.error))
		projection={"geometry":geometry,"surfaces":built.surfaces,"items":visible.map(func(item):return Inventory.view(item)),"former":removed}
	if kind=="RedeemCommand":
		if owner.rewards==null:return await owner.abort("core_reward_authority_required")
		if credits!=0:
			var grant: Dictionary=await owner.rewards.credits(target_uid,credits)
			if grant.has("error"):return await owner.abort(str(grant.error))
		for type in points:
			var grant: Dictionary=await owner.rewards.points(target_uid,int(type),int(points[type]))
			if grant.has("error"):return await owner.abort(str(grant.error))
	for item in removed:
		var sql: String
		if returning:
			var state: String="0" if str(item.interaction_type) in ["dice","water_item"] or owner.rooms.transports.accepts(str(item.interaction_type)) or Furniture.pressure(item) else str(item.extra_data)
			var wired: String=",wired_data=''" if owner.rooms.wired!=null and owner.rooms.wired.enabled and owner.rooms.wired.codec.definitions.has(str(item.interaction_type)) else ""
			sql="UPDATE items SET room_id=0,extra_data=%s%s WHERE id=%d AND room_id=%d AND user_id=%d" % [Mysql.sql_text(state),wired,int(item.id),int(f.roomId),int(item.user_id)]
		else:sql="DELETE FROM items WHERE id=%d AND user_id=%d AND room_id=0" % [int(item.id),target_uid]
		if (await owner.database.query(sql)).has("error"):return await owner.abort()
	var ids: Array=removed.map(func(item):return int(item.id))
	var summary := {"count":ids.size(),"items":ids,"targetId":target_uid,"credits":credits,"currencies":points,"returned":returning}
	var result: Dictionary
	if plugin.is_empty():result=await owner.commit(f,kind,args,key,summary)
	else:result=await owner.commands.plugins.transactions.commit(f,plugin,begun,key,target_uid,summary)
	if result.has("error"):return result
	if returning:
		f.room.payload.furniture=projection.items;f.room.geometry=projection.geometry;f.room.surfaces=projection.surfaces
		var affected: Array=[]
		for item in removed:
			var empty: Dictionary=item.duplicate(true);empty.room_id=0
			owner.rooms.walk_effects.item_changed(f.room,item,empty)
			if owner.rooms.wired!=null and owner.rooms.wired.enabled:owner.rooms.wired.runtime_host.transfer(int(f.roomId),"rooms.pickup",empty)
			owner.rooms.runtime.emit_room(int(f.roomId),"rooms.item",{"itemId":int(item.id),"ownerId":int(item.user_id),"removed":true})
			for at in Furniture.cells(item,Vector2i(int(item.x),int(item.y)),int(item.rot)):
				if not affected.has(at):affected.append(at)
		owner.rooms.runtime.index_pressure(f.room);owner.rooms.runtime.refresh_occupancy(f.room);owner.rooms.runtime.refresh_pressure(f.room,Time.get_ticks_msec()/1000.0,true);owner.rooms.inventory.refresh_actors(f.room,affected)
	else:
		var peer: int=owner.social.peer(target_uid)
		if peer>0:owner.commands.event.emit([peer],"inventory.removed",{"userId":target_uid,"itemIds":ids})
	for uid in owners:
		if owner.social.peer(int(uid))>0:owner.commands.event.emit([owner.social.peer(int(uid))],"inventory.refresh",{"userId":int(uid)})
	if kind=="RedeemCommand":await owner.publish_wallet(target_uid)
	if not plugin.is_empty():await report_plugin_redemption(f,credits,points)
	return result
func report_plugin_redemption(f: Dictionary,credits: int,points: Dictionary) -> void:
	var message: String=await owner.text("generic.redeemed","Canjeado: ")
	message+="%s: %d" % [await owner.text("generic.credits","Créditos"),credits]
	for type in points:
		var amount := int(points[type])
		if int(type)==0 and amount<=0:continue
		var label: String=await owner.text("generic.pixels","Duckets") if int(type)==0 else await owner.text("seasonal.name.%d" % int(type),str(type))
		message+=", %s: %d" % [label,amount]
	if owner.current(f):owner.commands.bank.whisper(int(f.uid),int(f.peer),int(f.roomId),message,34)
func empty_companions(f: Dictionary,kind: String,args: PackedStringArray,key: String,target_uid: int) -> Dictionary:
	var pets:=kind=="EmptyPetsInventoryCommand";var table: String="users_pets" if pets else "bots"
	var rows: Dictionary=await owner.database.query("SELECT id FROM %s WHERE user_id=%d AND room_id=0 ORDER BY id FOR UPDATE" % [table,target_uid])
	if rows.has("error"):return await owner.abort()
	var ids: Array=rows.rows.map(func(row):return int(row.id))
	# Virtual mounted/RPG creatures are a plugin inventory, not disposable core
	# PetManager identities. Never leave its SQL/controller links dangling.
	if pets:
		for room in owner.rooms.runtime.rooms.values():
			for actor in room.inhabitants.values():
				if ids.has(int(actor.get("view",{}).get("entityId",0))) and (actor.get("pokemon_managed",false) or actor.get("mount_managed",false)):return await owner.abort("core_pet_plugin_cleanup_required")
	if (await owner.database.query("DELETE FROM %s WHERE user_id=%d AND room_id=0" % [table,target_uid])).has("error"):return await owner.abort()
	var result: Dictionary=await owner.commit(f,kind,args,key,{"count":ids.size(),"items":ids,"targetId":target_uid,"companion":"pet" if pets else "bot"})
	if result.has("error"):return result
	var peer: int=owner.social.peer(target_uid)
	if peer>0:owner.commands.event.emit([peer],"commands.companions.refresh",{"userId":target_uid,"kind":"pet" if pets else "bot"})
	return result
