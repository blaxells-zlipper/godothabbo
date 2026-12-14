extends RefCounted
## Original question/answer/badge tables, with current-room association and
## complete required answers verified before a final-question reward.
const Mysql = preload("res://mysql.gd")
const Text = preload("res://room_text.gd")
const Rules = preload("res://room_catalog.gd")
var progression;var moderation;var database;var social;var rooms;var rewards
func _init(authority,grants):progression = authority;moderation = authority.moderation;database = authority.database;social = authority.social;rooms = authority.rooms;rewards = grants
func context(uid: int,peer: int,lock := false) -> Dictionary:
	var member: Dictionary = rooms.runtime.membership.get(uid,{})
	if int(member.get("peer",-1)) != peer:return {"error":"room_session_required"}
	var found: Dictionary = await database.query("SELECT id,poll_id FROM rooms WHERE id=%d%s" % [int(member.room)," FOR UPDATE" if lock else ""])
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.is_empty() or int(found.rows[0].poll_id) <= 0:return {"active":false}
	var id := int(found.rows[0].poll_id)
	var poll: Dictionary = await database.query("SELECT id,title,thanks_message,reward_badge FROM polls WHERE id=%d" % id)
	var questions: Dictionary = await database.query("SELECT id,parent_id,poll_id,`order`,question,type,min_selections,options FROM polls_questions WHERE poll_id=%d ORDER BY parent_id,`order`,id LIMIT 101" % id)
	if poll.has("error") or questions.has("error"):return {"error":"database_unavailable"}
	if poll.rows.is_empty():return {"active":false}
	if questions.rows.size() > 100:return {"error":"poll_question_streaming_required"}
	return {"active":true,"roomId":int(member.room),"poll":poll.rows[0],"questions":questions.rows}
static func options(question: Dictionary) -> Dictionary:
	var values: Array = []
	if int(question.type) not in [1,2]:return {"options":values}
	for token in str(question.options).split(";",false):
		var bits := token.split(":",true)
		if bits.size() < 2 or bits[0].is_empty():return {"error":"invalid_poll_configuration"}
		values.append({"value":bits[0],"label":bits[1]})
	return {"options":values}
static func answer(question: Dictionary,values: Variant) -> Dictionary:
	if not values is Array or values.size() > 100:return {"error":"invalid_poll_answer"}
	for value in values:
		if not value is String or value.to_utf8_buffer().has(0):return {"error":"invalid_poll_answer"}
	if int(question.type) in [1,2]:
		var choices := options(question)
		if choices.has("error"):return choices
		var known: Array = choices.options.map(func(row):return str(row.value));var seen: Array = []
		if values.size() < int(question.min_selections) or int(question.type) == 1 and values.size() > 1:return {"error":"invalid_poll_selection_count"}
		for value in values:
			if not known.has(value) or seen.has(value):return {"error":"invalid_poll_selection"}
			seen.append(value)
	elif int(question.type) in [0,3,4]:
		if values.size() > 1 or int(question.min_selections) > 0 and (values.is_empty() or str(values[0]).is_empty()):return {"error":"invalid_poll_selection_count"}
	else:return {"error":"poll_question_type_pending"}
	var joined := ":".join(values)
	if Text.java_length(joined) > 255:return {"error":"poll_answer_too_long"}
	# The installed answer column is Latin-1. Reject unsupported input before
	# SQL rather than storing lossy replacement characters in an original row.
	for character in joined:
		if character.unicode_at(0) > 255:return {"error":"poll_answer_encoding_unsupported"}
	return {"text":joined}
