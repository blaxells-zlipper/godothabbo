extends RefCounted
## SafetyQuiz1 questions and review text are rendered from the local client
## resources. Only this authority checks submitted answers and awards progress.
const Rules = preload("res://room_catalog.gd")
const ANSWERS := [1,1,1,1,1,0,1,1,2,2,0,0,0]
const QUESTION_COUNT := 7
var progression_ref: WeakRef
var progression:
	get:return progression_ref.get_ref()
var attempts: Dictionary = {}
func _init(owner):progression_ref = weakref(owner)
func peer_closed(peer: int):attempts.erase(peer)
func start(uid: int,peer: int) -> Dictionary:
	if progression.social.peer(uid)!=peer:return {"error":"native_progression_session_required"}
	var current: Dictionary = attempts.get(peer,{})
	if int(current.get("uid",0))==uid and int(current.get("expires",0))>progression.moderation.now():
		return state(current)
	var pool: Array = range(ANSWERS.size())
	pool.shuffle()
	current = {"uid":uid,"quizId":Crypto.new().generate_random_bytes(16).hex_encode(),"questions":pool.slice(0,QUESTION_COUNT),"expires":progression.moderation.now()+1800}
	attempts[peer] = current
	return state(current)
func state(current: Dictionary) -> Dictionary:
	return {"backend":"godot","code":"SafetyQuiz1","quizId":str(current.quizId),"questions":current.questions.duplicate(),"answerCount":3}
func submit(uid: int,peer: int,params: Dictionary) -> Dictionary:
	var current: Dictionary = attempts.get(peer,{})
	if progression.social.peer(uid)!=peer or int(current.get("uid",0))!=uid or int(current.get("expires",0))<=progression.moderation.now() or str(params.get("quizId",""))!=str(current.quizId):return {"error":"safety_quiz_session_required"}
	var answers: Variant = params.get("answers")
	if not answers is Array or answers.size()!=QUESTION_COUNT:return {"error":"safety_quiz_answers_required"}
	var wrong: Array = []
	for ordinal in QUESTION_COUNT:
		if not Rules.integer(answers[ordinal]) or int(answers[ordinal])<0 or int(answers[ordinal])>=3:return {"error":"safety_quiz_answers_required"}
		var question := int(current.questions[ordinal])
		if ANSWERS[question]!=int(answers[ordinal]):wrong.append({"question":question,"answer":int(answers[ordinal])})
	if not wrong.is_empty():
		attempts.erase(peer)
		return {"backend":"godot","success":true,"passed":false,"wrong":wrong,"correct":QUESTION_COUNT-wrong.size()}
	var result: Dictionary = await progression.activities(uid,peer,["SafetyQuizGraduate"])
	if result.has("error"):return result
	attempts.erase(peer);result.passed = true;result.correct = QUESTION_COUNT;result.wrong = []
	return result
