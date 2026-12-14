extends RefCounted
## Original items_highscore_data storage and public highscore aggregation.
## stage_* runs inside its caller's locked transaction; apply is post-COMMIT.
const Mysql = preload("res://mysql.gd")
const Text = preload("res://room_text.gd")
var database
var entries: Dictionary = {}
var names: Dictionary = {}
var timezone_minutes: int = int(Time.get_time_zone_from_system().bias)
var first_weekday := 0 # java default en-US: Sunday. Integrator may set locale.
func _init(connection):database = connection
static func int32(value: int) -> int:return posmod(value+2147483648,4294967296)-2147483648
static func ids(value: String) -> Array:
	var result: Array = []
	for token in value.split(",",false):
		if preload("res://room_furniture.gd").java_integer(token):result.append(int(token))
	return result
static func metadata(item: Dictionary) -> Dictionary:
	var score_type := 2;var clear_type := 0;var name := str(item.get("item_name",item.get("name","")))
	var parts := name.split("_");var period := name.split("*")
	if parts.size()>1 and period.size()>1 and period[1].is_valid_int():
		var mode := parts[1].split("*")[0].to_upper();var candidate := int(period[1])-1
		if mode in ["PERTEAM","MOSTWIN","CLASSIC"] and candidate>=0 and candidate<=3:score_type = {"PERTEAM":0,"MOSTWIN":1,"CLASSIC":2}[mode];clear_type = candidate
	return {"scoreType":score_type,"clearType":clear_type}
static func is_board(item: Dictionary) -> bool:return str(item.get("interaction_type",""))=="wf_highscore"
func boards(room: Dictionary) -> Array:return room.payload.get("furniture",[]).filter(is_board)
func load(room: Dictionary) -> Dictionary:
	var physical := boards(room);var keys: Array[String] = []
	for item in physical:keys.append(str(int(item.id)))
	if keys.is_empty():return {"entries":{},"names":{}}
	var found: Dictionary = await database.query("SELECT item_id,user_ids,score,is_win,timestamp FROM items_highscore_data WHERE item_id IN (%s) ORDER BY id" % ",".join(keys))
	if found.has("error"):return {"error":"database_unavailable"}
	var result := {};var user_ids := {}
	for item in physical:result[int(item.id)] = []
	for row in found.rows:
		var entry := {"itemId":int(row.item_id),"userIds":ids(str(row.user_ids)),"score":int(row.score),"isWin":str(row.is_win)=="1","timestamp":int(row.timestamp)}
		if result.has(entry.itemId):result[entry.itemId].append(entry)
		for uid in entry.userIds:user_ids[int(uid)] = true
	var users := {};keys.clear()
	for uid in user_ids:keys.append(str(int(uid)))
	if not keys.is_empty():
		var rows: Dictionary = await database.query("SELECT id,username FROM users WHERE id IN (%s)" % ",".join(keys))
		if rows.has("error"):return {"error":"database_unavailable"}
		for row in rows.rows:users[int(row.id)] = str(row.username)
	return {"entries":result,"names":users}
func install(prepared: Dictionary):
	for id in prepared.get("entries",{}):entries[int(id)] = prepared.entries[id].duplicate(true)
	names.merge(prepared.get("names",{}),true)
func matches(timestamp: int,clear_type: int,now: int) -> bool:
	if clear_type==0:return true
	var local := now+timezone_minutes*60;var date := Time.get_datetime_dict_from_unix_time(local)
	var start := local-int(date.hour)*3600-int(date.minute)*60-int(date.second);var finish := start+86400-1
	if clear_type==2:
		start -= posmod(int(date.weekday)-first_weekday,7)*86400;finish = start+7*86400-1
	elif clear_type==3:
		start -= (int(date.day)-1)*86400
		var next := {"year":int(date.year)+(1 if int(date.month)==12 else 0),"month":1 if int(date.month)==12 else int(date.month)+1,"day":1,"hour":0,"minute":0,"second":0}
		finish = Time.get_unix_time_from_datetime_dict(next)-1
	return timestamp>start-timezone_minutes*60 and timestamp<finish-timezone_minutes*60
