extends RefCounted
## TransformCommand / PetDanceWired presentation only. Caller owns authorization
## and transactional staging; apply is called only after its confirmed commit.
const Mysql=preload("res://mysql.gd")
var database;var rooms
func _init(connection,authority):database=connection;rooms=authority
func definitions() -> Dictionary:
	var rows: Dictionary=await database.query("SELECT pet_type,pet_name FROM pet_actions ORDER BY pet_type")
	return {"error":"database_unavailable"} if rows.has("error") else {"definitions":rows.rows}
func resolve(name: String,race: int=0,color: String="FFFFFF") -> Dictionary:
	var rows: Dictionary=await database.query("SELECT pet_type,pet_name FROM pet_actions WHERE LOWER(pet_name)=%s ORDER BY pet_type LIMIT 1" % Mysql.sql_text(name.to_lower()))
	if rows.has("error"):return {"error":"database_unavailable"}
	if rows.rows.is_empty():return {"missing":true}
	var species:=int(rows.rows[0].pet_type)
	return {"appearance":{"species":species,"palette":race,"color":color,"figure":"%d %d %s 2 2 -1 0 3 -1 0" % [species,race,color]}}
static func stage(actor: Dictionary,appearance: Dictionary) -> Dictionary:
	return {"id":int(actor.id),"index":int(actor.id),"name":str(actor.name),"gender":str(actor.get("gender","M")),"motto":"","type":2,"species":int(appearance.species),"palette":int(appearance.palette),"color":str(appearance.color),"figure":str(appearance.figure),"humanFigure":str(actor.figure),"transformedAvatar":true,"invisible":bool(actor.get("core_invisible",false)),"owner_id":int(actor.id),"owner_name":str(actor.name),"x":actor.at.x,"y":actor.at.y,"z":float(actor.z),"direction":int(actor.direction),"posture":str(actor.get("posture","stand"))}
static func presentation(actor: Dictionary) -> Dictionary:
	return stage(actor,actor.pet_appearance) if actor.get("pet_appearance") is Dictionary else {}
func apply(room: Dictionary,actor: Dictionary,appearance: Dictionary) -> Dictionary:
	actor.pet_appearance=appearance.duplicate(true)
	var unit:=stage(actor,appearance)
	rooms.runtime.emit_room(int(room.id),"rooms.actor_appearance",{"userId":int(actor.id),"unit":unit})
	return unit
