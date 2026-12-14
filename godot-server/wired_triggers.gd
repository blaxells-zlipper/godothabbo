extends RefCounted
## Original trigger predicates. Only the native runtime builds event context;
## there is no public endpoint for manufacturing game/clock/actor callbacks.
const TYPES := {
	"wf_trg_walks_on_furni":"WALKS_ON_FURNI","wf_trg_walks_off_furni":"WALKS_OFF_FURNI","wf_trg_enter_room":"ENTER_ROOM","wf_trg_says_something":"SAY_SOMETHING","wf_trg_periodically":"PERIODICALLY","wf_trg_period_long":"PERIODICALLY_LONG","wf_trg_state_changed":"STATE_CHANGED","wf_trg_at_given_time":"AT_GIVEN_TIME","wf_trg_at_time_long":"AT_GIVEN_TIME","wf_trg_collision":"COLLISION","wf_trg_game_starts":"GAME_STARTS","wf_trg_game_ends":"GAME_ENDS","wf_trg_bot_reached_stf":"WALKS_ON_FURNI","wf_trg_bot_reached_avtr":"BOT_REACHED_AVTR","wf_trg_score_achieved":"SCORE_ACHIEVED","wf_trg_game_team_win":"CUSTOM","wf_trg_game_team_lose":"CUSTOM","wf_trg_says_command":"SAY_COMMAND","wf_trg_idles":"IDLES","wf_trg_unidles":"UNIDLES","wf_trg_starts_dancing":"STARTS_DANCING","wf_trg_stops_dancing":"STOPS_DANCING","wf_trg_plus_walks_on_furni":"WALKS_ON_FURNI","wf_trg_double_click_furni":"CUSTOM","wf_trg_user_exits_room":"CUSTOM"
}
static func result(value: bool) -> Dictionary:return {"matched":value}
static func contains(data: Dictionary,id: int) -> bool:return id > 0 and data.get("itemIds",[]).any(func(value):return int(value) == id)
static func java_subtract(a: int,b: int) -> int:
	var value := (a-b)&0xffffffff
	return value-4294967296 if value > 2147483647 else value
static func evaluate(kind: String,data: Dictionary,context: Dictionary) -> Dictionary:
	var actor: Dictionary = context.get("actor",{});var room: Dictionary = context.get("room",{})
	var habbo: bool = not actor.is_empty() and int(actor.get("unit_type",1)) == 1
	var id := int(context.get("triggerItemId",0))
	match kind:
		"wf_trg_walks_on_furni","wf_trg_walks_off_furni","wf_trg_plus_walks_on_furni":return result(contains(data,id))
		"wf_trg_state_changed","wf_trg_double_click_furni":return result(habbo and not bool(context.get("fromWiredEffect",false)) and contains(data,id))
		"wf_trg_collision":return result(id > 0)
		"wf_trg_enter_room":
			var username := str(data.get("username",""))
			return result(habbo and (username.is_empty() or str(actor.get("name","")).nocasecmp_to(username) == 0))
		"wf_trg_says_something":
			var key := str(data.get("key",""))
			return result(not key.is_empty() and context.has("text") and str(context.text).to_lower().contains(key.to_lower()) and (not bool(data.get("ownerOnly",false)) or habbo and int(actor.get("id",0)) == int(room.get("ownerId",0))))
		"wf_trg_says_command":
			var key := str(data.get("key",""));var matched: bool = habbo and not key.is_empty() and context.has("text") and str(context.text).replace(":","").begins_with(key+" ") and (not bool(data.get("ownerOnly",false)) or int(actor.get("id",0)) == int(room.get("ownerId",0)))
			return {"matched":matched,"whisper":key if matched else ""}
		"wf_trg_periodically","wf_trg_period_long","wf_trg_at_given_time","wf_trg_at_time_long","wf_trg_game_starts","wf_trg_game_ends","wf_trg_game_team_win","wf_trg_game_team_lose","wf_trg_starts_dancing","wf_trg_stops_dancing":return result(true)
		"wf_trg_idles","wf_trg_unidles":return result(bool(context.get("eventHasHabbo",false)))
		"wf_trg_bot_reached_stf","wf_trg_bot_reached_avtr":
			var bot: bool = not actor.is_empty() and int(actor.get("unit_type",1)) == 3 and str(actor.get("name","")).nocasecmp_to(str(data.get("botName",""))) == 0
			return result(bot and contains(data,id)) if kind == "wf_trg_bot_reached_stf" else result(bot)
		"wf_trg_score_achieved":
			if not context.has("points") or not context.has("amountAdded"):return result(false)
			var points := int(context.points);var previous := java_subtract(points,int(context.amountAdded));var score := int(data.get("score",0))
			return result(previous < score and points >= score)
		"wf_trg_user_exits_room":
			var username := str(data.get("username",""))
			return result(username.is_empty() or not context.has("exitingName") or str(context.exitingName).nocasecmp_to(username) == 0)
	return {"error":"wired_trigger_not_supported","interaction":kind}
