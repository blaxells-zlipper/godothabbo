extends RefCounted
## Authenticated companion inventory and room-inspection authority. The original
## general companion guard remains; isolated opt-in transfers are tested while
## full AI, care, commands and bot authority migrate.
const Rules = preload("res://pet_rules.gd")
const Figure = preload("res://pet_figure.gd")
const PlantRules = preload("res://monsterplant_rules.gd")
var plant_rules := PlantRules.new()
const Inhabitants = preload("res://room_actor_identity.gd")
const Transfers = preload("res://pet_transfers.gd")
const Care = preload("res://pet_care.gd")
const Simulation = preload("res://pet_simulation.gd")
var authority
var database
var transfers
var care
var simulation
var commands
var bots
var plants
var births
var plant_items
var breeding
var compost
var horse_items
var packages
var riding
var now_seconds: Callable = func():return int(Time.get_unix_time_from_system())
func _init(rooms):
	authority = rooms; database = rooms.database; transfers = Transfers.new(rooms); care = Care.new(self); simulation = Simulation.new(self)
	commands = preload("res://pet_commands.gd").new(self)
	bots = preload("res://room_bots.gd").new(self)
	plants = preload("res://room_plants.gd").new(self)
	births = preload("res://pet_births.gd").new(self)
	plant_items = preload("res://plant_items.gd").new(self)
	breeding = preload("res://plant_breeding.gd").new(self)
	compost = preload("res://plant_compost.gd").new(self)
	horse_items = preload("res://horse_items.gd").new(self)
	packages = preload("res://pet_packages.gd").new(self)
	riding = preload("res://pet_riding.gd").new(self)
func mounted(uid: int, id: int) -> Dictionary:
	for room in authority.runtime.rooms.values():
		var actor: Dictionary = room.inhabitants.get(Inhabitants.key(id,true),{})
		if not actor.is_empty() and actor.get("mount_managed",false) and int(actor.view.get("owner_id",0)) == uid: return actor.view
	return {}
func inventory(uid: int, params: Dictionary, pets: bool) -> Dictionary:
	var after: Variant = params.get("after",0)
	if not authority.catalog.integer(after) or int(after) < 0: return {"error":"invalid_inventory_cursor"}
	var account: Dictionary = await authority.catalog.account(uid)
	if account.has("error"): return account
	var selected: Dictionary = await database.query(("SELECT p.*,EXISTS(SELECT 1 FROM world_pokemon_spawns s WHERE s.pet_id=p.id) AS pokemon_managed FROM users_pets p WHERE p.user_id=%d AND p.room_id=0 AND p.id>%d ORDER BY p.id LIMIT 101" if pets else "SELECT * FROM bots WHERE user_id=%d AND room_id=0 AND id>%d ORDER BY id LIMIT 101") % [uid,int(after)])
	if selected.has("error"): return {"error":"database_unavailable"}
	var more: bool = selected.rows.size() > 100
	if more: selected.rows.resize(100)
	var items: Array = []
	var member: Dictionary = authority.runtime.membership.get(uid,{})
	var can_place: bool = transfers.available(authority.runtime.rooms.get(int(member.get("room",0)),{}))
	for row in selected.rows:
		var view := {"id":int(row.id),"name":str(row.name),"owner_id":uid,"owner_name":str(account.username),"placeable":false}
		if pets:
			var mount := mounted(uid,int(row.id))
			view.merge({"species":int(row.type),"palette":int(row.race),"color":str(row.color),"level":Rules.level(int(row.experience)),"figure":Figure.build(row,str(row.get("saddle","0")) == "1"),"mounted":not mount.is_empty()},true)
			view.placeable = can_place and int(row.get("pokemon_managed",0)) == 0 and (int(row.type) != 16 or plants.available(authority.runtime.rooms.get(int(member.get("room",0)),{}))) and mount.is_empty()
			view.pokemon_managed = int(row.get("pokemon_managed",0)) != 0
			if int(row.type) == 16:
				view.name = plant_rules.name(row); view.level = 0; view.growth_stage = 0
		else:
			var bot_view: Dictionary = bots.inventory_view(row,bots.available(authority.runtime.rooms.get(int(authority.runtime.membership.get(uid,{}).get("room",0)),{})))
			bot_view.owner_name = str(account.username); view.merge(bot_view,true)
		items.append(view)
	return {"backend":"godot","items":items,"more":more,"next":int(items[-1].id) if more else 0}
