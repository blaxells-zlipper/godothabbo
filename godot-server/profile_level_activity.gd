extends RefCounted
## The installed plugin checks its XP window on the next confirmed action.
## Ready windows use the serialized SQL loop, while immediate purchase XP
## stages in the same transaction as the original catalogue receipt.
const Experience = preload("res://wired_level_effect.gd")
const Receipts = preload("res://native_receipts.gd")
const Rewards = preload("res://native_rewards.gd")
const Text = preload("res://room_text.gd")
const CONTROLS := {"talked":"talk","moved":"furni_move","placed":"furni_place","bought":"buy_item","visited":"enter_room","walked":"take_step","rotated":"furni_rotate"}
const KIND := "level-activity"
var profile
var economy
var rewards: Rewards
var receipts: Receipts
var settings: Dictionary = {}
var convert: Dictionary = {}
var sessions: Dictionary = {}
var ready: Array = []
var retry_at := 0
var random: Callable = func():return randi_range(0,2)

func _init(authority,wallet = null):
	profile = weakref(authority);economy = wallet;rewards = Rewards.new(authority.database);receipts = Receipts.new(authority.database)

func reload() -> Dictionary:
	var current = profile.get_ref()
	var result: Dictionary = await current.database.query("SELECT `key`,value FROM emulator_settings WHERE `key` LIKE 'level.%' OR `key`='levelsystem.currency.experience'")
	if result.has("error"):return {"error":"database_unavailable"}
	var loaded := {}
	for row in result.rows:loaded[str(row.key)] = str(row.value)
	if enabled(loaded,"level.activated") and not valid(loaded):return {"error":"level_activity_configuration_invalid"}
	settings = loaded;convert.clear()
	for entry in str(loaded.get("levelsystem.currency.experience","")).split(";",false):
		var pair: PackedStringArray = entry.split(":")
		if pair.size()==2 and pair[0].is_valid_int() and pair[1].is_valid_int() and int(pair[0])>=-1 and int(pair[1])>=0:convert[int(pair[0])] = int(pair[1])
	return {"loaded":true}

static func enabled(values: Dictionary,key: String) -> bool:return str(values.get(key,"0")) in ["1","true"]
static func valid(values: Dictionary) -> bool:
	var step := int(values.get("level.experience",0));var maximum := int(values.get("level.max",0))
	var multiplier := float(values.get("level.multiplier",0));var divide := float(values.get("level.actions.divide",0))
	return step>0 and maximum>0 and maximum*step<=2147483647 and is_finite(multiplier) and multiplier>=0 and is_finite(divide) and divide>0 and int(values.get("level.update_xp.seconds",0))>0 and int(values.get("level.actions.talk.max_xp",-1))>=0 and int(values.get("level.actions.others.max_xp",-1))>=0

func now() -> int:return profile.get_ref().moderation.now()
func login(uid: int,peer: int) -> Dictionary:
	var current = profile.get_ref()
	if current.social.peer(uid)!=peer:return {"error":"native_profile_session_required"}
	if int(sessions.get(uid,{}).get("peer",0))==peer:return {"unchanged":true}
	var loaded := await reload()
	if loaded.has("error"):return loaded
	if not enabled(settings,"level.activated"):return {"enabled":false}
	var database = current.database
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var account: Dictionary = await current.moderation.account(uid,true,false)
	if account.has("error"):return await current.moderation.abort(str(account.error))
	var original: Dictionary = await database.query("SELECT ls_experience FROM users WHERE id=%d" % uid)
	if original.has("error") or original.rows.size()!=1:return await current.moderation.abort()
	var level := floori(float(original.rows[0].ls_experience)/float(settings["level.experience"]))
	var synced := await Experience.stage_level_currency(database,uid,int(settings.get("level.as_currency.type",0)),level,rewards)
	if synced.has("error"):return await current.moderation.abort(str(synced.error))
	if current.social.peer(uid)!=peer:return await current.moderation.abort("native_profile_session_required")
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	if current.social.peer(uid)==peer:sessions[uid] = {"peer":peer,"next":now()+int(settings["level.update_xp.seconds"]),"counts":{},"lastText":"","lastVisit":0,"purchases":[]}
	return {"enabled":true,"currencyChanged":bool(synced.changed)}

func closed(uid: int,peer: int) -> void:
	if int(sessions.get(uid,{}).get("peer",0))==peer:sessions.erase(uid)

func chat_style(uid: int,peer: int) -> Dictionary:
	if int(sessions.get(uid,{}).get("peer",0))!=peer or not enabled(settings,"level.name_colors_prefixes.enabled"):return {}
	var current = profile.get_ref()
	var style: Dictionary = await current.database.query("SELECT u.ls_experience,u.ls_show_level,p.prefix AS owned_prefix,c.type AS color_type,c.color1,c.color2,r.prefix AS rank_prefix,r.prefix_color AS rank_color FROM users u LEFT JOIN ls_prefixes p ON p.id=u.ls_prefix_id LEFT JOIN ls_name_colors c ON c.id=u.ls_name_color_id LEFT JOIN permissions r ON r.id=u.`rank` WHERE u.id=%d" % uid)
	if style.has("error") or style.rows.size()!=1 or current.social.peer(uid)!=peer:return {}
	var row: Dictionary = style.rows[0]
	var result := {}
	if str(row.ls_show_level)=="1":
		var level := floori(float(row.ls_experience)/float(settings["level.experience"]))
		result.levelPrefix = str(settings.get("level.prefix","[%level%] ")).replace("%level%",str(level))
	if enabled(settings,"level.show.rank.prefix") and row.rank_prefix!=null and not str(row.rank_prefix).is_empty():
		result.rank = {"text":str(row.rank_prefix),"color":str(row.rank_color)}
	if row.owned_prefix!=null and not str(row.owned_prefix).is_empty():result.prefix = str(row.owned_prefix)
	if row.color_type!=null:result.tint = {"type":str(row.color_type),"color1":str(row.color1),"color2":str(row.color2)}
	return result

