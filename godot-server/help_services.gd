extends RefCounted
## Peer-bound guide tours and guardian reviews. Original sessions are ephemeral;
## SQL is used for achievements and escalation into the durable support queue.
const Mysql = preload("res://mysql.gd")
const Text = preload("res://room_text.gd")
const Rules = preload("res://room_catalog.gd")
signal event(recipients: Array,topic: String,payload: Dictionary)
var moderation;var database;var rooms;var social;var awards
var duty: Dictionary = {};var tours: Dictionary = {};var reviews: Dictionary = {};var recent: Dictionary = {}
var sequence := 0
var clock: Callable = func():return int(Time.get_unix_time_from_system())
func _init(authority):
	moderation = authority;database = moderation.database;rooms = moderation.rooms;social = moderation.social;awards = preload("res://pet_awards.gd").new(database)
func now() -> int:return int(clock.call())
static func original_verdict(_votes: Array) -> String:return "BADLY"
func tour_for(uid: int) -> Dictionary:
	var ended := {}
	for tour in tours.values():
		if int(tour.requester) != uid and int(tour.helper) != uid:continue
		if str(tour.state) != "ended":return tour
		if ended.is_empty() or int(tour.id) > int(ended.id):ended = tour
	return ended
func recipients(tour: Dictionary) -> Array:
	var result: Array = []
	for id in [int(tour.requester),int(tour.helper)]:
		if id > 0 and social.peer(id) == int(tour.peers.get(id,-1)):result.append(social.peer(id))
	return result
func view(tour: Dictionary) -> Dictionary:
	return {"id":int(tour.id),"requester":int(tour.requester),"helper":int(tour.helper),"message":str(tour.message),"state":str(tour.state),"started":int(tour.started),"messages":tour.messages.duplicate(true)}
func publish(tour: Dictionary) -> void:event.emit(recipients(tour),"guides.state",view(tour))
func progress(entries: Array) -> Dictionary:
	if entries.is_empty():return {"success":true}
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var ids: Array = []
	for entry in entries:
		if int(entry[0]) > 0 and not ids.has(int(entry[0])):ids.append(int(entry[0]))
	ids.sort()
	for id in ids:
		var account: Dictionary = await moderation.account(int(id),true)
		if account.has("error"):return await moderation.abort(str(account.error))
	for entry in entries:
		if int(entry[0]) <= 0:continue
		var result: Dictionary = await awards.progress(int(entry[0]),str(entry[1]))
		if result.has("error"):return await moderation.abort(str(result.error))
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	return {"success":true}
func find_helper(tour: Dictionary) -> bool:
	for id in duty:
		var helper: Dictionary = duty[id]
		if int(id) == int(tour.requester) or not helper.guide or tour.declined.has(int(id)) or social.peer(int(id)) != int(helper.peer):continue
		if tours.values().any(func(other):return int(other.id) != int(tour.id) and int(other.helper) == int(id) and str(other.state) in ["offered","active"]):continue
		tour.helper = int(id);tour.peers[int(id)] = int(helper.peer);tour.deadline = now()+60;tour.state = "offered";publish(tour);return true
	tour.helper = 0;tour.state = "unavailable";publish(tour);tours.erase(int(tour.id));return false