func current(uid: int, peer: int, membership: Dictionary) -> bool:
	return membership.has("room") and authority.runtime.membership.get(uid,{}) == membership and int(membership.get("peer",-1)) == peer
func inspect(uid: int, peer: int, method: String, params: Dictionary) -> Dictionary:
	if not authority.valid_id(params.get("petId")): return {"error":"invalid_pet"}
	var member: Dictionary = authority.runtime.membership.get(uid,{}).duplicate()
	if not current(uid,peer,member): return {"error":"room_session_required"}
	var room: Dictionary = authority.runtime.rooms.get(int(member.room),{})
	if room.is_empty(): return {"error":"room_session_required"}
	var id := int(params.petId); var actor: Dictionary = room.inhabitants.get(Inhabitants.key(id,true),{})
	if actor.is_empty() or int(actor.get("unit_type",0)) != 2 or int(actor.get("view",{}).get("entityId",0)) != id: return {"error":"pet_not_in_room"}
	var account: Dictionary = await authority.catalog.account(uid)
	if account.has("error"): return account
	var result: Dictionary = await database.query("SELECT p.*,COALESCE(u.username,'') AS owner_name FROM users_pets p LEFT JOIN users u ON u.id=p.user_id WHERE p.id=%d LIMIT 1" % id)
	if result.has("error"): return {"error":"database_unavailable"}
	if result.rows.is_empty(): return {"error":"pet_not_found"}
	var row: Dictionary = result.rows[0]
	row = simulation.overlay(row,actor)
	var virtual_mount: bool = actor.get("mount_managed",false) and int(row.type) == 15 and int(actor.view.get("owner_id",0)) == int(row.user_id)
	var virtual_pokemon: bool = actor.get("pokemon_managed",false) and int(row.room_id) == 0 and int(actor.view.get("owner_id",0)) == int(row.user_id) and int(actor.view.get("species",-1)) == int(row.type)
	if int(row.room_id) != int(member.room) and not virtual_mount and not virtual_pokemon: return {"error":"pet_not_in_room"}
	if method == "rooms.pets.training":
		var commands: Dictionary = await database.query("SELECT d.* FROM pet_commands c JOIN pet_commands_data d ON d.command_id=c.command_id WHERE c.pet_id=%d ORDER BY d.command_id" % int(row.type))
		if commands.has("error"): return {"error":"database_unavailable"}
		if not current(uid,peer,member) or not is_same(authority.runtime.rooms.get(int(member.room)),room) or not is_same(room.inhabitants.get(Inhabitants.key(id,true)),actor): return {"error":"room_session_required"}
		var panel := Rules.training(row,commands.rows,int(actor.get("pet_level",0))); panel.backend = "godot"
		panel.can_command = simulation.active(room,actor)
		panel.supported_commands = panel.all.filter(func(id):return preload("res://pet_command_rules.gd").supported(int(id)))
		return panel
	if not current(uid,peer,member) or not is_same(authority.runtime.rooms.get(int(member.room)),room) or not is_same(room.inhabitants.get(Inhabitants.key(id,true)),actor): return {"error":"room_session_required"}
	var view: Dictionary = actor.get("view",{})
	var plant: bool = int(row.type) == 16 and plants.available(room) and actor.get("plant_managed",false)
	var info: Dictionary = plant_rules.info(row,uid,int(now_seconds.call()),int(actor.pet_state.growth_stage),int(actor.pet_level)) if plant else Rules.info(row,uid,int(now_seconds.call()),int(view.get("riderId",0)),bool(view.get("saddle",false)) if virtual_mount else null,int(actor.get("pet_level",0)))
	if info.has("error"): return info
	info.backend = "godot"; info.figure = str(actor.figure); info.can_respect = false; info.can_ride = false
	info.pokemon_managed = virtual_pokemon
	info.riding_supported = riding.available(room) and riding.rideable(actor)
	info.physical_saddle = bool(actor.view.get("saddle",false));info.rider_id = int(actor.view.get("riderId",0))
	info.can_ride = info.riding_supported and (info.rider_id == uid or (info.physical_saddle and info.rider_id == 0 and (int(row.user_id) == uid or str(row.get("ride","0")) == "1")))
	info.can_change_public_riding = info.riding_supported and int(row.user_id) == uid
	info.horse_item_supported = horse_items.room_available(room) and horse_items.actor_available(actor)
	info.can_remove_saddle = info.horse_item_supported and int(row.user_id) == uid and str(row.get("saddle","0")) == "1"
	info.breeding_supported = plant
	info.compost_supported = plant
	info.can_compost = plant and int(row.user_id) == uid and plant_rules.dead(row,int(now_seconds.call()))
	info.can_breed = plant and plant_rules.breedable(row,int(actor.pet_state.growth_stage),int(now_seconds.call())) and (int(row.user_id) == uid or str(row.mp_allow_breed) == "1")
	if care.available(room,actor):
		info.respect_supported = true
		var stats: Dictionary = await database.query("SELECT daily_pet_respect_points FROM users_settings WHERE user_id=%d" % uid)
		if stats.has("error") or stats.rows.is_empty(): return {"error":"database_unavailable"}
		if not current(uid,peer,member) or not is_same(authority.runtime.rooms.get(int(member.room)),room) or not is_same(room.inhabitants.get(Inhabitants.key(id,true)),actor): return {"error":"room_session_required"}
		info.respect_remaining = int(stats.rows[0].daily_pet_respect_points); info.can_respect = int(info.respect_remaining) > 0
		if plant: info.respect_unlimited = true; info.can_respect = not plant_rules.dead(row,int(now_seconds.call())) and plant_rules.may_scratch(row,int(now_seconds.call()))
	info.can_pickup = transfers.available(room) and actor.get("pet_transfer_managed",false) and (int(row.user_id) == uid or int(room.payload.get("ownerId",0)) == uid or str(account.get("acc_anyroomowner","0")) == "1")
	return info
