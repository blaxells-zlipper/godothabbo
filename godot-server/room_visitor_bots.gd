extends RefCounted
## VisitorBot uses a per-instance log and the room owner's previous login.
const Mysql = preload("res://mysql.gd")
const TYPE := "visitor_log"
const TEXTS := ["bots.visitor.list","bots.visitor.no_visits","bots.visitor.visits","generic.yes","generic.time.at"]
var bots
var database
var previous_online: Callable
var configuration: Dictionary = {}
var date_offset: Callable = func():return int(Time.get_time_zone_from_system().bias)*60

func _init(authority):
	bots = authority
	database = bots.database

func configure(force := false) -> Dictionary:
	if not force and not configuration.is_empty():return {}
	var settings: Dictionary = await database.query("SELECT value FROM emulator_settings WHERE `key`='bots.visitor.dateformat' LIMIT 1")
	var phrases: Dictionary = await database.query("SELECT `key`,value FROM emulator_texts WHERE `key` IN ('bots.visitor.list','bots.visitor.no_visits','bots.visitor.visits','generic.yes','generic.time.at')")
	if settings.has("error") or phrases.has("error"):return {"error":"database_unavailable"}
	var next := {"format":"yyyy-mm-dd HH:mm" if settings.rows.is_empty() else str(settings.rows[0].value)}
	for phrase in TEXTS:next[phrase] = phrase
	for row in phrases.rows:next[str(row.key)] = str(row.value)
	configuration = next
	return {}

static func first(room: Dictionary) -> Dictionary:
	var visitor: Dictionary = {}
	for actor in room.inhabitants.values():
		if not actor.get("bot_managed",false) or str(actor.get("bot_type",""))!=TYPE:continue
		if visitor.is_empty() or int(actor.view.entityId)<int(visitor.view.entityId):visitor = actor
	return visitor

static func grouped(rows: Array) -> Array:
	# The original LIMIT is applied before grouping. Keep the most recent
	# selected row for each user without MySQL's ambiguous GROUP BY.
	var seen := {}
	var visits: Array = []
	for row in rows.slice(0,10):
		if seen.has(int(row.user_id)):continue
		seen[int(row.user_id)] = true
		visits.append({"name":str(row.name),"timestamp":int(row.timestamp)})
	return visits

func prepare_entry(room: Dictionary, uid: int, peer: int, account: Dictionary) -> Dictionary:
	if not bots.available(room) or int(room.payload.get("ownerId",0))!=uid:return {}
	var visitor := first(room)
	if visitor.is_empty() or visitor.get("visitor_shown",false):return {}
	if configuration.is_empty() and (await configure()).has("error"):return {}
	var previous := int(previous_online.call(uid,peer)) if previous_online.is_valid() else -1
	if previous<0:previous = int(account.get("last_online",0))
	var now := int(bots.clock_seconds.call())
	var lower := " AND l.timestamp>=%d" % previous if previous>0 else ""
	var upper := " AND l.exit_timestamp<=%d" % now if now>0 else ""
	var owner := str(room.payload.get("ownerName",account.get("username","")))
	var rows: Dictionary = await database.query("SELECT l.user_id,l.timestamp,u.username AS name FROM room_enter_log l JOIN users u ON u.id=l.user_id WHERE l.room_id=%d%s%s AND u.username!=%s ORDER BY l.timestamp DESC,l.user_id DESC,l.exit_timestamp DESC LIMIT 10" % [int(room.id),lower,upper,Mysql.sql_text(owner)])
	if rows.has("error"):return {}
	return {"bot":visitor,"visits":grouped(rows.rows)}

func stage(room: Dictionary, uid: int, peer: int, entry: Dictionary) -> void:
	if entry.is_empty():return
	var visitor: Dictionary = entry.bot
	if not is_same(room.inhabitants.get(int(visitor.id)),visitor) or visitor.get("visitor_shown",false):return
	var member: Dictionary = bots.authority.runtime.membership.get(uid,{})
	if int(member.get("room",0))!=int(room.id) or int(member.get("peer",0))!=peer:return
	visitor.visitor_visits = entry.visits
	visitor.visitor_arrival = {"uid":uid,"peer":peer,"generation":int(member.generation)}

func tick(room: Dictionary, actor: Dictionary) -> void:
	var arrival: Dictionary = actor.get("visitor_arrival",{})
	if arrival.is_empty():return
	actor.erase("visitor_arrival")
	var member: Dictionary = bots.authority.runtime.membership.get(int(arrival.uid),{})
	if int(member.get("room",0))!=int(room.id) or int(member.get("peer",0))!=int(arrival.peer) or int(member.get("generation",-1))!=int(arrival.generation):return
	if actor.get("visitor_shown",false):return
	var count: int = actor.get("visitor_visits",[]).size()
	var line := str(configuration["bots.visitor.no_visits"]) if count==0 else str(configuration["bots.visitor.visits"]).replace("%count%",str(count)).replace("%positive%",str(configuration["generic.yes"]))
	bots.say(room,actor,line)

func hear(room: Dictionary, message: String) -> void:
	if configuration.is_empty() or message.nocasecmp_to(str(configuration["generic.yes"]))!=0 or not bots.available(room):return
	for actor in room.inhabitants.values():
		if not actor.get("bot_managed",false) or str(actor.get("bot_type",""))!=TYPE or actor.get("visitor_shown",false):continue
		actor.visitor_shown = true
		var visits: Array = actor.get("visitor_visits",[])
		actor.visitor_visits = []
		var lines := ""
		for visit in visits:
			lines += "\r%s %s %s" % [str(visit.name),str(configuration["generic.time.at"]),visit_date(str(configuration.format),int(visit.timestamp),int(date_offset.call()))]
		bots.say(room,actor,str(configuration["bots.visitor.list"]).replace("%count%",str(visits.size())).replace("%list%",lines))

static func visit_date(pattern: String, timestamp: int, offset: int) -> String:
	var date := Time.get_datetime_dict_from_unix_time(timestamp+offset)
	var values := {"y":date.year,"M":date.month,"d":date.day,"H":date.hour,"h":12 if int(date.hour)%12==0 else int(date.hour)%12,"m":date.minute,"s":date.second,"S":0}
	var result := ""
	var literal := false
	var i := 0
	while i<pattern.length():
		var token := pattern[i]
		if token=="'":
			i += 1
			if i<pattern.length() and pattern[i]=="'":result += "'";i += 1
			else:literal = not literal
			continue
		if literal or token not in "yMdHhmsSa":result += token;i += 1;continue
		var ends := i+1
		while ends<pattern.length() and pattern[ends]==token:ends += 1
		var width := ends-i
		if token=="a":result += "AM" if int(date.hour)<12 else "PM"
		elif token=="M" and width>=3:
			var months := ["January","February","March","April","May","June","July","August","September","October","November","December"]
			var month_name := str(months[int(date.month)-1]);result += month_name.left(3) if width==3 else month_name
		else:
			var number := int(values[token])
			if token=="y" and width==2:number %= 100
			result += str(number).pad_zeros(width)
		i = ends
	return result
