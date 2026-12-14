extends RefCounted
## Native scheduler for the installed bartender bot. Transient hand items and
## callbacks belong to a concrete room/member/bot instance, never only an ID.
const Rules = preload("res://butler_rules.gd")
const BotRules = preload("res://bot_rules.gd")
var bots
var authority
var definitions: Array = []
var config := {"commanddistance":0,"reachdistance":3,"servedistance":8}
var given_text := "bots.butler.given"
var ready := false
var jobs: Array = []
func _init(service): bots = service; authority = service.authority
func configure() -> Dictionary:
	if ready: return {}
	var selected: Dictionary = await bots.database.query("SELECT `keys`,item FROM bot_serves")
	var settings: Dictionary = await bots.database.query("SELECT `key`,value FROM emulator_settings WHERE `key` IN ('hotel.bot.butler.commanddistance','hotel.bot.butler.reachdistance','hotel.bot.butler.servedistance')")
	var texts: Dictionary = await bots.database.query("SELECT value FROM emulator_texts WHERE `key`='bots.butler.given' LIMIT 1")
	if selected.has("error") or settings.has("error") or texts.has("error"): return {"error":"database_unavailable"}
	var groups := {}
	for row in selected.rows:
		var keys := BotRules.split_java(str(row.keys),";"); var unique: Array = []
		for key in keys:
			if not unique.has(key): unique.append(key)
		unique.sort(); groups[JSON.stringify(unique)] = {"keys":unique,"item":int(row.item)}
	definitions = groups.values()
	for setting in settings.rows:
		if not str(setting.value).is_valid_int(): return {"error":"bot_serving_configuration_invalid"}
		config[str(setting.key).trim_prefix("hotel.bot.butler.")] = int(setting.value)
	if not texts.rows.is_empty(): given_text = str(texts.rows[0].value)
	var vending: Dictionary = await authority.vending.configure()
	if vending.has("error"): return vending
	ready = true; return {}
func valid(entry: Dictionary) -> bool:
	var room: Dictionary = entry.room
	return is_same(authority.runtime.rooms.get(int(room.id)),room) and is_same(room.inhabitants.get(int(entry.bot.id)),entry.bot) and is_same(room.actors.get(int(entry.customer.id)),entry.customer) and authority.runtime.membership.get(int(entry.customer.id),{}) == entry.member
func hear(room: Dictionary, uid: int, raw: String, now: float) -> void:
	if not ready or not bots.available(room) or not room.actors.has(uid): return
	var customer: Dictionary = room.actors[uid]
	for bot in room.inhabitants.values():
		if bot.get("bot_type","") != "bartender": continue
		var distance := Vector2(bot.at).distance_to(Vector2(customer.at))
		var plan := Rules.plan(raw,distance,bool(bot.moving),bool(bot.get("can_walk",true)),true,definitions,config,given_text,str(customer.name))
		if plan.has("error") or plan.events.is_empty(): continue
		var entry := {"room":room,"bot":bot,"customer":customer,"member":authority.runtime.membership[uid].duplicate(),"key":str(plan.key),"item":int(plan.item),"distance":distance,"due":now+1.0,"walk":false,"goal":null,"clear_bot":bool(bot.get("can_walk",true))}
		if not bot.get("can_walk",true): deliver(entry,now); continue
		authority.handitems.look_at(bot,customer.at)
		authority.runtime.emit_room(int(room.id),"rooms.moved",{"units":[authority.runtime.movement(bot,bot.at,bool(bot.moving))],"stepSeconds":authority.runtime.STEP_SECONDS})
		authority.handitems.set_item(room,bot,int(plan.item),now)
		if distance > float(config.reachdistance):
			entry.walk = true; entry.due = now+.5; find_goal(entry,now)
		jobs.append(entry)
func find_goal(entry: Dictionary, now: float) -> void:
	entry.goal = authority.handitems.adjacent(entry.room,entry.bot,entry.customer.at)
	if entry.goal == null:
		fallback(entry,now); return
	bots.companions.simulation.set_goal(entry.room,entry.bot,entry.goal)
	if entry.bot.route.is_empty(): fallback(entry,now)
func fallback(entry: Dictionary, now: float) -> void:
	# The original closure uses the initial command distance, not the eventual
	# bot/customer distance, and may be called repeatedly for a null goal.
	if float(entry.distance) <= float(config.servedistance): deliver(entry,now)
func deliver(entry: Dictionary, now: float) -> void:
	if not valid(entry): return
	authority.handitems.set_item(entry.room,entry.customer,int(entry.item),now)
	if entry.clear_bot: authority.handitems.set_item(entry.room,entry.bot,0,now)
	var message := given_text.replace("%key%",str(entry.key)).replace("%username%",str(entry.customer.name))
	bots.say(entry.room,entry.bot,message)
func tick(now: float) -> void:
	for index in range(jobs.size()-1,-1,-1):
		var entry: Dictionary = jobs[index]
		if not valid(entry): jobs.remove_at(index); continue
		if entry.room.get("mutating",false) or now < float(entry.due): continue
		entry.due = now+.5
		if not entry.walk: jobs.remove_at(index); fallback(entry,now); continue
		if entry.goal == null: find_goal(entry,now); continue
		if entry.bot.goal != entry.goal: jobs.remove_at(index); continue
		if Vector2(entry.bot.at).distance_to(Vector2(entry.goal)) <= float(config.reachdistance):
			jobs.remove_at(index); deliver(entry,now)
