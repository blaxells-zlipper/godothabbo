extends RefCounted
## Interactions registered by the installed room-game classes.
const Banzai := "BattleBanzaiGame"
const Freeze := "FreezeGame"
const Colours := ["RED","GREEN","BLUE","YELLOW"]
const Fields := {
	"icetag_field":{"game":"IceTagGame","pole":"icetag_pole","effects":[38,39,45,46],"placed":"TagA","walked":"TagC"},
	"bunnyrun_field":{"game":"BunnyrunGame","pole":"bunnyrun_pole","effects":[0,0,68,68],"placed":"RbTagA","walked":"RbTagC"},
	"rollerskate_field":{"game":"RollerskateGame","pole":"","effects":[55,56,57,58],"placed":"","walked":""},
	"skateboard_field":{"game":"SkateboardGame","pole":"","effects":[72,72,72,72],"placed":"","walked":"SkateBoardSlide"},
}
const StaticKinds := ["battlebanzai_tile","battlebanzai_sphere","battlebanzai_puck","battlebanzai_random_teleport","freeze_block","freeze_tile","freeze_exit","icetag_pole","bunnyrun_pole"]
const Gates := {"battlebanzai_gate_":Banzai,"freeze_gate_":Freeze}
const Counters := {"battlebanzai_counter_":Banzai,"freeze_counter_":Freeze}
static func category(kind: String,types: Dictionary) -> Dictionary:
	for prefix in types:
		if not kind.begins_with(prefix):continue
		var colour := kind.trim_prefix(str(prefix)).to_upper()
		if Colours.has(colour):return {"game":str(types[prefix]),"colour":colour}
	return {}
static func supported(kind: String) -> bool:
	return Fields.has(kind) or kind in StaticKinds or not category(kind,Gates).is_empty() or not category(kind,Counters).is_empty()
static func kind(item: Dictionary) -> String:return str(item.get("interaction_type",""))
static func at(item: Dictionary) -> Vector2i:return Vector2i(int(item.x),int(item.y))
static func effect(field: Dictionary,actor: Dictionary,bearer: bool) -> int:
	return int(field.effects[(2 if bearer else 0)+(0 if str(actor.get("gender","M"))=="M" else 1)])
static func walkable(kind_name: String,state: String) -> bool:
	if kind_name=="freeze_block":return not state.is_empty() and state!="0"
	if kind_name in ["battlebanzai_tile","battlebanzai_sphere","battlebanzai_puck","battlebanzai_random_teleport","freeze_tile","freeze_exit"] or Fields.has(kind_name):return true
	return not category(kind_name,Gates).is_empty()
static func stateless(kind_name: String) -> bool:
	return supported(kind_name) and not Fields.has(kind_name) and kind_name not in ["icetag_pole","bunnyrun_pole"]

static func game_player(game: String,colour: String) -> Dictionary:return {"game":game,"teamColor":colour,"score":0,"wiredScore":0}
static func new_game(name: String) -> Dictionary:
	var teams := {}
	for colour in Colours:teams[colour] = {"score":0,"players":{}}
	var package := "battlebanzai." if name==Banzai else "freeze." if name==Freeze else "tag."
	return {"className":"com.eu.habbo.habbohotel.games."+package+name,"startTime":0,"endTime":0,"teams":teams}

static func total(team: Dictionary) -> int:
	var points := int(team.get("score",0))
	for player in team.get("players",{}).values():points += int(player.score)
	return points
