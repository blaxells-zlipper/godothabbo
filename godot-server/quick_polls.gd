extends RefCounted
## Room WordQuiz: ephemeral, one vote per account, authoritative deadline.
const Text = preload("res://room_text.gd")
var moderation;var rooms;var social
func _init(authority):moderation = authority;rooms = authority.rooms;social = authority.social
func context(uid: int,peer: int) -> Dictionary:
	var member: Dictionary = rooms.runtime.membership.get(uid,{})
	if social.peer(uid) != peer or int(member.get("peer",0)) != peer:return {"error":"room_session_required"}
	var room: Dictionary = rooms.runtime.rooms.get(int(member.get("room",0)),{})
	return {"room":room} if not room.is_empty() else {"error":"room_not_loaded"}
func plan(args: PackedStringArray) -> Dictionary:
	var duration := 60;var end := args.size()
	if args.size() > 1 and args[-1].is_valid_int() and int(args[-1]) >= -2147483648 and int(args[-1]) <= 2147483647:duration = int(args[-1]);end -= 1
	var question := ""
	for index in range(1,end):question += " "+args[index]
	if question.strip_edges().is_empty() or Text.java_length(question) > 500:return {"error":"quick_poll_question_required"}
	# Avoid Java's signed duration*1000 overflow and permanently active quizzes.
	if duration < 1 or duration > 3600:return {"error":"invalid_quick_poll_duration"}
	return {"question":question,"duration":duration}
func view(room: Dictionary,uid: int) -> Dictionary:
	var quiz: Dictionary = room.get("quick_poll",{})
	if quiz.is_empty():return {"backend":"godot","active":false,"roomId":int(room.id)}
	return {"backend":"godot","roomId":int(room.id),"quizId":str(quiz.id),"question":str(quiz.question),"endsAt":int(quiz.endsAt),"remaining":maxi(0,int(quiz.endsAt)-moderation.now()),"active":moderation.now() < int(quiz.endsAt),"yes":int(quiz.yes),"no":int(quiz.no),"voted":quiz.votes.has(uid)}
func start(uid: int,peer: int,settings: Dictionary) -> Dictionary:
	var loaded := context(uid,peer)
	if loaded.has("error"):return loaded
	var room: Dictionary = loaded.room
	if view(room,uid).active:return {"error":"quick_poll_already_active"}
	room.quick_poll = {"id":Crypto.new().generate_random_bytes(16).hex_encode(),"question":str(settings.question),"endsAt":moderation.now()+int(settings.duration),"yes":0,"no":0,"votes":{},"closed":false}
	var result := view(room,uid);rooms.runtime.emit_room(int(room.id),"polls.quick.started",result.duplicate(true));result.success = true
	return result
func execute(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	if not moderation.enabled:return {"error":"native_quick_polls_not_enabled"}
	var loaded := context(uid,peer)
	if loaded.has("error"):return loaded
	var room: Dictionary = loaded.room
	if method == "polls.quick_state":return view(room,uid)
	if method != "polls.quick_vote":return {"error":"unknown_quick_poll_method"}
	if not params.get("quizId") is String or not params.get("answer") is String or Text.java_length(str(params.answer)) > 50:return {"error":"invalid_quick_poll_answer"}
	var quiz: Dictionary = room.get("quick_poll",{})
	if quiz.is_empty() or str(quiz.id) != str(params.quizId):return {"error":"quick_poll_not_found"}
	if moderation.now() >= int(quiz.endsAt):tick();return {"error":"quick_poll_expired"}
	if quiz.votes.has(uid):var duplicate := view(room,uid);duplicate.unchanged = true;return duplicate
	var answer := str(params.answer).replace(":","")
	# The source consumes a vote even for malformed answers; do not lock a
	# player out because of an invalid value, and never count arbitrary input.
	if answer not in ["0","1"]:return {"error":"invalid_quick_poll_answer"}
	quiz.votes[uid] = answer
	if answer == "0":quiz.no += 1
	else:quiz.yes += 1
	var broadcast := view(room,0);broadcast.voterId = uid;broadcast.answer = answer
	rooms.runtime.emit_room(int(room.id),"polls.quick.answered",broadcast)
	var result := view(room,uid);result.success = true;return result
func tick():
	for room in rooms.runtime.rooms.values():
		var quiz: Dictionary = room.get("quick_poll",{})
		if quiz.is_empty() or quiz.closed or moderation.now() < int(quiz.endsAt):continue
		quiz.closed = true;rooms.runtime.emit_room(int(room.id),"polls.quick.closed",view(room,0))
