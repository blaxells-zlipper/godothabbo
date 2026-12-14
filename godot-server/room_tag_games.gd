extends RefCounted
## Shared installed TagGame behavior for rink, bunny run and skating floors.
const Pieces = preload("res://room_game_pieces.gd")
var host_ref: WeakRef
var host:
	get:return host_ref.get_ref()
func _init(games):host_ref = weakref(games)

func entries(room: Dictionary,name: String) -> Dictionary:
	var all: Dictionary = room.get_or_add("tag_bearers",{})
	return all.get_or_add(name,{})

func field_for(name: String) -> Dictionary:
	for field in Pieces.Fields.values():
		if field.game==name:return field
	return {}

func allowed(actor: Dictionary,kind: String) -> bool:
	if not Pieces.Fields.has(kind):return true
	var current := str(actor.get("native_game_player",{}).get("game",""))
	return int(actor.get("unit_type",1))==1 and (current.is_empty() or current==str(Pieces.Fields[kind].game))

func step(room: Dictionary,actor: Dictionary) -> void:
	var field_item: Dictionary = host.at_kind(room,actor.at,Pieces.Fields.keys())
	var current := str(actor.get("native_game_player",{}).get("game",""))
	var field := field_for(current)
	if actor.has("tag_surface") and (field_item.is_empty() or int(field_item.id)!=int(actor.tag_surface.id)):leave_surface(room,actor)
	if field_item.is_empty():
		if not field.is_empty():leave_game(room,actor)
		return
	if not allowed(actor,Pieces.kind(field_item)):return
	field = Pieces.Fields[Pieces.kind(field_item)]
	if current.is_empty():
		host.join(room,actor,str(field.game),"RED")
		join(room,actor,field)
	elif entries(room,str(field.game)).is_empty():
		entries(room,str(field.game))[int(actor.id)] = 0
		host.effect(room,actor,Pieces.effect(field,actor,true))
	if not actor.has("tag_surface"):actor.tag_surface = {"id":int(field_item.id),"start":int(host.clock.call()),"award":str(field.walked)}

func join(room: Dictionary,actor: Dictionary,field: Dictionary) -> void:
	var holders := entries(room,str(field.game));var pole_id := -1
	if str(field.pole).is_empty():
		if holders.is_empty():pole_id = 0
	else:
		for pole in host.pieces(room,str(field.pole)):
			if holders.values().has(int(pole.id)):continue
			pole_id = int(pole.id);break
	if pole_id>=0:holders[int(actor.id)] = pole_id
	host.effect(room,actor,Pieces.effect(field,actor,pole_id>=0))

func look(room: Dictionary,actor: Dictionary,target: Dictionary) -> bool:
	if actor.is_empty() or target.is_empty() or int(actor.id)==int(target.id):return false
	var delta: Vector2i = actor.at-target.at
	if maxi(absi(delta.x),absi(delta.y))>1:return false
	var game := str(actor.get("native_game_player",{}).get("game",""));var field := field_for(game)
	if field.is_empty() or str(target.get("native_game_player",{}).get("game",""))!=game:return false
	var holders := entries(room,game)
	if not holders.has(int(actor.id)) or holders.has(int(target.id)):return false
	var pole := int(holders[int(actor.id)])
	holders.erase(int(actor.id));holders[int(target.id)] = pole
	host.effect(room,actor,Pieces.effect(field,actor,false))
	host.effect(room,target,Pieces.effect(field,target,true))
	if pole>0:host.blink(room,pole)
	return true

func leave_surface(room: Dictionary,actor: Dictionary) -> void:
	var old: Dictionary = actor.get("tag_surface",{});actor.erase("tag_surface")
	if old.is_empty() or str(old.award).is_empty():return
	var amount := 1 if str(old.award)=="SkateBoardSlide" else floori(float(maxi(0,int(host.clock.call())-int(old.start)))/60.0)
	if amount>0:host.award(room,int(actor.id),str(old.award),amount)

func leave_game(room: Dictionary,actor: Dictionary) -> void:
	var field := field_for(str(actor.get("native_game_player",{}).get("game","")))
	if field.is_empty():return
	entries(room,str(field.game)).erase(int(actor.id))
	host.leave(room,actor)

func departed(room: Dictionary,actor: Dictionary) -> void:
	leave_surface(room,actor)
	leave_game(room,actor)