static func user_hash(users: Array) -> int:
	var list_hash := 1
	for name in users:
		var hash := 0;var bytes: PackedByteArray = str(name).to_utf16_buffer()
		for index in range(0,bytes.size(),2):hash = int32(31*hash+int(bytes[index])+int(bytes[index+1])*256)
		list_hash = int32(31*list_hash+hash)
	return list_hash
func view(item: Dictionary,now: int,source: Variant=null) -> Dictionary:
	var meta := metadata(item);var rows: Array = [];var group := {}
	var stored: Array = entries.get(int(item.id),[]) if source==null else source
	for entry in stored:
		if not matches(int(entry.timestamp),int(meta.clearType),now) or int(meta.scoreType)==1 and not entry.isWin:continue
		var users: Array = entry.userIds.map(func(uid):return str(names.get(int(uid),"")));users.sort()
		var row := {"users":users,"score":int(entry.score)}
		if int(meta.scoreType)==2:rows.append(row);continue
		var key := user_hash(users)
		if not group.has(key):group[key] = {"users":users,"score":0 if int(meta.scoreType)==1 else int(entry.score)}
		if int(meta.scoreType)==1:group[key].score += 1
		else:group[key].score = maxi(int(group[key].score),int(entry.score))
	if int(meta.scoreType)!=2:rows = group.values()
	rows.sort_custom(func(a,b):return int(a.score)>int(b.score))
	return {"itemId":int(item.id),"state":str(item.get("extra_data","0")),"scoreType":int(meta.scoreType),"clearType":int(meta.clearType),"rows":rows.slice(0,50)}
func stage_insert(item: Dictionary,users: Array,score: int,won: bool,now: int) -> Dictionary:
	var values: Array[String] = []
	for uid in users:values.append(str(int(uid)))
	var saved: Dictionary = await database.query("INSERT INTO items_highscore_data(item_id,user_ids,score,is_win,timestamp) VALUES(%d,%s,%d,%d,%d)" % [int(item.id),Mysql.sql_text(",".join(values)),score,1 if won else 0,now])
	if saved.has("error"):return {"error":"database_unavailable"}
	return {"itemId":int(item.id),"append":{"itemId":int(item.id),"userIds":users.duplicate(),"score":score,"isWin":won,"timestamp":now}}
func stage_reset(item: Dictionary) -> Dictionary:
	var deleted: Dictionary = await database.query("DELETE FROM items_highscore_data WHERE item_id=%d" % int(item.id))
	return {"error":"database_unavailable"} if deleted.has("error") else {"itemId":int(item.id),"replace":[]}
func stage_points(room: Dictionary,uid: int,delta: int,now: int) -> Dictionary:
	var board: Dictionary = {};var data: Array = []
	for item in boards(room):
		board = item;data = entries.get(int(item.id),[])
		if not data.is_empty():break
	if board.is_empty():return {"executed":false}
	var found := false;var score := delta;var remaining: Array = []
	for entry in data:
		if entry.userIds.has(uid):found = true;score = int32(score+int(entry.score))
		else:remaining.append(entry)
	score = maxi(0,score)
	var sql := "UPDATE items_highscore_data SET score=%d,timestamp=%d WHERE item_id=%d AND user_ids=%s LIMIT 1" % [score,now,int(board.id),Mysql.sql_text(str(uid))] if found else "INSERT INTO items_highscore_data(item_id,user_ids,score,is_win,timestamp) VALUES(%d,%s,%d,1,%d)" % [int(board.id),Mysql.sql_text(str(uid)),score,now]
	var saved: Dictionary = await database.query(sql)
	if saved.has("error"):return {"error":"database_unavailable"}
	remaining.append({"itemId":int(board.id),"userIds":[uid],"score":score,"isWin":true,"timestamp":now})
	return {"itemId":int(board.id),"replace":remaining,"executed":true}
func apply(changes: Array):
	for change in changes:
		var id := int(change.itemId)
		if change.has("replace"):entries[id] = change.replace.duplicate(true)
		elif change.has("append"):
			if not entries.has(id):entries[id] = []
			entries[id].append(change.append.duplicate(true))