func execute(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	if method in ["polls.quick_state","polls.quick_vote"]:return await preload("res://quick_polls.gd").new(moderation).execute(uid,peer,method,params)
	if not progression.enabled:return {"error":"native_polls_not_enabled"}
	if social.peer(uid) != peer:return {"error":"native_poll_session_required"}
	var user: Dictionary = await moderation.account(uid)
	if user.has("error"):return user
	if method == "polls.state":
		var loaded := await context(uid,peer)
		if loaded.has("error") or not loaded.get("active",false):loaded.backend = "godot";return loaded
		var saved: Dictionary = await database.query("SELECT question_id,answer FROM polls_answers WHERE poll_id=%d AND user_id=%d ORDER BY question_id" % [int(loaded.poll.id),uid])
		if saved.has("error"):return {"error":"database_unavailable"}
		for question in loaded.questions:
			var choices := options(question)
			if choices.has("error"):return choices
			question.choices = choices.options
		loaded.answers = saved.rows;loaded.backend = "godot";return loaded
	if method not in ["polls.answer","polls.submit","polls.cancel"]:return {"error":"unknown_poll_method"}
	if not Rules.integer(params.get("pollId")) or int(params.pollId) <= 0:return {"error":"invalid_poll_identity"}
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	user = await moderation.account(uid,true)
	if user.has("error"):return await moderation.abort(str(user.error))
	var loaded := await context(uid,peer,true)
	if loaded.has("error"):return await moderation.abort(str(loaded.error))
	if not loaded.get("active",false) or int(loaded.poll.id) != int(params.pollId):return await moderation.abort("poll_not_assigned_to_room")
	var entries: Variant = params.get("answers",[]) if method == "polls.submit" else [{"questionId":params.get("questionId"),"values":params.get("values")}]
	if method == "polls.cancel":entries = []
	if not entries is Array or entries.size() > 100:return await moderation.abort("invalid_poll_answer")
	var ids: Array = [];var processed: Array = []
	for entry in entries:
		if not entry is Dictionary or not Rules.integer(entry.get("questionId")) or ids.has(int(entry.questionId)):return await moderation.abort("invalid_poll_question")
		var question := {}
		for row in loaded.questions:
			if int(row.id) == int(entry.questionId):question = row;break
		if question.is_empty():return await moderation.abort("poll_question_not_found")
		var value := answer(question,entry.get("values"))
		if value.has("error"):return await moderation.abort(str(value.error))
		if not await moderation.write("INSERT INTO polls_answers(poll_id,user_id,question_id,answer) VALUES(%d,%d,%d,%s) ON DUPLICATE KEY UPDATE answer=VALUES(answer)" % [int(loaded.poll.id),uid,int(question.id),Mysql.sql_text(value.text)]):return await moderation.abort()
		ids.append(int(question.id));processed.append({"questionId":int(question.id),"answer":str(value.text)})
	if method == "polls.cancel" and not await moderation.write("INSERT INTO polls_answers(poll_id,user_id,question_id,answer) VALUES(%d,%d,0,'') ON DUPLICATE KEY UPDATE answer=VALUES(answer)" % [int(loaded.poll.id),uid]):return await moderation.abort()
	var granted := {};var complete := false
	if not loaded.questions.is_empty() and ids.has(int(loaded.questions[-1].id)):
		var saved: Dictionary = await database.query("SELECT question_id,answer FROM polls_answers WHERE poll_id=%d AND user_id=%d" % [int(loaded.poll.id),uid])
		if saved.has("error"):return await moderation.abort()
		complete = true
		for question in loaded.questions:
			if int(question.min_selections) > 0 and not saved.rows.any(func(row):return int(row.question_id) == int(question.id) and not str(row.answer).is_empty()):complete = false;break
		if complete and not str(loaded.poll.reward_badge).is_empty():
			granted = await rewards.badge(uid,str(loaded.poll.reward_badge))
			if granted.has("error"):return await moderation.abort(str(granted.error))
	if method == "polls.submit" and not complete:return await moderation.abort("poll_required_answers_missing")
	if social.peer(uid) != peer or int(rooms.runtime.membership.get(uid,{}).get("room",0)) != int(loaded.roomId):return await moderation.abort("room_session_required")
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	var result := {"backend":"godot","success":true,"completed":complete,"cancelled":method == "polls.cancel","answers":processed,"reward":granted,"message":str(loaded.poll.thanks_message) if complete else ""}
	if social.peer(uid) == peer:social.event.emit([peer],"polls.answered",result)
	return result
