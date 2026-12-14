extends "res://pet_births.gd"
const Package = preload("res://pet_package_rules.gd")
const Receipts = preload("res://native_receipts.gd")
const BIRTH := "pet_package.open"
var enabled := false
func available(room: Dictionary) -> bool: return enabled and companions.transfers.available(room)
func availability_error() -> String: return "pet_package_authority_pending"
func accepts(item: Dictionary) -> bool: return Package.SPECIES.has(str(item.get("item_name","")).to_lower())
func configure_birth() -> Dictionary: return await companions.simulation.configure()
func identity(params: Dictionary) -> Dictionary:
	return {"itemId":int(params.itemId),"name":str(params.name)}
func recover(uid: int, params: Dictionary) -> Dictionary:
	if not enabled:return {"error":availability_error()}
	if not authority.valid_id(params.get("itemId")) or not Receipts.valid(params.get("request")):return {"error":"invalid_pet_package_request"}
	if not Package.valid_name(params.get("name")):return {"error":"invalid_pet_package_name","code":3}
	var found: Dictionary = await Receipts.new(database).lookup(uid,str(params.request),BIRTH,identity(params))
	if found.has("error"):return found
	return found.receipt if found.has("receipt") else {"backend":"godot","consumed":false}
func execute_birth(uid: int, peer: int, params: Dictionary) -> Dictionary:
	if params.has("request"):
		var found := await recover(uid,params)
		if found.has("error") or found.get("consumed",false):return found
	return await super.execute_birth(uid,peer,params)
func save_birth(uid: int, params: Dictionary, result: Dictionary) -> Dictionary:
	if not params.has("request"):return {}
	return await Receipts.new(database).save(uid,str(params.request),BIRTH,identity(params),result)
func prompt(uid: int, peer: int, params: Dictionary) -> Dictionary:
	var member: Dictionary = authority.runtime.membership.get(uid,{})
	if int(member.get("peer",-1)) != peer: return {"error":"room_session_required"}
	var room: Dictionary = authority.runtime.rooms.get(int(member.room),{})
	if not available(room): return {"error":availability_error()}
	var item: Dictionary = authority.cached_item(room,int(params.itemId))
	# The original toggle whitelist is case sensitive; naming uses equalsIgnoreCase.
	if not Package.SPECIES.has(str(item.get("item_name",""))): return {"error":"pet_package_required"}
	var count := 0
	for actor in room.inhabitants.values():
		if int(actor.get("unit_type",0)) == 2: count += 1
	if count >= 10: return {"error":"pet_room_full"}
	return {"backend":"godot","package":true,"itemId":int(item.id),"species":int(Package.SPECIES[str(item.item_name)]),"canName":int(item.user_id) == uid}
func newborn(uid: int, item: Dictionary, _cached: Dictionary, params: Dictionary) -> Dictionary:
	if int(item.user_id) != uid: return {"error":"pet_package_owner_required"}
	if not Package.valid_name(params.get("name")): return {"error":"invalid_pet_package_name","code":3}
	var species := int(Package.SPECIES[str(item.item_name).to_lower()])
	if not companions.simulation.definitions.has(species): return {"error":"pet_lifecycle_authority_pending"}
	var breeds := 0
	if species not in [26,27]:
		var selected: Dictionary = await database.query("SELECT COUNT(*) AS n FROM pet_breeds WHERE race=%d" % species)
		if selected.has("error"): return {"error":"database_unavailable"}
		breeds = int(selected.rows[0].n)
		if breeds == 0: return {"error":"pet_package_breeds_missing"}
	return Package.newborn(uid,int(companions.simulation.clock_seconds.call()),str(item.item_name),str(params.name),breeds,choose)