func track(uid: int,peer: int,kind: String,value: Variant = null) -> void:
	if not enabled(settings,"level.activated") or not CONTROLS.has(kind) or not enabled(settings,"level.xp."+str(CONTROLS[kind])+".enabled"):return
	var session: Dictionary = sessions.get(uid,{})
	if int(session.get("peer",0))!=peer:return
	if kind=="talked":
		if not value is Dictionary or int(value.get("humans",0))<=1:return
		var text := str(value.get("text",""))
		if Text.java_length(text)<=2 or text==str(session.lastText):return
		session.lastText = text
	if kind=="visited":
		if int(value)<=0 or int(value)==int(session.lastVisit):return
		session.lastVisit = int(value)
	var count := 3 if kind=="bought" else (2 if kind=="visited" else 1)
	session.counts[kind] = int(session.counts.get(kind,0))+count
	var stamp := now()
	if stamp<=int(session.next):return
	var amount := total(session.counts,settings,random)
	session.counts.clear();session.next = stamp+int(settings["level.update_xp.seconds"])
	if amount>0:ready.append({"uid":uid,"amount":amount,"request":Crypto.new().generate_random_bytes(16).hex_encode()})

static func total(counts: Dictionary,values: Dictionary,roll: Callable) -> int:
	var amount := 0
	for action in CONTROLS:
		var count := floori(float(counts.get(action,0))/float(values["level.actions.divide"]))
		var cap := int(values["level.actions.talk.max_xp"]) if action=="talked" else int(values["level.actions.others.max_xp"])
		amount += cap+int(roll.call()) if count>=cap else count
	return amount

func stage_catalog(uid: int,purchase: Dictionary) -> Dictionary:
	var facts: Dictionary = purchase.get("levelCatalog",{})
	if not enabled(settings,"level.activated") or not facts.get("original",false) or facts.get("ownedBadge",false) or facts.get("exchange",false):return {"changed":false}
	var current = profile.get_ref();var awards: Array = []
	for payment in [[int(purchase.get("pointsType",0)),int(purchase.get("points",0))],[-1,int(purchase.get("credits",0))]]:
		var currency: int = payment[0];var amount: int = payment[1]
		if amount<=0 or int(convert.get(currency,0))<=0:continue
		var staged := await Experience.stage_xp(current.database,uid,mini(2147483647,amount*int(convert[currency])),settings,rewards)
		if staged.has("error"):return staged
		if staged.get("changed",false):awards.append(staged)
	return {"changed":not awards.is_empty(),"awards":awards}

func catalog(uid: int,peer: int,purchase: Dictionary) -> void:
	var facts: Dictionary = purchase.get("levelCatalog",{});var session: Dictionary = sessions.get(uid,{})
	if purchase.get("replayed",false) or str(purchase.get("kind",""))!="catalog" or not facts.get("original",false) or facts.get("ownedBadge",false) or int(session.get("peer",0))!=peer:return
	var request := str(purchase.get("request",""))
	if request.is_empty() or session.purchases.has(request):return
	session.purchases.append(request)
	if session.purchases.size()>256:session.purchases.pop_front()
	track(uid,peer,"bought")
	for award in purchase.get("levelExperience",{}).get("awards",[]):publish(uid,award)

func needs_work() -> bool:return not ready.is_empty() and now()>=retry_at
func step() -> Dictionary:
	if not needs_work():return {"skipped":true}
	var job: Dictionary = ready.front()
	var result := await settle(job)
	if result.has("error"):
		if str(result.error) in ["account_unavailable","account_owned_by_legacy_service","account_banned"]:ready.pop_front()
		else:
			# Rotate a temporary failure so other players get a chance next tick.
			ready.push_back(ready.pop_front());retry_at = now()+3
		return result
	ready.pop_front();retry_at = 0
	var uid := int(job.uid)
	if result.get("changed",false) and not result.get("replayed",false):
		publish(uid,result)
		if economy!=null:
			var balance: Dictionary = await economy.wallet(uid)
			var peer: int = profile.get_ref().social.peer(uid)
			if not balance.has("error") and peer>0:economy.event.emit([peer],"economy.wallet",balance)
	return result

func settle(job: Dictionary) -> Dictionary:
	var current = profile.get_ref();var database = current.database
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var uid := int(job.uid);var identity := {"amount":int(job.amount)}
	var account: Dictionary = await current.moderation.account(uid,true,false)
	if account.has("error"):return await current.moderation.abort(str(account.error))
	var previous := await receipts.lookup(uid,str(job.request),KIND,identity)
	if previous.has("error"):return await current.moderation.abort(str(previous.error))
	if previous.has("receipt"):
		await database.rollback();return previous.receipt
	var staged := await Experience.stage_xp(database,uid,int(job.amount),settings,rewards)
	if staged.has("error"):return await current.moderation.abort(str(staged.error))
	if not staged.get("changed",false):
		await database.rollback();return staged
	var saved := await receipts.save(uid,str(job.request),KIND,identity,staged)
	if saved.has("error"):return await current.moderation.abort(str(saved.error))
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	return staged

func publish(uid: int,award: Dictionary) -> void:
	var current = profile.get_ref();var peer: int = current.social.peer(uid)
	if peer<=0:return
	current.progression.event.emit([peer],"profile.level.changed",award)
	if not award.get("items",[]).is_empty():current.progression.event.emit([peer],"inventory.changed",{"userId":uid})
	for badge in award.get("badges",[]):current.progression.event.emit([peer],"profile.badges.changed",{"userId":uid,"badge":badge})
