extends RefCounted
## Installed Pet.cycle policy. Room movement precedes this cycle; timers are
## Unix seconds and hunger's tickTimeout comparison is intentionally absolute.
const Rules = preload("res://pet_rules.gd")
const IMMOBILE_TASKS := ["DOWN","FLAT","HERE","SIT","BEG","PLAY","PLAY_FOOTBALL","PLAY_DEAD","FOLLOW","JUMP","STAND","NEST","RIDE"]
static func initial(row: Dictionary, now: int) -> Dictionary:
	return {"energy":int(row.get("energy",100)),"happiness":int(row.get("happiness",100)),"hunger":int(row.get("hunger",0)),"thirst":int(row.get("thirst",0)),"level":Rules.level(int(row.get("experience",0))),"task":"FREE","idle_command_ticks":0,"free_command_ticks":-1,"stay_started_at":0,"tick_timeout":now,"happiness_delay":now,"gesture_timeout":now,"random_action_timeout":now,"posture_timeout":now,"walk_timeout":0,"chat_timeout":0,"muted":false,"can_walk":true,"statuses":{}}
static func can_walk(state: Dictionary) -> bool: return not str(state.task) in IMMOBILE_TASKS
static func vocal(kind: String, context: Dictionary, events: Array, choose: Callable) -> void:
	var available: Array = context.get("vocals",{}).get(kind,[])
	if not available.is_empty(): events.append({"kind":"speech","message":str(available[int(choose.call(available.size()))])})
static func random_action(kind: String, state: Dictionary, context: Dictionary, choose: Callable) -> void:
	var actions: Array = context.get(kind,[""])
	if actions.is_empty(): return
	var action := str(actions[int(choose.call(actions.size()))])
	var status := str(context.get("status_keys",{}).get(action,""))
	if not status.is_empty(): state.statuses[status] = ""
static func seek(kind: String, state: Dictionary, context: Dictionary, events: Array) -> void:
	if kind == "nest":
		state.can_walk = true
		if not context.get("has_nest",false):
			state.statuses.LAY = str(context.get("height",0.0)); state.task = "DOWN"
			events.append({"kind":"sleep"}); return
	events.append({"kind":kind})
static func free_command(state: Dictionary, context: Dictionary, events: Array, choose: Callable) -> void:
	state.task = ""; state.statuses.clear(); state.can_walk = true; events.append({"kind":"stop"})
	vocal("GENERIC_NEUTRAL",context,events,choose)
static func gesture(state: Dictionary, now: int, context: Dictionary, events: Array, choose: Callable) -> void:
	state.gesture_timeout = now
	if int(state.energy) < 30:
		state.statuses.GESTURE = "trd"; seek("nest",state,context,events)
	elif int(state.happiness) == 100: state.statuses.GESTURE = "lov"
	elif int(state.happiness) >= 90:
		random_action("happy_actions",state,context,choose); state.statuses.GESTURE = "sml"
	elif int(state.happiness) <= 5:
		random_action("tired_actions",state,context,choose); state.statuses.GESTURE = "sad"
	elif int(state.hunger) > 80: state.statuses.GESTURE = "hng"; seek("food",state,context,events)
	elif int(state.thirst) > 80: state.statuses.GESTURE = "thr"; seek("drink",state,context,events)
	elif int(state.idle_command_ticks) > 240: state.idle_command_ticks = 0; state.statuses.GESTURE = "que"
static func cycle(original: Dictionary, walking: bool, now: int, context: Dictionary, choose: Callable) -> Dictionary:
	var state := original.duplicate(true); var events: Array = []
	state.idle_command_ticks = Rules.java_int(int(state.idle_command_ticks)+1)
	if str(state.task) == "RIDE": return {"state":state,"events":events}
	if Rules.java_int(now-int(state.gesture_timeout)) > 5: state.statuses.erase("GESTURE")
	if Rules.java_int(now-int(state.posture_timeout)) > 1 and str(state.task).is_empty():
		for key in state.statuses.keys():
			if key not in ["MOVE","SIT","LAY","GESTURE","RIP"]: state.statuses.erase(key)
		state.posture_timeout = Rules.java_int(now+120)
	if int(state.free_command_ticks) > 0:
		state.free_command_ticks -= 1
		if int(state.free_command_ticks) == 0: free_command(state,context,events,choose); walking = false
	if not walking:
		if int(state.walk_timeout) < now and bool(context.get("pet_can_walk",can_walk(state))): events.append({"kind":"walk"})
		if str(state.task) in ["NEST","DOWN"]:
			if int(state.hunger) > 0: state.hunger -= 1
			if int(state.thirst) > 0: state.thirst -= 1
			state.energy = Rules.bounded_add(int(state.energy),5,Rules.max_energy(int(state.level)))
			state.happiness = Rules.bounded_add(int(state.happiness),1,100)
			if int(state.energy) == Rules.max_energy(int(state.level)):
				state.statuses.erase("LAY"); state.can_walk = true; events.append({"kind":"walk"}); state.task = ""; state.statuses.GESTURE = "nrg"; state.gesture_timeout = now
		elif int(state.tick_timeout) >= 5:
			if int(state.hunger) < 100: state.hunger = Rules.java_int(int(state.hunger)+1)
			if int(state.thirst) < 100: state.thirst = Rules.java_int(int(state.thirst)+1)
			if int(state.energy) < Rules.max_energy(int(state.level)): state.energy = Rules.java_int(int(state.energy)+1)
			state.tick_timeout = now
		if str(state.task) == "STAY" and Rules.java_int(now-int(state.stay_started_at)) >= 120: state.task = ""; state.can_walk = true
	else:
		var timeout := int(choose.call(10))*2
		state.walk_timeout = Rules.java_int(now+(20 if timeout < 20 else timeout))
		if int(state.energy) >= 2: state.energy = Rules.bounded_add(int(state.energy),-1,Rules.max_energy(int(state.level)))
		if int(state.hunger) < 100: state.hunger = Rules.java_int(int(state.hunger)+1)
		if int(state.thirst) < 100: state.thirst = Rules.java_int(int(state.thirst)+1)
		if int(state.happiness) > 0 and Rules.java_int(now-int(state.happiness_delay)) >= 30: state.happiness -= 1; state.happiness_delay = now
	if Rules.java_int(now-int(state.gesture_timeout)) > 15: gesture(state,now,context,events,choose)
	elif Rules.java_int(now-int(state.random_action_timeout)) > 30:
		random_action("random_actions",state,context,choose); state.random_action_timeout = Rules.java_int(now+10*int(choose.call(60)))
	if not state.muted and int(state.chat_timeout) <= now:
		if int(state.energy) <= 30:
			vocal("TIRED",context,events,choose)
			if int(state.energy) <= 10: seek("nest",state,context,events)
		elif int(state.happiness) > 85: vocal("GENERIC_HAPPY",context,events,choose)
		elif int(state.happiness) < 15: vocal("GENERIC_SAD",context,events,choose)
		elif int(state.hunger) > 50: vocal("HUNGRY",context,events,choose); seek("food",state,context,events)
		elif int(state.thirst) > 50: vocal("THIRSTY",context,events,choose); seek("drink",state,context,events)
		var timeout := int(choose.call(30)); state.chat_timeout = Rules.java_int(now+(30 if timeout < 3 else timeout))
	return {"state":state,"events":events}