func execute(uid: int, peer: int, method: String, params: Dictionary) -> Dictionary:
	if method == "rooms.pets.breeding_public":
		var info: Dictionary = await inspect(uid,peer,"rooms.pets.info",params)
		if info.has("error"): return info
		if not info.get("breeding_supported",false): return {"error":"pet_plant_authority_pending"}
		if int(info.owner_id) != uid: return {"error":"pet_owner_required"}
		# The installed event assigns the current value to itself; no toggle.
		return {"backend":"godot","unchanged":true,"public_breeding":bool(info.public_breeding)}
	if method == "rooms.pets.compost": return await compost.execute(uid,peer,params)
	if method == "rooms.pets.breed": return await breeding.execute(uid,peer,params)
	if method == "rooms.pets.remove_saddle":return await horse_items.remove_saddle(uid,peer,params)
	if method == "rooms.pets.package_name":return await packages.execute_birth(uid,peer,params)
	if method == "rooms.pets.package_receipt":return await packages.recover(uid,params)
	if method == "rooms.pets.ride":return riding.request(uid,peer,params)
	if method == "rooms.pets.riding_public":return await riding.toggle_public(uid,peer,params)
	if method == "rooms.pets.use_item":
		if not authority.valid_id(params.get("petId")):return {"error":"invalid_pet_item"}
		var member: Dictionary = authority.runtime.membership.get(uid,{})
		var actor: Dictionary = authority.runtime.rooms.get(int(member.get("room",0)),{}).get("inhabitants",{}).get(Inhabitants.key(int(params.get("petId",0)),true),{})
		if int(actor.get("view",{}).get("species",0)) == 15:return await horse_items.execute(uid,peer,params)
		return await plant_items.execute(uid,peer,params)
	if method.begins_with("rooms.bots.") and method != "rooms.bots.inventory": return await bots.execute(uid,peer,method,params)
	match method:
		"rooms.pets.respect": return await care.request(uid,peer,params,Time.get_ticks_msec())
		"rooms.pets.place","rooms.pets.pickup": return await transfers.execute(uid,peer,method,params)
		"rooms.pets.inventory": return await inventory(uid,params,true)
		"rooms.bots.inventory": return await inventory(uid,params,false)
		"rooms.pets.info","rooms.pets.training": return await inspect(uid,peer,method,params)
	return {"error":"companion_action_authority_pending"}
