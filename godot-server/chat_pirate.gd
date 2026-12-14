extends RefCounted
## Installed YouAreAPirate, scheduled on the exclusive native SQL worker.
## Original message strings stay in data, with the original Java-length delays.
var chat;var rooms
var sequence: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://data/pirate-sequence.json"))
var jobs: Array = []
var clock_millis: Callable = func():return Time.get_ticks_msec()
func _init(service):
	chat = service;rooms = chat.rooms
	rooms.runtime.departing.connect(departing)
func current(job: Dictionary) -> bool:
	return rooms.runtime.membership.get(int(job.uid),{}) == job.member and is_same(rooms.runtime.rooms.get(int(job.room.id)),job.room) and is_same(job.room.actors.get(int(job.uid)),job.actor)
func start(uid: int,peer: int,room: Dictionary) -> Dictionary:
	var actor: Dictionary = room.actors.get(uid,{})
	var member: Dictionary = rooms.runtime.membership.get(uid,{}).duplicate()
	if actor.is_empty() or int(member.get("peer",0)) != peer:return {"error":"room_session_required"}
	var job := {"uid":uid,"peer":peer,"room":room,"actor":actor,"member":member,"oldEffect":rooms.walk_effects.effect(actor),"index":0,"due":int(clock_millis.call())}
	jobs.append(job);rooms.walk_effects.give(room,actor,int(sequence.effect))
	return {"backend":"godot","pirate":true,"delivered":false}
func departing(room: Dictionary,actor: Dictionary):
	jobs = jobs.filter(func(job):return not (is_same(job.room,room) and is_same(job.actor,actor)))
func retire(room: Dictionary):jobs = jobs.filter(func(job):return not is_same(job.room,room))
func next_job(now: int) -> Dictionary:
	for job in jobs.duplicate():
		if not current(job):jobs.erase(job);continue
		if not job.room.get("mutating",false) and int(job.due)<=now:return job
	return {}
func needs_work(now: int) -> bool:return not next_job(now).is_empty()
func step(now: int) -> Dictionary:
	var job := next_job(now)
	if job.is_empty():return {}
	while int(job.index)<sequence.lines.size():
		var index := int(job.index);var text := str(sequence.lines[index]);var result := {}
		if not text.is_empty():result = await chat.execute(int(job.uid),int(job.peer),{"message":text,"kind":"shout","bubble":int(sequence.bubble)},false,true)
		# The original runnable continues its schedule when room chat refuses a
		# line (mute/flood/rate/filter); it never bypasses those original checks.
		if not current(job):jobs.erase(job);return {"retired":true}
		job.index = index+1
		if int(job.index) == sequence.lines.size():
			jobs.erase(job);rooms.walk_effects.give(job.room,job.actor,int(job.oldEffect));return {"completed":true}
		job.due = now+int(sequence.delays_ms[index])
		if int(sequence.delays_ms[index])>0:return {"scheduled":true,"index":int(job.index),"chatError":str(result.get("error",""))}
	return {}