func execute(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	if not moderation.enabled:return {"error":"native_moderation_not_enabled"}
	if social.peer(uid) != peer:return {"error":"native_guide_session_required"}
	var user: Dictionary = await moderation.account(uid)
	if user.has("error"):return user
	if method == "guides.duty":
		if not params.get("active") is bool:return {"error":"invalid_guide_duty"}
		if not params.active:
			var current_tour := tour_for(uid)
			if not current_tour.is_empty() and str(current_tour.state) in ["active","offered"]:return {"error":"guide_session_active"}
			duty.erase(uid);return {"backend":"godot","active":false}
		if str(user.get("acc_helper_use_guide_tool","0")) != "1":return {"error":"guide_permission_required"}
		if not params.get("guide",false) is bool or not params.get("guardian",false) is bool:return {"error":"invalid_guide_duty"}
		duty[uid] = {"peer":peer,"guide":bool(params.get("guide",false)) and str(user.get("acc_helper_give_guide_tours","0")) == "1","guardian":bool(params.get("guardian",false)) and str(user.get("acc_helper_judge_chat_reviews","0")) == "1"}
		return {"backend":"godot","active":true,"guide":duty[uid].guide,"guardian":duty[uid].guardian}
	if method.begins_with("guardians."):return await guardian(uid,peer,method,params)
	if method == "guides.request":
		if not moderation.valid_text(params.get("message"),500):return {"error":"invalid_guide_request"}
		if not tour_for(uid).is_empty():return {"error":"guide_session_active"}
		var earned := await progress([[uid,"GuideAdvertisementReader"]])
		if earned.has("error"):return earned
		sequence += 1;var tour := {"id":sequence,"requester":uid,"helper":0,"peers":{uid:peer},"message":params.message,"messages":[],"state":"searching","started":now(),"deadline":0,"declined":[]}
		tours[sequence] = tour;var found := find_helper(tour)
		return {"backend":"godot","found":found,"tour":view(tour)}
	var tour := tour_for(uid)
	if method == "guides.state":return {"backend":"godot","tour":view(tour) if not tour.is_empty() else {},"onDuty":duty.has(uid)}
	if tour.is_empty() or int(tour.peers.get(uid,-1)) != peer:return {"error":"guide_session_required"}
	var helper := int(tour.helper) == uid
	if method == "guides.handle":
		if not helper or str(tour.state) != "offered":return {"error":"guide_offer_required"}
		if not params.get("accept") is bool:return {"error":"invalid_guide_acceptance"}
		if not params.accept:
			tour.declined.append(uid);tour.peers.erase(uid);tour.helper = 0;find_helper(tour)
		else:tour.state = "active";tour.deadline = 0;publish(tour)
		return {"backend":"godot","success":true}
	if method in ["guides.close","guides.cancel"]:
		if method == "guides.cancel" and helper:return {"error":"guide_requester_required"}
		return await close(tour)
	if method == "guides.recommend":
		if helper or str(tour.state) != "ended" or not params.get("recommend") is bool:return {"error":"guide_feedback_required"}
		var entries: Array = [[uid,"GuideFeedbackGiver"]]
		if params.recommend:entries.append([int(tour.helper),"GuideRecommendation"])
		var earned := await progress(entries)
		if earned.get("error") == "database_commit_uncertain":tours.erase(int(tour.id))
		if earned.has("error"):return earned
		tours.erase(int(tour.id));return {"backend":"godot","success":true}
	if method == "guides.report":return await report_partner(uid,peer,tour,params)
	if str(tour.state) != "active":return {"error":"guide_active_session_required"}
	if method == "guides.message":
		if not moderation.valid_text(params.get("message"),500):return {"error":"invalid_guide_message"}
		if tour.messages.size() >= 200:return {"error":"guide_message_limit"}
		var line := {"userId":uid,"message":params.message,"timestamp":now()};tour.messages.append(line);event.emit(recipients(tour),"guides.message",line)
		return {"backend":"godot","success":true}
	if method == "guides.typing":
		if not params.get("typing") is bool:return {"error":"invalid_guide_typing"}
		var target := int(tour.requester) if helper else int(tour.helper);var receiver: int = social.peer(target)
		if receiver == int(tour.peers.get(target,-1)):event.emit([receiver],"guides.typing",{"typing":params.typing})
		return {"backend":"godot","success":true}
	if method in ["guides.invite","guides.visit"]:
		if not helper:return {"error":"guide_helper_required"}
		var target := uid if method == "guides.invite" else int(tour.requester);var room := int(rooms.runtime.membership.get(target,{}).get("room",0))
		if room <= 0:return {"error":"guide_partner_not_in_room"}
		if method == "guides.invite":event.emit(recipients(tour),"guides.invitation",{"roomId":room})
		return {"backend":"godot","roomId":room}
	return {"error":"unknown_guide_method"}
func report_partner(uid: int,peer: int,tour: Dictionary,params: Dictionary) -> Dictionary:
	if not moderation.valid_text(params.get("message"),500):return {"error":"invalid_guide_report"}
	var target := int(tour.requester) if int(tour.helper) == uid else int(tour.helper)
	if target <= 0:return {"error":"guide_partner_required"}
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var ids: Array = [uid,target];ids.sort()
	for id in ids:
		var account: Dictionary = await moderation.account(int(id),true)
		if account.has("error"):return await moderation.abort(str(account.error))
	var inserted: Dictionary = await database.query("INSERT INTO support_tickets(state,type,timestamp,sender_id,reported_id,room_id,mod_id,issue,category,group_id,thread_id,comment_id,photo_item_id) VALUES(1,5,%d,%d,%d,0,0,%s,1,-1,-1,-1,-1)" % [now(),uid,target,Mysql.sql_text(params.message)])
	if inserted.has("error"):return await moderation.abort()
	var id := int(inserted.insert_id)
	if not await moderation.write("INSERT INTO world_native_support(ticket_id,server_scope) VALUES(%d,%s)" % [id,Mysql.sql_text(rooms.scope)]) or not await moderation.write("UPDATE users_settings SET cfh_send=cfh_send+1 WHERE user_id=%d" % uid) or not await moderation.audit(uid,target,id,"guide.report",params.message):return await moderation.abort()
	if social.peer(uid) != peer:return await moderation.abort("native_guide_session_required")
	if (await database.commit()).has("error"):
		tours.erase(int(tour.id));return {"error":"database_commit_uncertain"}
	tour.state = "reported";publish(tour);tours.erase(int(tour.id));await moderation.created(id,uid)
	return {"backend":"godot","success":true,"ticketId":id}
func close(tour: Dictionary) -> Dictionary:
	if str(tour.state) == "ended":return {"backend":"godot","unchanged":true}
	var earned := await progress([[int(tour.helper),"GuideEnrollmentLifetime"],[int(tour.helper),"GuideRequestHandler"],[int(tour.requester),"GuideRequester"]])
	if earned.get("error") == "database_commit_uncertain":tours.erase(int(tour.id))
	if earned.has("error"):return earned
	tour.state = "ended";tour.deadline = 0;publish(tour);return {"backend":"godot","success":true}
func peer_closed(uid: int,peer: int):
	if duty.has(uid) and int(duty[uid].peer) == peer:duty.erase(uid)
	var tour := tour_for(uid)
	if not tour.is_empty() and int(tour.peers.get(uid,-1)) == peer:
		tour.state = "disconnected";publish(tour);tours.erase(int(tour.id))
	for review in reviews.values():
		if review.votes.has(uid) and int(review.votes[uid].peer) == peer:review.votes[uid].ignored = true
func tick():
	for tour in tours.values():
		if str(tour.state) == "offered" and int(tour.deadline) <= now():
			tour.declined.append(int(tour.helper));tour.peers.erase(int(tour.helper));tour.helper = 0;find_helper(tour)
	for review in reviews.values():
		if str(review.state) != "open":continue
		for id in review.votes:
			if str(review.votes[id].state) == "invited" and not review.votes[id].ignored and int(review.votes[id].deadline) <= now():review.votes[id].ignored = true
		if int(review.deadline) <= now():await finish_review(review)
		else:assign_guardians(review)
func guardian_settings() -> Dictionary:
	var found: Dictionary = await database.query("SELECT `key`,`value` FROM emulator_settings WHERE `key` IN ('guardians.accept.timer','guardians.maximum.guardians.total','guardians.maximum.resends','guardians.minimum.votes','guardians.reporting.cooldown')")
	if found.has("error"):return {"error":"database_unavailable"}
	var result := {"guardians.accept.timer":90,"guardians.maximum.guardians.total":10,"guardians.maximum.resends":2,"guardians.minimum.votes":5,"guardians.reporting.cooldown":900}
	for row in found.rows:result[str(row.key)] = int(row.value)
	if int(result["guardians.accept.timer"]) <= 0 or int(result["guardians.minimum.votes"]) <= 0 or int(result["guardians.maximum.guardians.total"]) > 100:return {"error":"invalid_guardian_configuration"}
	return result
func guardian_view(review: Dictionary,uid: int) -> Dictionary:
	var vote: Dictionary = review.votes.get(uid,{})
	var result := {"id":int(review.id),"state":"expired" if vote.get("ignored",false) else str(review.state),"deadline":int(review.deadline),"verdict":str(review.verdict),"invited":not vote.is_empty() and not vote.get("ignored",false),"accepted":str(vote.get("state","")) in ["waiting","voted"],"voted":str(vote.get("state","")) == "voted"}
	if result.accepted:result.chat = review.chat.duplicate(true)
	if result.voted:result.vote = int(vote.vote);result.votedCount = review.votes.values().filter(func(row):return str(row.state) == "voted").size()
	return result
func notify_review(review: Dictionary):
	for id in review.votes:
		var vote: Dictionary = review.votes[id]
		if not vote.ignored and social.peer(int(id)) == int(vote.peer):event.emit([int(vote.peer)],"guardians.state",guardian_view(review,int(id)))
	var peer: int = social.peer(int(review.reporter))
	if peer == int(review.reporterPeer):event.emit([peer],"guardians.report",{"id":int(review.id),"state":str(review.state),"verdict":str(review.verdict)})
func assign_guardians(review: Dictionary):
	var count: int = review.votes.values().filter(func(vote):return str(vote.state) == "voted").size()
	for id in duty:
		if count >= 5:break
		if int(id) in [int(review.reporter),int(review.reported)]:continue
		if not duty[id].guardian or social.peer(int(id)) != int(duty[id].peer):continue
		var occupied: bool = reviews.values().any(func(other):return int(other.id) != int(review.id) and str(other.state) == "open" and other.votes.has(int(id)) and not other.votes[int(id)].ignored)
		if not occupied and not review.votes.has(int(id)) and review.votes.size() < int(review.settings["guardians.maximum.guardians.total"]):review.votes[int(id)] = {"peer":int(duty[id].peer),"state":"invited","vote":-1,"ignored":false,"deadline":now()+int(review.settings["guardians.accept.timer"])}
		count += 1
	notify_review(review)
func guardian(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	if method == "guardians.availability":
		var settings := await guardian_settings()
		if settings.has("error"):return settings
		var active: bool = reviews.values().any(func(row):return int(row.reporter) == uid and str(row.state) == "open")
		return {"backend":"godot","inProgress":active,"cooldownSeconds":maxi(0,int(recent.get(uid,-2147483647))+int(settings["guardians.reporting.cooldown"])-now())}
	if method == "guardians.request":
		if not Rules.integer(params.get("userId")) or int(params.userId) == uid:return {"error":"invalid_guardian_target"}
		var room := int(rooms.runtime.membership.get(uid,{}).get("room",0));var target := int(params.userId)
		if room <= 0 or not rooms.runtime.rooms.get(room,{}).get("actors",{}).has(target):return {"error":"guardian_target_not_in_room"}
		var settings := await guardian_settings()
		if settings.has("error"):return settings
		if now()-int(recent.get(uid,-2147483647)) < int(settings["guardians.reporting.cooldown"]):return {"error":"guardian_report_cooldown"}
		if reviews.values().any(func(review):return int(review.reported) == target and str(review.state) == "open"):return {"error":"guardian_review_already_open"}
		var rows: Dictionary = await database.query("SELECT user_from_id,user_to_id,message FROM chatlogs_room WHERE room_id=%d AND (user_to_id=0 OR (user_from_id IN (%d,%d) AND user_to_id IN (%d,%d))) ORDER BY timestamp DESC LIMIT 150" % [room,uid,target,uid,target])
		if rows.has("error"):return {"error":"database_unavailable"}
		if rows.rows.is_empty():return {"error":"guardian_chatlog_required"}
		var muted: Dictionary = await database.query("SELECT mute_end_timestamp FROM users_settings WHERE user_id=%d ORDER BY id LIMIT 2" % uid)
		if muted.has("error") or muted.rows.size() != 1:return {"error":"account_settings_unavailable"}
		if int(muted.rows[0].mute_end_timestamp) > now():return {"error":"account_muted"}
		var chat: Array = [];var speakers := {}
		for row in rows.rows:
			var speaker := int(row.user_from_id)
			if not speakers.has(speaker):speakers[speaker] = speakers.size()
			chat.append({"speaker":speakers[speaker],"message":str(row.message)})
		chat.reverse();sequence += 1
		var review := {"id":sequence,"reporter":uid,"reporterPeer":peer,"reported":target,"room":room,"chat":chat,"state":"open","verdict":"","deadline":now()+120,"resends":0,"votes":{},"settings":settings}
		reviews[sequence] = review;recent[uid] = now();assign_guardians(review)
		return {"backend":"godot","created":true,"reviewId":sequence}
	var review := {}
	for current in reviews.values():
		if current.votes.has(uid) and int(current.votes[uid].peer) == peer:
			if review.is_empty() or int(current.id) > int(review.id):review = current
	if review.is_empty():return {"error":"guardian_review_required"}
	if method == "guardians.state":return {"backend":"godot","review":guardian_view(review,uid)}
	if str(review.state) != "open" or review.votes[uid].ignored:return {"error":"guardian_review_closed"}
	if method == "guardians.accept":
		if not params.get("accept") is bool or str(review.votes[uid].state) != "invited":return {"error":"guardian_invitation_required"}
		if params.accept:review.votes[uid].state = "waiting"
		else:review.votes[uid].ignored = true;assign_guardians(review)
		notify_review(review);return {"backend":"godot","success":true}
	if method == "guardians.withdraw":review.votes[uid].ignored = true;notify_review(review);return {"backend":"godot","success":true}
	if method == "guardians.vote":
		if str(review.votes[uid].state) != "waiting":return {"error":"guardian_acceptance_required"}
		if not Rules.integer(params.get("vote")) or int(params.vote) not in [0,1,2]:return {"error":"invalid_guardian_vote"}
		var earned := await progress([[uid,"GuideChatReviewer"]])
		if earned.has("error"):return earned
		review.votes[uid].state = "voted";review.votes[uid].vote = int(params.vote)
		await finish_review(review);notify_review(review);return {"backend":"godot","success":true}
	return {"error":"unknown_guardian_method"}
func finish_review(review: Dictionary):
	if str(review.state) != "open":return
	var count: int = review.votes.values().filter(func(vote):return str(vote.state) == "voted").size()
	if count >= int(review.settings["guardians.minimum.votes"]):
		# Installed GuardianTicket.calculateVerdict unconditionally returns BADLY.
		review.verdict = original_verdict(review.votes.values());review.state = "closed";notify_review(review);return
	if review.votes.size() < int(review.settings["guardians.maximum.guardians.total"]) and int(review.resends) < int(review.settings["guardians.maximum.resends"]):
		review.resends += 1;review.deadline = now()+10;assign_guardians(review);return
	if (await database.begin()).has("error"):return
	var user: Dictionary = await moderation.account(int(review.reporter),true)
	if user.has("error"):await database.rollback();return
	var inserted: Dictionary = await database.query("INSERT INTO support_tickets(state,type,timestamp,sender_id,reported_id,room_id,mod_id,issue,category,group_id,thread_id,comment_id,photo_item_id) VALUES(1,9,%d,%d,%d,0,0,'',1,-1,-1,-1,-1)" % [now(),int(review.reporter),int(review.reported)])
	if inserted.has("error"):await database.rollback();return
	var id := int(inserted.insert_id)
	if not await moderation.write("INSERT INTO world_native_support(ticket_id,server_scope) VALUES(%d,%s)" % [id,Mysql.sql_text(rooms.scope)]) or not await moderation.write("UPDATE users_settings SET cfh_send=cfh_send+1 WHERE user_id=%d" % int(review.reporter)) or not await moderation.audit(0,int(review.reported),id,"guardian.forward"):
		await database.rollback();return
	if (await database.commit()).has("error"):
		review.state = "uncertain";notify_review(review);return
	review.state = "forwarded";review.verdict = "FORWARDED";review.ticketId = id;notify_review(review);await moderation.created(id,int(review.reporter))
